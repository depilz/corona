//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include <errno.h>
#include <fcntl.h>

#import "AppleNetworkRequest.h"

#import "AppleNetworkSupport.h"

// ----------------------------------------------------------------------------

@implementation CoronaURLRequest

-(id)initWithNetworkRequestParameters:(NetworkRequestParameters*) requestParams error:(NSError**) error 
{
	NSURL *nsUrl = [NSURL URLWithString:requestParams.fRequestURL];

	self = [super initWithURL:nsUrl];
	if ( self )
	{
		[self setHTTPMethod:requestParams.fMethod];
		
		int nTimeout = 30; // Default to 30 seconds
		if ( requestParams.fTimeout > 0 )
		{
			nTimeout = requestParams.fTimeout;
		}
		[self setTimeoutInterval:nTimeout];
		
		NSStringEncoding requestBodyCharset = NSUTF8StringEncoding;
		Boolean wasCtHeaderSpecified = false;

		if ( requestParams.fRequestHeaders )
		{
			NSString *header;
			for ( header in requestParams.fRequestHeaders )
			{
				NSString *value = [requestParams.fRequestHeaders objectForKey:header];
				if ( [@"Content-Type" caseInsensitiveCompare:header] == NSOrderedSame )
				{
					debug(@"Found request Content-Type: %@", value);
					
					wasCtHeaderSpecified = true;

					if ( requestParams.fIsBodyTypeText )
					{
						// If the request body is text, we need to record the specified character encoding (if any) from
						// the supplied Content-Type header so we can apply it to the request body later.  If there is no
						// character encoding specified on the Content-Type header, then we need to set it's charset attribute
						// explicitly here (to the default).
						//
						NSString* ctCharset = getContentTypeEncoding( value );
						if ( nil != ctCharset )
						{
							NSStringEncoding encodingFromCharset = CFStringConvertEncodingToNSStringEncoding(CFStringConvertIANACharSetNameToEncoding((CFStringRef)ctCharset));
							debug(@"Got encoding from charset: %@, encoding: %d", ctCharset, encodingFromCharset);
							if ( (int)encodingFromCharset > 0 )
							{
								debug(@"Encoding from charset was valid");
								requestBodyCharset = encodingFromCharset;
							}
							else
							{
								// This is bad, user supplied a charset in the Content-Type header that we don't support - error out.
								//
								NSString* errorMessage = [NSString stringWithFormat:@"Caller specified an unsupported character encoding in Content-Type charset, was: %@", ctCharset];
								debug(errorMessage);
								if ( nil != error )
								{
									*error = [NSError errorWithDomain:NSURLErrorDomain
																 code:NSURLErrorUnknown
															 userInfo:[NSDictionary dictionaryWithObject:errorMessage forKey:NSLocalizedDescriptionKey]];
								}
								[self release];
								return nil;
							}
						}
						else
						{
							// No charset was provided on the Content-Type header, and content is text, so we set the charset to the default (UTF-8).
							//
							value = [value stringByAppendingString:@"; charset=UTF-8"];
							debug(@"Adding default charset to Content-Type header: %@", value);
						}
					}
				}
				[self addValue:value forHTTPHeaderField:header];
			}
		}
		
		// We're only going to set the request body on PUT/POST (you get a "request body stream exhausted" hissyfit otherwise).
		//
		if (( [@"PUT" caseInsensitiveCompare:requestParams.fMethod] == NSOrderedSame ) ||
			( [@"POST" caseInsensitiveCompare:requestParams.fMethod] == NSOrderedSame ) ||
			( [@"PATCH" caseInsensitiveCompare:requestParams.fMethod] == NSOrderedSame ))
		{
			if ( requestParams.fRequestBody )
			{
				if ( ! wasCtHeaderSpecified )
				{
					// We check for the presence of a Content-Type request header on param validation whenever a request body
					// is specified, so we should never encounter this case.
					//
					debug(@"No Content-Type request header was provided for the POST/PUT");
				}

				if ([requestParams.fRequestBody isKindOfClass:[CoronaFileSpec class]])
				{
					// Stream from file
					//
					debug(@"Setting body stream to file: %@", ((CoronaFileSpec*)requestParams.fRequestBody).fFullPath);
					
					NSInputStream* bodyReader = [NSInputStream inputStreamWithFileAtPath:((CoronaFileSpec*)requestParams.fRequestBody).fFullPath];
					[self setHTTPBodyStream:bodyReader];
				}
				else
				{
					// Load from Lua string (text or binary)
					//
					if ([requestParams.fRequestBody isKindOfClass:[NSString class]])
					{
						debug(@"Setting body from text string: %@", (NSString*)requestParams.fRequestBody);
						NSData* bodyData = [(NSString*)requestParams.fRequestBody dataUsingEncoding:requestBodyCharset];
						[self setHTTPBody:bodyData];
						requestParams.fRequestBodySize = bodyData.length;
					}
					else if ([requestParams.fRequestBody isKindOfClass:[NSData class]])
					{
						debug(@"Setting body from binary string with length: %i", ((NSData*)requestParams.fRequestBody).length);
						[self setHTTPBody:(NSData*)requestParams.fRequestBody];
					}
				}
				
				[self setValue:[NSString stringWithFormat:@"%llu", requestParams.fRequestBodySize] forHTTPHeaderField:@"Content-Length"];
			}
		}

	}
	return self;
}

@end

// ----------------------------------------------------------------------------

// Lua is only touched on the main thread, in the same run loop mode as the engine's own events.
static void performOnMainThread( dispatch_block_t block )
{
	CFRunLoopRef mainRunLoop = CFRunLoopGetMain();
	CFRunLoopPerformBlock( mainRunLoop, kCFRunLoopDefaultMode, block );
	CFRunLoopWakeUp( mainRunLoop );
}

static Boolean isCancelledError( NSError *error )
{
	return [error.domain isEqualToString:NSURLErrorDomain] && ( NSURLErrorCancelled == error.code );
}

// ----------------------------------------------------------------------------

@interface CoronaURLSessionTransport ()

-(void)requestDidFinish:(CoronaURLSessionRequest*)sessionRequest;

@end

// ----------------------------------------------------------------------------

// The main thread owns the Lua side (callback, request id, transport); the session's delegate queue owns the rest.
@interface CoronaURLSessionRequest ()

@property (nonatomic, retain) NetworkRequestParameters* fRequestParameters;
@property (nonatomic, retain) NetworkRequestState* fNetworkRequestState;
@property (nonatomic, retain) NSURLSessionDataTask* fTask;
@property (nonatomic, retain) NSHTTPURLResponse *fResponse;
@property (nonatomic, retain) NSString* fTempFilePath;
@property (nonatomic, retain) NSFileHandle *fTempFile;
@property (nonatomic, retain) NSMutableData *fData;

-(id)initWithParameters:(NetworkRequestParameters*)requestParams transport:(CoronaURLSessionTransport*)transport luaState:(lua_State*)luaState;
-(void)startWithSession:(NSURLSession*)session request:(NSURLRequest*)request queue:(NSOperationQueue*)queue;
-(void)abandon;
-(void)stop;

@end

@implementation CoronaURLSessionRequest
{
	CoronaURLSessionTransport* fTransport;
	Boolean fIsFinished;
	Boolean fIsDone;
}

@synthesize fRequestCanceller;
@synthesize fRequestParameters;
@synthesize fNetworkRequestState;
@synthesize fTask;
@synthesize fResponse;
@synthesize fTempFilePath;
@synthesize fTempFile;
@synthesize fData;

-(id)initWithParameters:(NetworkRequestParameters*)requestParams transport:(CoronaURLSessionTransport*)transport luaState:(lua_State*)luaState
{
	self = [super init];
	if ( self )
	{
		fTransport = transport;
		self.fRequestParameters = requestParams;
		fNetworkRequestState = [[NetworkRequestState alloc] initWithUrl: [requestParams fRequestURL] isDebug: [requestParams fIsDebug]];

		fRequestCanceller = [[NSRequestCanceller alloc] initWithRequest:self];
		[fRequestCanceller bindToLuaState:luaState];
		fNetworkRequestState.fRequestCanceller = fRequestCanceller;

		fData = [[NSMutableData alloc] initWithCapacity:0];
	}
	return self;
}

-(void)dealloc
{
	[fRequestCanceller release];
	self.fRequestParameters = nil;
	self.fNetworkRequestState = nil;
	self.fTask = nil;
	self.fResponse = nil;
	self.fTempFilePath = nil;
	self.fTempFile = nil;
	self.fData = nil;
	[super dealloc];
}

// Main thread

-(void)startWithSession:(NSURLSession*)session request:(NSURLRequest*)request queue:(NSOperationQueue*)queue
{
	NSURLSessionDataTask* task = [session dataTaskWithRequest:request];
	task.delegate = self;
	self.fTask = task;

	if ( Upload == fRequestParameters.fProgressDirection )
	{
		fNetworkRequestState.fBytesEstimated = fRequestParameters.fRequestBodySize;
		fNetworkRequestState.fPhase = @"began";
		[self deliver:[[fNetworkRequestState copy] autorelease]];
	}

	if ( ! fIsFinished )
	{
		[queue addOperationWithBlock:^{ [self resumeTask:task]; }];
	}
}

-(void)deliver:(NetworkRequestState*)state
{
	LuaCallback* callback = [fRequestParameters.fLuaCallback retain];
	[callback callWithNetworkRequestState: state];
	[callback release];

	if ( [state.fPhase isEqualToString:@"ended"] )
	{
		[self finish];
	}
}

-(void)cancel
{
	[fTask cancel];
	[self finish];
}

// The app's Lua state is closing: nothing may reach it any more.
-(void)abandon
{
	[fRequestParameters invalidate];
	[fRequestCanceller invalidate];
	fRequestCanceller.fIsCancelled = true;
	[self cancel];
}

// Moves the download into place in the same turn as its last event: a request cancelled before that leaves the target as it was.
-(void)finishDownload
{
	if ( fIsFinished )
	{
		[self discardTempFile];
		return;
	}

	// Overwrite possible existing file with temp file contents (mostly) atomically...
	//
	NSString *targetPath = self.fRequestParameters.fResponse.fFullPath;
	debug(@"Moving file at path %@ to path %@", self.fTempFilePath, targetPath);
	NSError *error = nil;
	if ( [[NSFileManager defaultManager] fileExistsAtPath:targetPath] )
	{
		[[NSFileManager defaultManager] removeItemAtPath:targetPath error: &error];
	}
	[[NSFileManager defaultManager] moveItemAtPath:self.fTempFilePath toPath:targetPath error: &error];
	if ( error )
	{
		// Failure to rename temp file to desired output file.  Error out...
		//
		fNetworkRequestState.fIsError = true;
		fNetworkRequestState.fResponse = error.localizedDescription;
		fNetworkRequestState.fResponseType = @"text";
		[fNetworkRequestState setDebugValue: error.localizedDescription forKey: @"errorMessage"];
		debug(@"Temp file rename error: %@", error);
		[self discardTempFile];
	}
	else
	{
		fNetworkRequestState.fResponse = self.fRequestParameters.fResponse;
		fNetworkRequestState.fResponseType = @"binary";
		self.fTempFilePath = nil;
	}

	fNetworkRequestState.fStatus = self.fResponse.statusCode;
	fNetworkRequestState.fPhase = @"ended";
	[self deliver:fNetworkRequestState];
}

-(void)finish
{
	if ( fIsFinished )
	{
		return;
	}
	fIsFinished = true;

	fRequestCanceller.fRequest = nil;
	[fRequestCanceller unbind];
	fRequestParameters.fLuaCallback = nil;
	self.fTask = nil;

	CoronaURLSessionTransport* transport = fTransport;
	fTransport = nil;
	[transport requestDidFinish:self];
}

// Delegate queue

-(void)resumeTask:(NSURLSessionDataTask*)task
{
	NSError* bodyError = task.originalRequest.HTTPBodyStream ? [self bodyFileError] : nil;
	if ( nil == bodyError )
	{
		[task resume];
		return;
	}
	[self failWithError:bodyError];
	[task cancel];
}

-(NSInputStream*)bodyFileStream
{
	return [NSInputStream inputStreamWithFileAtPath:((CoronaFileSpec*)self.fRequestParameters.fRequestBody).fFullPath];
}

-(NSError*)bodyFileError
{
	NSInputStream* stream = [self bodyFileStream];
	[stream open];
	NSError* error = [[stream.streamError retain] autorelease];
	[stream close];
	return error;
}

-(void)post
{
	NetworkRequestState* state = [[self.fNetworkRequestState copy] autorelease];
	if ( [state.fPhase isEqualToString:@"ended"] )
	{
		fIsDone = true;
	}
	performOnMainThread( ^{ [self deliver:state]; } );
}

-(void)stop
{
	fIsDone = true;
	[self discardTempFile];
}

-(void)discardTempFile
{
	if ( nil == self.fTempFilePath )
	{
		return;
	}
	[self.fTempFile closeFile];

	NSError *error = nil;
	[[NSFileManager defaultManager] removeItemAtPath: self.fTempFilePath error: &error];
	self.fTempFilePath = nil;
	self.fTempFile = nil;
}

- (bool)reportErrors
{
	bool result = true;
	if (fRequestParameters)
	{
		NSString *urlRequest = fRequestParameters.fRequestURL;
		if ([urlRequest rangeOfString:@"stats.coronalabs.com"].length > 0 || // contains
			[urlRequest hasPrefix:@"https://api.intercom.io"]  ||
			[urlRequest hasPrefix:@"https://monetize-api.coronalabs.com"]  ||
			[urlRequest rangeOfString:@"coronalabs.com/links/homescreen/manualfeed.json"].length > 0 ||
			[urlRequest rangeOfString:@"coronalabs.com/links/homescreen/feed.json"].length > 0)
		{
			result = false;
		}
	}
	return result;
}

- (NSString *)pathForTemporaryFileWithPrefix:(NSString *)prefix withDir:(NSString *)pathDir
{
	NSString *  result;
	CFUUIDRef   uuid;
	CFStringRef uuidStr;

	uuid = CFUUIDCreate(NULL);
	assert(uuid != NULL);

	uuidStr = CFUUIDCreateString(NULL, uuid);
	assert(uuidStr != NULL);

	result = [pathDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", prefix, uuidStr]];

	assert(result != nil);

	CFRelease(uuidStr);
	CFRelease(uuid);

	return result;
}

-(NSError*)createTempFile
{
	NSString *pathDir = [self.fRequestParameters.fResponse.fFullPath stringByDeletingLastPathComponent];
	NSString *path = [self pathForTemporaryFileWithPrefix:@"download" withDir:pathDir];
	debug(@"Creating temp file for download at path %@", path);

	int fileDescriptor = open( [path fileSystemRepresentation], O_WRONLY | O_CREAT | O_EXCL, 0644 );
	if ( fileDescriptor < 0 )
	{
		return [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
	}
	self.fTempFilePath = path;
	self.fTempFile = [[[NSFileHandle alloc] initWithFileDescriptor:fileDescriptor closeOnDealloc:YES] autorelease];
	return nil;
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
	if ( ! fIsDone )
	{
		[self receiveResponse:response];
	}
	completionHandler( NSURLSessionResponseAllow );
}

- (void)receiveResponse:(NSURLResponse *)response
{
	// Initial response phase (end of headers)
	self.fResponse = (NSHTTPURLResponse *)response;

	debug(@"Got inital response / headers - status: %i", self.fResponse.statusCode);

	self.fNetworkRequestState.fResponseHeaders = self.fResponse.allHeaderFields;

	if ( Upload != self.fRequestParameters.fProgressDirection )
	{
		self.fNetworkRequestState.fBytesEstimated = self.fResponse.expectedContentLength;
		self.fNetworkRequestState.fBytesTransferred = 0;
	}

	if ( Download == self.fRequestParameters.fProgressDirection )
	{
		self.fNetworkRequestState.fStatus = self.fResponse.statusCode;
		self.fNetworkRequestState.fPhase = @"began";
		[self post];
	}

	[self discardTempFile];
	[self.fData setLength:0];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data
{
	debug(@"Got some data");

	if ( fIsDone )
	{
		return;
	}

	if ( nil == self.fTempFile )
	{
		// We only want to write result to file if result was success and a response file was indicated.  We create it
		// here because there's no point in creating it until we actually have some data to write to it.
		//
		if ( ( 200 == self.fResponse.statusCode ) && ( self.fRequestParameters.fResponse ) )
		{
			NSError *error = [self createTempFile];
			if ( error )
			{
				[self failWithError:error];
				[dataTask cancel];
				return;
			}
		}
	}

	long long totalLength = 0;

	if ( self.fTempFile )
	{
		[self.fTempFile writeData:data];
		totalLength = [self.fTempFile seekToEndOfFile]; // Also positions for next write, if any...
	}
	else
	{
		[self.fData appendData:data];
		totalLength = self.fData.length;
	}

	if ( Upload != self.fRequestParameters.fProgressDirection )
	{
		self.fNetworkRequestState.fBytesTransferred = totalLength;
	}

	if ( Download == self.fRequestParameters.fProgressDirection )
	{
		self.fNetworkRequestState.fPhase = @"progress";
		[self post];
	}
}

- (void)finishLoading
{
	// This method is called when the response is complete and no further data is coming

	debug(@"Got response");

	NSMutableData *data = self.fData;

	if ( nil != self.fTempFile )
	{
		[self.fTempFile closeFile];
		self.fTempFile = nil;
		fIsDone = true;
		performOnMainThread( ^{ [self finishDownload]; } );
		return;
	}
	else
	{
		// Output to Lua string...
		//
		debug(@"Got response of length: %i", data.length);

		NSString* charset = self.fResponse.textEncodingName;
		if ( charset )
		{
			debug(@"Charset from protocol: %@", charset);
			[self.fNetworkRequestState setDebugValue: charset forKey: @"charset"];
			[self.fNetworkRequestState setDebugValue: @"protocol" forKey: @"charsetSource"];
		}
		else if ( isContentTypeText( self.fResponse.MIMEType ) )
		{
			NSString* prefix = [[[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, fmin([data length],1000))] encoding:NSASCIIStringEncoding] autorelease];
			charset = getEncodingFromContent( self.fResponse.MIMEType, prefix );
			if ( charset )
			{
				debug(@"Charset from content: %@", charset);
				[self.fNetworkRequestState setDebugValue: charset forKey: @"charset"];
				[self.fNetworkRequestState setDebugValue: @"content" forKey: @"charsetSource"];
			}
			else
			{
				charset = @"UTF-8";
				debug(@"Charset implicit (text default): %@", charset);
				[self.fNetworkRequestState setDebugValue: charset forKey: @"charset"];
				[self.fNetworkRequestState setDebugValue: @"implicit" forKey: @"charsetSource"];
			}
		}

		NSStringEncoding encoding = 0;
		if ( charset )
		{
			encoding = CFStringConvertEncodingToNSStringEncoding(CFStringConvertIANACharSetNameToEncoding((CFStringRef)charset));
			debug(@"Got encoding: %i", encoding);
			if ( (int)encoding <= 0 )
			{
				debug(@"Character encoding specified was invalid (was: %@), will decode content using UTF-8 instead", charset);
				encoding = NSUTF8StringEncoding;
			}
		}

		if ( 0 != encoding )
		{
			debug(@"writing data as text to response string");
			NSString *responseString = [[NSString alloc] initWithData:data encoding:encoding];
			if (responseString != nil)
			{
				self.fNetworkRequestState.fResponse = responseString;
				[responseString autorelease];
				self.fNetworkRequestState.fResponseType = @"text";
			}
			else
			{
				self.fNetworkRequestState.fResponse = data;
				self.fNetworkRequestState.fResponseType = @"binary";
			}
		}
		else
		{
			debug(@"writing binary data to response string");
			self.fNetworkRequestState.fResponse = data;
			self.fNetworkRequestState.fResponseType = @"binary";
		}
	}

	self.fNetworkRequestState.fStatus = self.fResponse.statusCode;
	self.fNetworkRequestState.fPhase = @"ended";
	[self post];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didSendBodyData:(int64_t)bytesSent totalBytesSent:(int64_t)totalBytesSent totalBytesExpectedToSend:(int64_t)totalBytesExpectedToSend
{
	// Body upload status for PUT/POST requests; a body sent again (307, 308, a refused HTTP/2 stream) counts once

	if ( fIsDone )
	{
		return;
	}

	if ( Upload == self.fRequestParameters.fProgressDirection )
	{
		long long bytesTransferred = MIN( totalBytesSent, self.fRequestParameters.fRequestBodySize );
		self.fNetworkRequestState.fBytesTransferred = MAX( self.fNetworkRequestState.fBytesTransferred, bytesTransferred );
		self.fNetworkRequestState.fPhase = @"progress";
		[self post];
	}

	debug(@"Sent body data - bytes: %lld, total bytes: %lld, expected total bytes: %lld", bytesSent, totalBytesSent, totalBytesExpectedToSend);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task needNewBodyStream:(void (^)(NSInputStream *))completionHandler
{
	completionHandler( [self bodyFileStream] );
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler
{
	completionHandler( self.fRequestParameters.fHandleRedirects ? request : nil );
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
	if ( fIsDone )
	{
		[self discardTempFile];
	}
	else if ( nil == error )
	{
		[self finishLoading];
	}
	else if ( isCancelledError( error ) )
	{
		[self stop];
		performOnMainThread( ^{ [self finish]; } );
	}
	else
	{
		[self failWithError:error];
	}
}

- (void)failWithError:(NSError *)theError
{
	[self discardTempFile];

	NSString *errorMessage = [theError localizedDescription];

	if ([self reportErrors])
	{
		error(@"network request failed: %@ [%d: %@]",
				self.fRequestParameters.fRequestURL, theError.code, errorMessage);
	}

	[self.fNetworkRequestState setDebugValue: errorMessage forKey: @"errorMessage"];

	self.fNetworkRequestState.fIsError = true;
	self.fNetworkRequestState.fResponse = errorMessage;
	self.fNetworkRequestState.fResponseType = @"text";
	self.fNetworkRequestState.fStatus = -1;
	self.fNetworkRequestState.fPhase = @"ended";
	[self post];
}

@end

// ----------------------------------------------------------------------------

@implementation CoronaURLSessionTransport
{
	NSOperationQueue* fDelegateQueue;
	NSURLSession* fSession;
	NSMutableSet* fRequests;
}

-(id)init
{
	self = [super init];
	if ( self )
	{
		fDelegateQueue = [[NSOperationQueue alloc] init];
		fDelegateQueue.maxConcurrentOperationCount = 1;
		fSession = [[NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:fDelegateQueue] retain];
		fRequests = [[NSMutableSet alloc] init];
	}
	return self;
}

-(void)dealloc
{
	[fRequests release];
	[fSession release];
	[fDelegateQueue release];
	[super dealloc];
}

-(CoronaURLSessionRequest*)requestWithParameters:(NetworkRequestParameters*)requestParams luaState:(lua_State*)luaState
{
	CoronaURLSessionRequest* sessionRequest = [[[CoronaURLSessionRequest alloc] initWithParameters:requestParams transport:self luaState:luaState] autorelease];
	[fRequests addObject:sessionRequest];
	return sessionRequest;
}

-(void)startRequest:(CoronaURLSessionRequest*)sessionRequest withURLRequest:(NSURLRequest*)request
{
	[sessionRequest startWithSession:fSession request:request queue:fDelegateQueue];
}

-(void)requestDidFinish:(CoronaURLSessionRequest*)sessionRequest
{
	[fRequests removeObject:sessionRequest];
}

-(void)cancelAllRequests
{
	NSArray* requests = [fRequests allObjects];
	for ( CoronaURLSessionRequest* sessionRequest in requests )
	{
		[sessionRequest abandon];
	}

	NSOperation* stop = [NSBlockOperation blockOperationWithBlock:^{ [requests makeObjectsPerformSelector:@selector(stop)]; }];
	[fDelegateQueue addOperations:@[ stop ] waitUntilFinished:YES];
}

-(void)invalidate
{
	[self cancelAllRequests];
	[fSession invalidateAndCancel];
}

@end

// ----------------------------------------------------------------------------
