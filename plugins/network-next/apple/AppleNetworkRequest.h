//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#import <Foundation/Foundation.h>

#import "CoronaRuntime.h"

#import "AppleNetworkSupport.h"

// ----------------------------------------------------------------------------

@interface CoronaURLRequest : NSMutableURLRequest

-(id)initWithNetworkRequestParameters:(NetworkRequestParameters*) requestParams error:(NSError**) error;

@end

// ----------------------------------------------------------------------------

@class CoronaURLSessionTransport;

// One request, from the call to its last event. It is the delegate of its own session task.
@interface CoronaURLSessionRequest : NSObject <NSURLSessionDataDelegate>

@property (nonatomic, readonly) NSRequestCanceller* fRequestCanceller;

-(void)cancel;

@end

// ----------------------------------------------------------------------------

// The session shared by the requests of one loaded library; used on the main thread only.
@interface CoronaURLSessionTransport : NSObject <NSURLSessionDelegate>

-(CoronaURLSessionRequest*)requestWithParameters:(NetworkRequestParameters*)requestParams luaState:(lua_State*)luaState;
-(void)startRequest:(CoronaURLSessionRequest*)sessionRequest withURLRequest:(NSURLRequest*)request;
-(void)cancelAllRequests;
-(void)invalidate;

@end

// ----------------------------------------------------------------------------
