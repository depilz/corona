//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package network;

import java.io.*;
import java.net.*;
import java.util.*;
import java.util.regex.*;
import java.util.concurrent.atomic.*;
import java.nio.charset.*;

import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

import com.naef.jnlua.*;

import com.ansca.corona.*;
import com.ansca.corona.notifications.*;

// Needed for CoronaFileSpec (on-device, for resource files)
//
import android.content.Context;
import android.util.Base64;

/**
 * Implements the network request() function in Lua.
 */

public class NetworkRequest implements com.naef.jnlua.NamedJavaFunction
{
	private LuaLoader fLoader;

	private static final String EVENT_NAME = "networkRequest";

	// Requests of this runtime from the call until their references are released, by serial number.
	private final Map<Integer, AsyncNetworkRequestRunnable> fOpenRequests = new ConcurrentHashMap<Integer, AsyncNetworkRequestRunnable>();
	private int fLastSerial = 0;

	// Registry references in this runtime's Lua state.
	private int fNewProxyRef = CoronaLua.REFNIL;
	private int fIdPrototypeRef = CoronaLua.REFNIL;
	private int fIdTableRef = CoronaLua.REFNIL; // request id -> serial while open, then its last cancel flag; weak keys
	private int fHeaderMetatableRef = CoronaLua.REFNIL;
	private int fCallMethodRef = CoronaLua.REFNIL;

	// Created with the first runtime, so it reads the process defaults before other code can replace them.
	private final TransportGate fGate = TransportGate.INSTANCE;

	private static final String HEADER_METATABLE =
		"local type, pairs, lower = type, pairs, string.lower\n" +
		"return { __index = function(headers, name)\n" +
		"	if type(name) ~= 'string' then return nil end\n" +
		"	name = lower(name)\n" +
		"	for key, value in pairs(headers) do\n" +
		"		if lower(key) == name then return value end\n" +
		"	end\n" +
		"end }\n";

	// LuaState.getField() takes only tables, so a Java object's method is looked up in Lua.
	private static final String CALL_METHOD =
		"return function(object, name, ...) return object[name](object, ...) end\n";

	/** Must be called before the runtime's app code runs, which could replace the global newproxy. */
	public NetworkRequest(LuaLoader loader, LuaState luaState)
	{
		this.fLoader = loader;

		luaState.load(HEADER_METATABLE, "=network");
		luaState.call(0, 1);
		this.fHeaderMetatableRef = luaState.ref(LuaState.REGISTRYINDEX);

		luaState.load(CALL_METHOD, "=network");
		luaState.call(0, 1);
		this.fCallMethodRef = luaState.ref(LuaState.REGISTRYINDEX);

		luaState.getGlobal("newproxy");
		if (!luaState.isFunction(-1))
		{
			luaState.pop(1);
			error("newproxy is missing, so request ids are Java objects");
			return;
		}
		this.fNewProxyRef = luaState.ref(LuaState.REGISTRYINDEX);

		luaState.rawGet(LuaState.REGISTRYINDEX, this.fNewProxyRef);
		luaState.pushBoolean(true);
		luaState.call(1, 1);
		luaState.getMetatable(-1);
		luaState.pushJavaFunction(new IdToString());
		luaState.setField(-2, "__tostring");
		luaState.pushJavaFunction(new IdIndex());
		luaState.setField(-2, "__index");
		luaState.pop(1);
		this.fIdPrototypeRef = luaState.ref(LuaState.REGISTRYINDEX);

		luaState.newTable();
		luaState.newTable();
		luaState.pushString("k");
		luaState.setField(-2, "__mode");
		luaState.setMetatable(-2);
		this.fIdTableRef = luaState.ref(LuaState.REGISTRYINDEX);
	}

	public void abortOpenConnections( CoronaRuntime runtime )
	{
		LuaState luaState = runtime.getLuaState();
		for ( AsyncNetworkRequestRunnable request : this.fOpenRequests.values() )
		{
			debug("Aborting connection");
			request.cancel( luaState );
		}

		CoronaLua.deleteRef( luaState, this.fNewProxyRef );
		CoronaLua.deleteRef( luaState, this.fIdPrototypeRef );
		CoronaLua.deleteRef( luaState, this.fIdTableRef );
		CoronaLua.deleteRef( luaState, this.fHeaderMetatableRef );
		CoronaLua.deleteRef( luaState, this.fCallMethodRef );
		this.fNewProxyRef = this.fIdPrototypeRef = this.fIdTableRef = this.fHeaderMetatableRef = this.fCallMethodRef = CoronaLua.REFNIL;
	}

	/** Cancels the request whose id is at index, as network.cancel() does; returns false if it is not a request id. */
	public boolean cancel( LuaState luaState, int index )
	{
		if ( luaState.isJavaObject( index, AtomicBoolean.class ) )
		{
			AtomicBoolean isCancelled = luaState.toJavaObject( index, AtomicBoolean.class );
			isCancelled.set( true );
			for ( AsyncNetworkRequestRunnable request : this.fOpenRequests.values() )
			{
				if ( request.requestState.isRequestCancelled == isCancelled )
				{
					request.cancel( luaState );
				}
			}
			return true;
		}

		Object entry = idEntry( luaState, index );
		if ( entry instanceof Integer )
		{
			this.fOpenRequests.get( entry ).cancel( luaState );
		}
		else if ( entry instanceof Boolean )
		{
			setIdEntry( luaState, index, true );
		}
		return null != entry;
	}

	// Leaves a new request id on the stack and returns a registry reference to it.
	private int pushNewId( LuaState luaState, int serial )
	{
		luaState.rawGet(LuaState.REGISTRYINDEX, this.fNewProxyRef);
		luaState.rawGet(LuaState.REGISTRYINDEX, this.fIdPrototypeRef);
		luaState.call(1, 1);
		int idIndex = luaState.getTop();
		setIdEntry( luaState, idIndex, serial );
		luaState.pushValue( idIndex );
		return luaState.ref(LuaState.REGISTRYINDEX);
	}

	// The serial (Integer) of an open request's id at index, the last cancel flag (Boolean) of an ended one, else null.
	private Object idEntry( LuaState luaState, int index )
	{
		if ( this.fIdTableRef == CoronaLua.REFNIL || luaState.type( index ) != LuaType.USERDATA )
		{
			return null;
		}
		index = CoronaLua.normalize( luaState, index );
		luaState.rawGet(LuaState.REGISTRYINDEX, this.fIdTableRef);
		luaState.pushValue( index );
		luaState.rawGet( -2 );
		Object entry = null;
		if ( luaState.type( -1 ) == LuaType.NUMBER )
		{
			entry = luaState.toInteger( -1 );
		}
		else if ( luaState.type( -1 ) == LuaType.BOOLEAN )
		{
			entry = luaState.toBoolean( -1 );
		}
		luaState.pop( 2 );
		return entry;
	}

	private void setIdEntry( LuaState luaState, int index, Object entry )
	{
		index = CoronaLua.normalize( luaState, index );
		luaState.rawGet(LuaState.REGISTRYINDEX, this.fIdTableRef);
		luaState.pushValue( index );
		if ( entry instanceof Boolean )
		{
			luaState.pushBoolean( (Boolean)entry );
		}
		else
		{
			luaState.pushInteger( (Integer)entry );
		}
		luaState.rawSet( -3 );
		luaState.pop( 1 );
	}

	// The cancel flag an id stands for: an open request's own, or a copy of an ended one's last value.
	private AtomicBoolean idFlag( Object entry )
	{
		if ( entry instanceof Integer )
		{
			return this.fOpenRequests.get( entry ).requestState.isRequestCancelled;
		}
		return new AtomicBoolean( Boolean.TRUE.equals( entry ) );
	}

	private class IdToString implements JavaFunction
	{
		@Override
		public int invoke( LuaState luaState )
		{
			luaState.pushString( Boolean.toString( idFlag( idEntry( luaState, 1 ) ).get() ) );
			return 1;
		}
	}

	private class IdIndex implements JavaFunction
	{
		@Override
		public int invoke( LuaState luaState )
		{
			if ( luaState.type( 2 ) != LuaType.STRING )
			{
				return 0;
			}
			luaState.pushJavaFunction( new IdMethod( luaState.toString( 2 ) ) );
			return 1;
		}
	}

	// A method of the id's cancel flag (get, set, compareAndSet, ...), called with the flag in place of the id.
	private class IdMethod implements JavaFunction
	{
		private final String fName;

		IdMethod( String name )
		{
			this.fName = name;
		}

		@Override
		public int invoke( LuaState luaState )
		{
			int argCount = luaState.getTop();
			Object entry = idEntry( luaState, 1 );
			AtomicBoolean isCancelled = idFlag( entry );

			luaState.rawGet( LuaState.REGISTRYINDEX, fCallMethodRef );
			luaState.pushJavaObjectRaw( isCancelled );
			luaState.pushString( this.fName );
			for ( int i = 2; i <= argCount; i++ )
			{
				luaState.pushValue( i );
			}
			luaState.call( argCount + 1, LuaState.MULTRET );
			int resultCount = luaState.getTop() - argCount;

			if ( entry instanceof Integer && isCancelled.get() )
			{
				fOpenRequests.get( entry ).cancel( luaState );
			}
			else if ( entry instanceof Boolean )
			{
				setIdEntry( luaState, 1, isCancelled.get() );
			}
			return resultCount;
		}
	}

	private CoronaRuntimeTaskDispatcher dispatcherFor( LuaState luaState )
	{
		CoronaRuntimeTaskDispatcher runtimeTaskDispatcher = new CoronaRuntimeTaskDispatcher(luaState);
		if (runtimeTaskDispatcher.isRuntimeUnavailable()) {
			// The resulting task dispatcher does not have an associated runtime.
			// This means the Lua state's runtime was destroyed or it is using a Lua coroutine.
			// So, attempt to use the last Corona runtime's dispatcher that loaded the "network" library.
			runtimeTaskDispatcher = fLoader.getRuntimeTaskDispatcher();
		}
		return runtimeTaskDispatcher;
	}

	public static void debug( String message, Object ... vargs )
	{
		//System.out.println("NETWORK DEBUG: " + String.format(message, vargs));
	}

	public static void error( String message, Object ... vargs )
	{
		if (vargs.length > 0) {
			android.util.Log.e("Corona", "ERROR: network: " + String.format(message, vargs));
		} else {
			android.util.Log.e("Corona", "ERROR: network: " + message);
		}
	}

	public static void paramValidationFailure( LuaState luaState, String message, Object ... vargs )
	{
		// For now we're just going to log this.  We take a LuaState in case we decide at some point that
		// we want to do more (like maybe throw a Lua exception).
		//

		// Our version of JNLua doesn't implement luaL_where so no location info for us on Android

		error(String.format(message, vargs));
	}

	// Concatenate header values from the list of header values for a given header, per
	// the HTTP protocol rules...
	//
	private static String concatHeaderValues( List<String> strings )
	{
		// RFC 2616, Section "4.2 Message Headers" says:
		//
		// Multiple message-header fields with the same field-name MAY be
		// present in a message if and only if the entire field-value for that
		// header field is defined as a comma-separated list [i.e., #(values)].
		// It MUST be possible to combine the multiple header fields into one
		// "field-name: field-value" pair, without changing the semantics of the
		// message, by appending each subsequent field-value to the first, each
		// separated by a comma.
		//
		StringBuilder sb = new StringBuilder();
		String sep = "";
		for ( String s: strings )
		{
			sb.append(sep).append(s);
			sep = ",";
		}
		return sb.toString();
	}

	// Parse the "charset" parameter, if any, from a Content-Type header
	//
	private static String getContentTypeEncoding( String contentTypeHeader )
	{
		String charset = null;
		if ( null != contentTypeHeader )
		{
			String[] values = contentTypeHeader.split(";");

			for (String value : values)
			{
				value = value.trim();

				if (value.toLowerCase().startsWith("charset="))
				{
					charset = value.substring("charset=".length());
					debug("Explicit charset was found in content type, was: %s", charset);
				}
			}
		}
		return charset;
	}

	private static boolean isContentTypeXML ( String contentType )
	{
		Pattern regex = Pattern.compile("^application/(?:\\w+)[+]xml"); // application/rss+xml, many others
		Matcher applicationPlusXmlPatthernMatcher = regex.matcher(contentType);

		return (
			contentType.startsWith("text/xml") ||
			contentType.startsWith("application/xml") ||
			contentType.startsWith("application/xhtml") ||
			applicationPlusXmlPatthernMatcher.find()
		);
	}

	private static boolean isContentTypeHTML ( String contentType )
	{
		return (
			contentType.startsWith("text/html") ||
			contentType.startsWith("application/xhtml")
		);
	}

	private static boolean isContentTypeText ( String contentType )
	{
		// Text types, use utf-8 to decode if no encoding specified
		//
		return (
			NetworkRequest.isContentTypeXML(contentType) ||
			NetworkRequest.isContentTypeHTML(contentType) ||
			contentType.startsWith("text/") ||
			contentType.startsWith("application/json") ||
			contentType.startsWith("application/javascript") ||
			contentType.startsWith("application/x-javascript") ||
			contentType.startsWith("application/ecmascript") ||
			contentType.startsWith("application/x-www-form-urlencoded")
		);
	}

	// For structured text types (html or xml) look for embedded encoding.  Here is a good overview of the
	// state of this problem:
	//
	//     http://en.wikipedia.org/wiki/Character_encodings_in_HTML
	//
	private static String getEncodingFromContent ( String contentType, String content )
	{
		// Note: This logic accomodates the fact that application/xhtml (and the -xml variant) is both XML
		//       and HTML, and the rule is to use the XML encoding if present, else HTML.
		//
		String charset = null;

		debug("Looking for embedded encoding in content: <BODY>%s</BODY>", content);

		if (NetworkRequest.isContentTypeXML(contentType))
		{
			// Look in XML encoding meta header (ex: http://www.nasa.gov/rss/breaking_news.rss)
			//
			//   <?xml version="1.0" encoding="utf-8"?>
			//
			Pattern xmlMetaPattern = Pattern.compile("<?xml\\b[^>]*\\bencoding=[\'\"]([a-zA-Z0-9_\\-]+)[\'\"].*[^>]*?>", Pattern.CASE_INSENSITIVE);
			Matcher xmlMetaMatcher = xmlMetaPattern.matcher(content);
			if (xmlMetaMatcher.find())
			{
				charset = xmlMetaMatcher.group(1);
				debug("Found charset in XML meta header encoding attribute: %s", charset);
			}
		}

		if ((null == charset) && (NetworkRequest.isContentTypeHTML(contentType)))
		{
			// Look in HTML meta "charset" tag (ex: http://www.android.com)
			//
			//   <meta charset="utf-8">
			//
			Pattern metaCharsetPattern = Pattern.compile("<meta\\b[^>]*\\bcharset=[\'\"]([a-zA-Z0-9_\\-]+)[\'\"][^>]*>", Pattern.CASE_INSENSITIVE);
			Matcher metaCharsetMatcher = metaCharsetPattern.matcher(content);
			if (metaCharsetMatcher.find())
			{
				charset = metaCharsetMatcher.group(1);
				debug("Found charset in HTML meta charset header: %s", charset);
			}

			if ( null == charset )
			{
				// Look in HTML HTTP Content-Type meta header (ex: http://www.cnn.com)
				//
				//   <meta http-equiv="Content-Type" content="text/html; charset=utf-8">
				//
				// First we need to find the full tag for this header.  Since the attributes may be in any order, we will have to do a
				// second pass to extract the charset out of the "content" attribute.
				//
				Pattern metaHttpCtHeaderPattern = Pattern.compile("<meta\\b[^>]*\\bhttp-equiv=[\'\"](?:Content-Type)[\'\"][^>]*>", Pattern.CASE_INSENSITIVE);
				Matcher metaHttpCtHeaderMatcher = metaHttpCtHeaderPattern.matcher(content);
				if ( metaHttpCtHeaderMatcher.find() )
				{
					String httpMetaCtHeader = metaHttpCtHeaderMatcher.group();
					debug("Found httpMetaCtHeader: %s", httpMetaCtHeader);

					Pattern metaHttpCtCharsetPattern = Pattern.compile("\\bcharset=([a-zA-Z0-9_\\-]+)\\b", Pattern.CASE_INSENSITIVE);
					Matcher metaHttpCtCharsetMatcher = metaHttpCtCharsetPattern.matcher(httpMetaCtHeader);
					if ( metaHttpCtCharsetMatcher.find() )
					{
						charset = metaHttpCtCharsetMatcher.group(1);
						debug("Found charset in meta Content-Type header: %s", charset);
					}
				}
			}
		}

		return charset;
	}

	private enum ProgressDirection
	{
		UPLOAD, DOWNLOAD, NONE;

		public static ProgressDirection fromString( String progress )
		{
			ProgressDirection direction = null;

			if ( null != progress )
			{
				if ( "upload".equalsIgnoreCase( progress ) )
				{
					direction = UPLOAD;
				}
				else if ( "download".equalsIgnoreCase( progress ) )
				{
					direction = DOWNLOAD;
				}
			}
			else
			{
				direction = NONE;
			}
			return direction;
		}

		public static String toString( ProgressDirection progress )
		{
			String direction = null;

			switch( progress )
			{
				case UPLOAD:
					direction = "upload";
					break;
				case DOWNLOAD:
					direction = "download";
					break;
				default:
					direction = "none";
					break;
			}

			return direction;
		}
	}

	private class CoronaFileSpec
	{
		public String 	filename = null;
		public Object 	baseDirectory = null;
		public String 	fullPath = null;
		public Boolean 	isResourceFile = false;

		public CoronaFileSpec( String filename, Object baseDirectory, String fullPath, Boolean isResourceFile )
		{
			this.filename = filename;
			this.baseDirectory = baseDirectory;
			this.fullPath = fullPath;
			this.isResourceFile = isResourceFile;
		}

		public InputStream getInputStream( ) throws IOException
		{
			InputStream is = null;

			if ( this.fullPath.startsWith("content://"))
			{
				Context context = CoronaEnvironment.getApplicationContext();
				is = context.getContentResolver().openInputStream(android.net.Uri.parse(this.fullPath));
			}
			else if ( ! this.isResourceFile )
			{
				is = new FileInputStream( this.fullPath );
			}
			else
			{
				// The big issue is that on-device, when using either null or the explicit system.ResourceDirectory,
				// system.pathForFile returns the filename as the path.  It appears that it is then up to the Android
				// programmer to understand that this is the case, and to use the Android resource APIs to access the
				// file contents.
				//
				Context context = CoronaEnvironment.getApplicationContext();
				is = context.getResources().getAssets().open(this.filename);
			}

			return is;
		}

		public long getFileSize( ) throws IOException
		{
			long length = -1;

			if ( this.fullPath.startsWith("content://") )
			{
				// Only its provider knows the size, and one that does not give it answers -1 or 0.
				Context context = CoronaEnvironment.getApplicationContext();
				android.content.res.AssetFileDescriptor content = context.getContentResolver().openAssetFileDescriptor(android.net.Uri.parse(this.fullPath), "r");
				if ( content.getLength() > 0 )
				{
					length = content.getLength();
				}
				content.close();
			}
			else if ( ! this.isResourceFile )
			{
				length = new File( this.fullPath ).length();
			}
			else
			{
				InputStream is = this.getInputStream();
				length = is.available();
				is.close();
			}

			return length;
		}
	}

	private class NetworkRequestState
	{
		public Boolean 						isError 			= false;
		public String 						name 				= EVENT_NAME;
		public String 						phase 				= "began";
		public int 							status 				= -1;
		public String  						url 				= null;
		public Map<String, List<String>> 	responseHeaders 	= null;
		public String 						responseType 		= "text";
		public Object 						response 			= null; // String, byte[], or CoronaFileSpec
		public AtomicBoolean				isRequestCancelled 	= null;
		public int							requestIdRef 		= CoronaLua.REFNIL; // the id when it is a Lua value
		public long 						bytesTransferred 	= 0;
		public long 						bytesEstimated 		= 0;
		public Map<String, String> 			debugValues 		= null;

		public NetworkRequestState ( String url, Boolean isDebug )
		{
			this.url = url;
			this.isRequestCancelled = new AtomicBoolean( false );

			if ( isDebug )
			{
				this.debugValues = new HashMap<String, String>();
				this.debugValues.put("isDebug", "true");
			}
		}

		public NetworkRequestState ( NetworkRequestState baseRequest )
		{
			this.isError 			= baseRequest.isError;
			this.name 				= baseRequest.name;
			this.phase 				= baseRequest.phase;
			this.status 			= baseRequest.status;
			this.url     			= baseRequest.url;
			this.responseHeaders 	= baseRequest.responseHeaders;
			this.responseType 		= baseRequest.responseType;
			this.response 			= baseRequest.response;
			this.isRequestCancelled = baseRequest.isRequestCancelled;
			this.requestIdRef 		= baseRequest.requestIdRef;
			this.bytesTransferred 	= baseRequest.bytesTransferred;
			this.bytesEstimated 	= baseRequest.bytesEstimated;
			this.debugValues 		= baseRequest.debugValues;
		}

		public void setDebugValue( String key, String value )
		{
			if ( null != this.debugValues )
			{
				this.debugValues.put(key, value);
			}
		}

		public int push( LuaState luaState )
		{
			int luaTableStackIndex = luaState.getTop();

			luaState.pushBoolean(this.isError);
			luaState.setField(luaTableStackIndex, "isError");

			luaState.pushString(this.name);
			luaState.setField(luaTableStackIndex, "name");

			luaState.pushString(this.phase);
			luaState.setField(luaTableStackIndex, "phase");

			if ( this.requestIdRef != CoronaLua.REFNIL )
			{
				luaState.rawGet(LuaState.REGISTRYINDEX, this.requestIdRef);
			}
			else
			{
				luaState.pushJavaObjectRaw(this.isRequestCancelled);
			}
			luaState.setField(luaTableStackIndex, "requestId");

			luaState.pushNumber(this.status);
			luaState.setField(luaTableStackIndex, "status");

			luaState.pushString(this.url);
			luaState.setField(luaTableStackIndex, "url");

			if ( null != this.responseHeaders )
			{
				Map<String, String> headers = NetworkRequest.luaHeaders(this.responseHeaders);
				luaState.newTable(0, headers.size());
				int luaHeaderTableStackIndex = luaState.getTop();

				// Write response headers to table
				//
				for ( Map.Entry<String, String> entry : headers.entrySet() )
				{
					debug("Processing header: %s", entry.getKey());
					luaState.pushString(entry.getValue());
					luaState.setField(luaHeaderTableStackIndex, entry.getKey());
				}

				if ( fHeaderMetatableRef != CoronaLua.REFNIL )
				{
					luaState.rawGet(LuaState.REGISTRYINDEX, fHeaderMetatableRef);
					luaState.setMetatable(luaHeaderTableStackIndex);
				}

				luaState.setField(luaTableStackIndex, "responseHeaders");
			}

			if ( null != this.response )
			{
				luaState.pushString(this.responseType);
				luaState.setField(luaTableStackIndex, "responseType");

				// This can be string, byte array, or table of filename/baseDirectory
				//
				if ( this.response instanceof String )
				{
					luaState.pushString((String)this.response);
				}
				else if ( this.response instanceof byte[] )
				{
					luaState.pushString((byte[])this.response);
				}
				else if ( this.response instanceof CoronaFileSpec )
				{
					CoronaFileSpec fileSpec = (CoronaFileSpec)this.response;

					luaState.newTable(0, 3);
					int luaResponseTableStackIndex = luaState.getTop();

					luaState.pushString(fileSpec.filename);
					luaState.setField(luaResponseTableStackIndex, "filename");

					luaState.pushJavaObject(fileSpec.baseDirectory);
					luaState.setField(luaResponseTableStackIndex, "baseDirectory");

					luaState.pushString(fileSpec.fullPath);
					luaState.setField(luaResponseTableStackIndex, "fullPath");
				}

				luaState.setField(luaTableStackIndex, "response");
			}

			luaState.pushNumber(this.bytesTransferred);
			luaState.setField(luaTableStackIndex, "bytesTransferred");

			luaState.pushNumber(this.bytesEstimated);
			luaState.setField(luaTableStackIndex, "bytesEstimated");

			if ( null != this.debugValues )
			{
				luaState.newTable(0, this.debugValues.size());
				int luaHeaderTableStackIndex = luaState.getTop();

				// Write debug values to table
				//
				for ( Map.Entry<String, String> entry : this.debugValues.entrySet() )
				{
					String header = entry.getKey();
					String value = entry.getValue();

					debug("Writing debug value - %s: %s", header, value);

					luaState.pushString(value);
					luaState.setField(luaHeaderTableStackIndex, header);
				}

				luaState.setField(luaTableStackIndex, "debug");
			}

			return 1; // We left 1 item (the table) on the stack
		}
	}

	private class LuaCallback
	{
		private int luaFunctionReferenceKey = CoronaLua.REFNIL;
		private CoronaRuntimeTaskDispatcher taskDispatcher = null;
		private final long 	minNotificationIntervalMs 	= 1000;
		private String 		lastNotificationPhase 		= null;
		private long 		lastNotificationTime 		= 0;


		public LuaCallback( int luaFunctionReferenceKey, CoronaRuntimeTaskDispatcher taskDispatcher )
		{
			this.luaFunctionReferenceKey = luaFunctionReferenceKey;
			this.taskDispatcher = taskDispatcher;
		}

		public boolean call ( final NetworkRequestState baseNetworkRequest )
		{
			return this.call( baseNetworkRequest, false );
		}

		public boolean call ( final NetworkRequestState baseNetworkRequest, boolean shouldUnregister )
		{
			synchronized( this )
			{
				if ( this.luaFunctionReferenceKey == CoronaLua.REFNIL )
				{
					debug("Attempt to post call to callback after it was unregistered, ignoring");
					return false;
				}
				if ( this.taskDispatcher == null )
				{
					debug("Attempt to post call to callback without a CoronaRuntimeTaskDispatcher");
					return false;
				}

				final LuaCallback callback = this;
				final boolean willUnregister = shouldUnregister;

				// We call the callback conditionally based on the following:
				//
				// Rule 1: We don't send notifications if the request has been cancelled.
				//
				if (baseNetworkRequest.isRequestCancelled.get())
				{
					debug("Attempt to post call to callback after cancelling, ignoring");
					return false; // We did not post the callback
				}

				// Rule 2: We don't send multiple notifications of the same type (phase) within a certain interval, in
				//         order to avoid overrunning the listener.
				//
				long currentTime = System.currentTimeMillis();
				if ( baseNetworkRequest.phase.equals( this.lastNotificationPhase ) && ( ( this.lastNotificationTime + this.minNotificationIntervalMs ) > currentTime ) )
				{
					debug("Attempt to post call to callback for phase \"%s\" within notification interval, ignoring", baseNetworkRequest.phase);
					return false; // We did not post the callback
				}
				else
				{
					this.lastNotificationPhase = baseNetworkRequest.phase;
					this.lastNotificationTime = currentTime;
				}

				// We need to make a local copy of the NetworkRequest state, since this notification is getting posted to the Lua
				// thread and the IO thread will continue to update the base NetworkRequest object.
				//
				final NetworkRequestState networkRequest = new NetworkRequestState(baseNetworkRequest);

				// Create a task that will call the given Lua function.
				// This task's executeUsing() method will be called on the Corona runtime thread, just before rendering a frame.
				//
				com.ansca.corona.CoronaRuntimeTask task = new com.ansca.corona.CoronaRuntimeTask()
				{
					@Override
					public void executeUsing(CoronaRuntime runtime)
					{
						int luaFunctionReferenceKey = callback.luaFunctionReferenceKey;
						if (luaFunctionReferenceKey == CoronaLua.REFNIL)
						{
							debug("Attempt to post call to callback after it was unregistered, ignoring (Corona thread)");
							return;
						}

						if (networkRequest.isRequestCancelled.get())
						{
							debug("Attempt to call to callback posted before cancelling, after cancelling, ignoring");
							return;
						}

						debug("Executing callback - thread: %d", Thread.currentThread().getId());
						debug("Executing callback - runtime luaState: %s", Integer.toHexString(System.identityHashCode(runtime.getLuaState())));

						try
						{
							debug("Calling Lua callback");

							LuaState luaState = runtime.getLuaState();
							CoronaLua.newEvent( luaState, EVENT_NAME);
							networkRequest.push( luaState );
							try
							{
								CoronaLua.dispatchEvent( luaState, luaFunctionReferenceKey, 0 );
							}
							catch (LuaRuntimeException lre)
							{
								// Get the Lua stacktrace into a string so we can log it
								ByteArrayOutputStream baos = new ByteArrayOutputStream();
								PrintStream ps = new PrintStream(baos);
								lre.printLuaStackTrace(ps);
								String luaStackTrace = baos.toString("UTF8");
								luaStackTrace = luaStackTrace.replace("com.naef.jnlua.LuaRuntimeException: ", "");

								// The Lua stack is not arranged so that CoronaLuaErrorHandler can
								// get the error info from it so we have to rearrange it a bit
								CoronaLuaErrorHandler cleh = new CoronaLuaErrorHandler();
								luaState.pushString(luaStackTrace);
								luaState.insert(1);
								cleh.invoke(luaState);
							}

							if (willUnregister)
							{
								debug("Unregistering callback after call");
								callback.release( luaState );
							}
						}
						catch (Exception ex)
						{
							// Write the stack trace to the log with Corona's tag
							StringWriter stacktraceWriter = new StringWriter();
							ex.printStackTrace(new PrintWriter(stacktraceWriter));
							android.util.Log.i("Corona", stacktraceWriter.toString());
						}
					}
				};

				// Send the above task to the Corona runtime asynchronously.
				// The send() method will do nothing if the Corona runtime is no longer available, which can
				// happen if the runtime was disposed/destroyed after the user has exited the Corona activity.
				//
				debug("Posting callback CoronaRuntimeTask to Corona thread");
				this.taskDispatcher.send(task);
			} // synchronized

			return true; // We posted the callback
		}

		// This must be called from the Corona thread
		//
		public boolean release( LuaState luaState )
		{
			synchronized( this )
			{
				if ( this.luaFunctionReferenceKey == CoronaLua.REFNIL )
				{
					debug("Attempt to unregister callback after it was already unregistered, ignoring");
					return false;
				}

				try
				{
					debug("Unregistering Lua callback");

					CoronaLua.deleteRef( luaState, this.luaFunctionReferenceKey );
					this.luaFunctionReferenceKey = CoronaLua.REFNIL;
				}
				catch (Exception ex)
				{
					// Write the stack trace to the log with Corona's tag
					StringWriter stacktraceWriter = new StringWriter();
					ex.printStackTrace(new PrintWriter(stacktraceWriter));
					android.util.Log.i("Corona", stacktraceWriter.toString());
				}
			} // synchronized

			return true;
		}
	}

	private class NetworkRequestParameters
	{
		public URL 					requestURL			= null;
		public String 				method				= null;
		public Map<String, String>	requestHeaders		= null;
		public Object				requestBody			= null; // String, byte[], or CoronaFileSpec
		public ProgressDirection 	progressDirection 	= ProgressDirection.NONE;
		public Boolean              bBodyIsText			= true;
		public CoronaFileSpec 		response 			= null;
		public int					timeout				= 30;
		public Boolean 				isDebug 			= false;
		public LuaCallback 			callback			= null;
		public StatusBarNotificationSettings	successNotificationSettings = null;
		public Boolean              bHandleRedirects	= true;
		public CoronaRuntimeTaskDispatcher	dispatcher	= null;

		public boolean extractRequestParameters( LuaState luaState )
		{
			int arg = 1;

			Boolean isInvalid = false;

			// First argument - url (required)
			//
			if ( LuaType.STRING == luaState.type( arg ) )
			{
				String urlString = luaState.toString( arg );

				try
				{
					this.requestURL = new URL(urlString);
				}
				catch (MalformedURLException e)
				{
					paramValidationFailure( luaState, "Malformed URL: %s", urlString );
					isInvalid = true;
				}
			}
			else
			{
				paramValidationFailure( luaState, "First argument to network.request() should be a URL string" );
				isInvalid = true;
			}

			++arg;

			// Second argument - method (required)
			//
			if (!isInvalid)
			{
				if ( LuaType.STRING == luaState.type( arg ) )
				{
					// This is validated in the Lua class
					this.method = luaState.toString( arg );
					++arg;
				}
				else
				{
					this.method = "GET";
				}
			}

			// Third argument - listener (required)
			//
			if (!isInvalid)
			{
				// Fetch the given Lua state's associated Corona runtime dispatcher.
				this.dispatcher = dispatcherFor( luaState );

				if ( CoronaLua.isListener( luaState, arg, EVENT_NAME ) )
				{
					// Create the Lua callback object to be invoked when the network request finishes.
					if (this.dispatcher != null) {
						int luaFunctionReferenceKey = CoronaLua.newRef( luaState, arg );
						this.callback = new LuaCallback( luaFunctionReferenceKey, this.dispatcher );
					}
					++arg;
				}
			}

			// Fourth argument - params table (optional)
			//
			int paramsTableStackIndex = arg;

			if (!isInvalid && !luaState.isNoneOrNil( arg ))
			{
				if ( LuaType.TABLE == luaState.type( arg ) )
				{
					Boolean wasRequestContentTypePresent = false;

					luaState.getField(paramsTableStackIndex, "headers");
					if (!luaState.isNil(-1))
					{
						// If we got something, make sure it's a table
						if ( LuaType.TABLE == luaState.type( -1 ) )
						{
							for (luaState.pushNil(); luaState.next(-2); luaState.pop(1))
							{
								// Fetch the table entry's string key.
								// An index of -2 accesses the key that was pushed into the Lua stack by luaState.next() up above.
								String keyName = luaState.toString(-2);
								if (keyName == null)
								{
									// A valid key was not found. Skip this table entry.
									continue;
								}

								if ( "Content-Length".equalsIgnoreCase( keyName ) )
								{
									// You just don't worry your pretty little head about the Content-Length, we'll handle that...
									continue;
								}

								// Fetch the table entry's value in string form.
								// An index of -1 accesses the entry's value that was pushed into the Lua stack by luaState.next() above.
								String valueString = null;
								switch (luaState.type(-1))
								{
									case STRING:
										valueString = luaState.toString(-1);
										break;
									case NUMBER:
										double numericValue = luaState.toNumber(-1);
										if ( Math.floor( numericValue ) == numericValue )
										{
											valueString = Long.toString(Math.round(numericValue));
										}
										else
										{
											valueString = Double.toString(numericValue);
										}
										break;
									case BOOLEAN:
										valueString = Boolean.toString(luaState.toBoolean(-1));
										break;
								}

								if (valueString != null)
								{
									if (this.requestHeaders == null)
									{
										this.requestHeaders = new HashMap<String, String>();
									}

									if ( "Content-Type".equalsIgnoreCase( keyName ) )
									{
										wasRequestContentTypePresent = true;

										String ctCharset = getContentTypeEncoding( valueString );
										if ( null != ctCharset )
										{
											try
											{
												Charset.forName(ctCharset);
											}
											catch (Exception e)
											{
												paramValidationFailure( luaState, "'header' value for Content-Type header contained an unsupported character encoding: %s", ctCharset );
												isInvalid = true;
											}
										}
									}

									this.requestHeaders.put(keyName, valueString);
									debug("Header - %s: %s", keyName, valueString);
								}
							}
						}
						else
						{
							paramValidationFailure( luaState, "'headers' value of params table, if provided, should be a table (got %s)", luaState.type(-1).toString() );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					//If this is a POST request and the user hasn't filled in the content-type
					//we make an assumption (to preserve existing functionality)
					if (null == this.requestHeaders &&
						this.method.equals("POST") &&
						!wasRequestContentTypePresent)
					{
						this.requestHeaders = new HashMap<String, String>();
						this.requestHeaders.put("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8");
						wasRequestContentTypePresent = true;
					}

					// If this is a HEAD request and we're on an older version of Android,
					// set Accept-Encoding so we don't get compressed responses because
					// that throws exceptions in the GZIP handler
					if (this.method.equals("HEAD") &&
						android.os.Build.VERSION.SDK_INT < 21)
					{
						if (this.requestHeaders == null)
						{
							this.requestHeaders = new HashMap<String, String>();
						}

						this.requestHeaders.put("Accept-Encoding", "identity");
					}

					this.bHandleRedirects = true;
					luaState.getField(paramsTableStackIndex, "handleRedirects");
					if (!luaState.isNil(-1))
					{
						if ( LuaType.BOOLEAN == luaState.type( -1 ) )
						{
							this.bHandleRedirects = luaState.toBoolean(-1);
							debug("Redirect option provided, was: %s", (this.bHandleRedirects?"true":"false"));
						}
						else
						{
							paramValidationFailure( luaState, "'handleRedirects' value of params table, if provided, should be a boolean value (got %s)", luaState.type(-1).toString() );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					this.bBodyIsText = true;
					luaState.getField(paramsTableStackIndex, "bodyType");
					if (!luaState.isNil(-1))
					{
						// If we got something, make sure it's a string
						if ( LuaType.STRING == luaState.type( -1 ) )
						{
							String bodyType = luaState.toString(-1);
							if ( bodyType.matches("\\b(text)|(binary)\\b") )
							{
								this.bBodyIsText = bodyType.matches("\\b(text)\\b");
								debug("Request body is text: %b", this.bBodyIsText);
							}
							else
							{
								paramValidationFailure( luaState, "'bodyType' value of params table was invalid, must be either \"text\" or \"binary\", but was: \"%s\"", bodyType );
								isInvalid = true;
							}
						}
						else
						{
							paramValidationFailure( luaState, "'bodyType' value of params table, if provided, should be a string value (got %s)", luaState.type(-1).toString() );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					luaState.getField(paramsTableStackIndex, "body");
					if (!luaState.isNil(-1))
					{
						// This can be either a Lua string containing the body, or a table with filename/baseDirectory that points to a body file.
						// If it's a string, it can either be "text" (Java String) or "binary" (byte[]), based on bodyType (above).
						//
						switch (luaState.type(-1))
						{
							case STRING:
								if (this.bBodyIsText)
								{
									debug("Request body from String (text)");
									this.requestBody = luaState.toString(-1);

									if (!wasRequestContentTypePresent)
									{
										if (this.requestHeaders == null)
										{
											this.requestHeaders = new HashMap<String, String>();
										}

										String contentKey = "Content-Type";
										String contentType = "text/plain; charset=UTF-8";
										this.requestHeaders.put(contentKey, contentType);
										wasRequestContentTypePresent = true;
									}
								}
								else
								{
									debug("Request body from String (binary)");
									this.requestBody = luaState.toByteArray(-1);

									if (!wasRequestContentTypePresent)
									{
										if (this.requestHeaders == null)
										{
											this.requestHeaders = new HashMap<String, String>();
										}

										String contentKey = "Content-Type";
										String contentType = "application/octet-stream";
										this.requestHeaders.put(contentKey, contentType);
										wasRequestContentTypePresent = true;
									}
								}
								break;

							case TABLE:
								// Body type for body from file is always binary
								//
								this.bBodyIsText = false;

								// Extract filename/baseDirectory
								//
								luaState.getField(-1, "filename"); // required
								if ( LuaType.STRING == luaState.type( -1 ) )
								{
									int 	numParams = 1;
									String 	filename = null;
									Object 	baseDirectory = null;

									filename = luaState.toString(-1);
									luaState.pop(1);

									luaState.getField(-1, "baseDirectory"); // optional
									if (!luaState.isNoneOrNil(-1))
									{
										baseDirectory = luaState.toJavaObject(-1, Object.class);
									}
									luaState.pop(1);

									// Prepare and call Lua function
									luaState.getGlobal("_network_pathForFile"); // Push the function on the stack
									luaState.pushString(filename); // Push argument #1
									if (null != baseDirectory)
									{
										luaState.pushJavaObject(baseDirectory); // Push argument #2
										numParams++;
									}

									luaState.call(numParams, 2); // 1/2 arguments, 2 returns
									Boolean isResourceFile = luaState.toBoolean(-1);
									String path = luaState.toString(-2);
									luaState.pop(2); // Pop results

									debug("body filename: %s, baseDirectory: ", filename, baseDirectory);
									debug("pathForFile from LUA: %s - isResourceFile: %b", path, isResourceFile);
									this.requestBody = new CoronaFileSpec( filename, baseDirectory, path, isResourceFile );
								}
								else
								{
									paramValidationFailure( luaState, "body 'filename' value is required and must be a string value" );
									isInvalid = true;
								}
								break;

							default:
								paramValidationFailure( luaState, "Either body string or table specifying body file is required if 'body' is specified (got %s)", luaState.type(-1).toString() );
								isInvalid = true;
								break;
						}

						if ( ( null != this.requestBody ) && !wasRequestContentTypePresent )
						{
							paramValidationFailure( luaState, "Request Content-Type header is required when request 'body' is specified" );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					luaState.getField(paramsTableStackIndex, "progress");
					if (!luaState.isNil(-1))
					{
						if ( LuaType.STRING == luaState.type( -1 ) )
						{
							String progress = luaState.toString(-1);

							this.progressDirection = ProgressDirection.fromString(progress);
							debug("Progress was: %s", ProgressDirection.toString(this.progressDirection));

							if ( null == this.progressDirection )
							{
								// Error, value provided did not map to valid progress direction
								//
								paramValidationFailure( luaState, "'progress' value of params table was invalid, if provided, must be either \"upload\" or \"download\", but was: \"%s\"", progress );
								isInvalid = true;
							}
						}
						else
						{
							paramValidationFailure( luaState, "'progress' value of params table, if provided, should be a string value (got %s)", luaState.type(-1).toString() );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					luaState.getField(paramsTableStackIndex, "response");
					if (!luaState.isNil(-1))
					{
						// If we got something, make sure it's a table
						if ( LuaType.TABLE == luaState.type( -1 ) )
						{
							// Extract filename/baseDirectory
							//
							luaState.getField(-1, "filename"); // required
							if ( LuaType.STRING == luaState.type( -1 ) )
							{
								int 	numParams = 1;
								String 	filename = null;
								Object 	baseDirectory = null;


								filename = luaState.toString(-1);
								luaState.pop(1);

								luaState.getField(-1, "baseDirectory"); // optional
								if (!luaState.isNoneOrNil(-1))
								{
									baseDirectory = luaState.toJavaObject(-1, Object.class);
								}
								luaState.pop(1);

								// Prepare and call Lua function
								luaState.getGlobal("_network_pathForFile"); // Push the function on the stack
								luaState.pushString(filename); // Push argument #1
								if (null != baseDirectory)
								{
									luaState.pushJavaObject(baseDirectory); // Push argument #2
									numParams++;
								}

								luaState.call(numParams, 2); // 1/2 arguments, 2 returns
								Boolean isResourceFile = luaState.toBoolean(-1);
								String path = luaState.toString(-2);
								luaState.pop(2); // Pop results
								debug("response filename: %s, baseDirectory: %s", filename, baseDirectory);
								debug("pathForFile from LUA: %s - isResourceFile: %b", path, isResourceFile);

								// Check if we are downloading a file to external storage.
								boolean isDownloadingToExternalStorage = false;
								try {
									java.io.File externalStorageDirectory =
													android.os.Environment.getExternalStorageDirectory();
									if ((externalStorageDirectory != null) && (path != null)) {
										isDownloadingToExternalStorage =
												path.startsWith(externalStorageDirectory.getAbsolutePath());
									}
								}
								catch (Exception ex) { }
								if (isDownloadingToExternalStorage) {
									// Throw an exception if this application does not have permission.
									android.content.Context context;
									context = com.ansca.corona.CoronaEnvironment.getApplicationContext();
									if (context != null) {
										String permissionName = android.Manifest.permission.WRITE_EXTERNAL_STORAGE;
										context.enforceCallingOrSelfPermission(permissionName, null);
									}
								}

								this.response = new CoronaFileSpec( filename, baseDirectory, path, isResourceFile );
							}
							else
							{
								paramValidationFailure( luaState, "response 'filename' value is required and must be a string value (got %s)", luaState.type(-1).toString() );
								isInvalid = true;
							}
						}
						else
						{
							paramValidationFailure( luaState, "'response' value of params table, if provided, should be a table specifying response location values (got %s)", luaState.type(-1).toString() );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					luaState.getField(paramsTableStackIndex, "timeout");
					if (!luaState.isNil(-1))
					{
						if ( LuaType.NUMBER == luaState.type( -1 ) )
						{
							this.timeout = luaState.toInteger(-1);
							debug("Request timeout provided, was: %d", this.timeout);
						}
						else
						{
							paramValidationFailure( luaState, "'timeout' value of params table, if provided, should be a numeric value (got %s)", luaState.type(-1).toString() );
							isInvalid = true;
						}
					}
					luaState.pop(1);

					luaState.getField(paramsTableStackIndex, "debug");
					if (!luaState.isNil(-1))
					{
						if ( LuaType.BOOLEAN == luaState.type( -1 ) )
						{
							this.isDebug = luaState.toBoolean(-1);
							debug("debug setting provided, was: %b", this.isDebug);
						}
					}
					luaState.pop(1);

					luaState.getField(paramsTableStackIndex, "successNotification");
					if (luaState.isTable(-1))
					{
						this.successNotificationSettings = StatusBarNotificationSettings.from(
								CoronaEnvironment.getApplicationContext(), luaState, -1);
					}
					luaState.pop(1);
				}
				else
				{
					paramValidationFailure( luaState, "Fourth argument to network.request(), if provided, should be a params table (got %s)", luaState.type(-1).toString() );
					isInvalid = true;
				}
			}

			return !isInvalid;
		}

	}

	static String originOf( URL url )
	{
		int port = url.getPort() != -1 ? url.getPort() : url.getDefaultPort();
		return url.getProtocol().toLowerCase(Locale.US) + "://" + url.getHost().toLowerCase(Locale.US) + ":" + port;
	}

	private static boolean isBodyMethod( String method )
	{
		return method.equals("POST") || method.equals("PUT") || method.equals("PATCH");
	}

	private static List<String> headerValues( Map<String, List<String>> headers, String name )
	{
		for ( Map.Entry<String, List<String>> entry : headers.entrySet() )
		{
			if ( name.equalsIgnoreCase( entry.getKey() ) )
			{
				return entry.getValue();
			}
		}
		return null;
	}

	static String lastHeaderValue( Map<String, List<String>> headers, String name )
	{
		List<String> values = headerValues( headers, name );
		return ( null == values || values.isEmpty() ) ? null : values.get( values.size() - 1 );
	}

	static long contentLength( Map<String, List<String>> headers )
	{
		try
		{
			return Integer.parseInt( lastHeaderValue( headers, "Content-Length" ) );
		}
		catch (NumberFormatException e)
		{
			return -1;
		}
	}

	// Whether the redirect loop follows a response with this status; a 308 only to the same origin.
	private static boolean isFollowed( int status, URL from, Map<String, List<String>> headers )
	{
		if ( status == 301 || status == 302 || status == 303 || status == 307 )
		{
			return true;
		}
		if ( status != 308 )
		{
			return false;
		}
		String location = lastHeaderValue( headers, "Location" );
		if ( null == location || location.equals("") )
		{
			return false;
		}
		try
		{
			return originOf( from ).equals( originOf( new URL( from, location ) ) );
		}
		catch (MalformedURLException e)
		{
			return false;
		}
	}

	// Reflect all cookies
	// Must be done as a single header or sadness ensues
	private static String reflectedCookies( List<String> cookies )
	{
		if ( null == cookies )
		{
			return null;
		}
		String cookieHeader = "";
		for (String cookie : cookies)
		{
			debug("=== set cookie: %s ('%s')", cookie, cookie.split(";")[0]);
			// the split is there to get rid of cookie attributes which
			// are not needed by the server side like expires, path, etc.
			if (cookieHeader.length() > 0)
			{
				cookieHeader += "; ";
			}
			cookieHeader += cookie.split(";")[0];
		}
		debug("=== set Cookie: %s", cookieHeader);
		return cookieHeader;
	}

	// Lower-case names (HTTP/2) are written in Title-Case; a name that arrives twice gets one value, joined.
	private static Map<String, String> luaHeaders( Map<String, List<String>> responseHeaders )
	{
		Map<String, String> headers = new LinkedHashMap<String, String>();
		for ( Map.Entry<String, List<String>> entry : responseHeaders.entrySet() )
		{
			// A null key is the status line
			String name = ( null == entry.getKey() ) ? "HTTP-STATUS-LINE" : titleCase( entry.getKey() );
			String value = concatHeaderValues( entry.getValue() );
			String earlier = headers.get( name );
			headers.put( name, ( null == earlier ) ? value : earlier + "," + value );
		}
		return headers;
	}

	private static String titleCase( String name )
	{
		if ( !name.equals( name.toLowerCase(Locale.US) ) )
		{
			return name;
		}
		if ( name.equals("etag") )
		{
			return "ETag";
		}
		if ( name.equals("www-authenticate") )
		{
			return "WWW-Authenticate";
		}
		StringBuilder sb = new StringBuilder( name.length() );
		boolean isWordStart = true;
		for ( char c : name.toCharArray() )
		{
			sb.append( isWordStart ? Character.toUpperCase( c ) : c );
			isWordStart = ( c == '-' );
		}
		return sb.toString();
	}

	// One hop of a request, as the redirect loop hands it to an HttpExchange.
	private static final class Hop
	{
		final URL url;
		final String method;
		final Map<String, List<String>> headers; // the app's
		final String cookie;
		final HttpExchange.Body body;

		Hop( URL url, String method, Map<String, List<String>> headers, String cookie, HttpExchange.Body body )
		{
			this.url = url;
			this.method = method;
			this.headers = headers;
			this.cookie = cookie;
			this.body = body;
		}

		// 307 and 308 to the same origin keep method, headers and body; otherwise the next hop is a GET, or a HEAD after a HEAD.
		Hop next( int status, URL to, String cookie )
		{
			boolean keepsRequest = ( status == 307 || status == 308 ) && originOf( this.url ).equals( originOf( to ) );
			if ( keepsRequest )
			{
				return new Hop( to, this.method, this.headers, cookie, this.body );
			}
			String nextMethod = this.method.equals("HEAD") ? "HEAD" : "GET";
			return new Hop( to, nextMethod, new LinkedHashMap<String, List<String>>(), cookie, null );
		}

		Map<String, List<String>> headersToSend()
		{
			if ( null == this.cookie )
			{
				return this.headers;
			}
			Map<String, List<String>> headers = new LinkedHashMap<String, List<String>>( this.headers );
			String cookieName = "Cookie";
			StringBuilder cookies = new StringBuilder();
			for ( String name : this.headers.keySet() )
			{
				if ( cookieName.equalsIgnoreCase( name ) )
				{
					headers.remove( name );
					cookieName = name;
					for ( String value : this.headers.get( name ) )
					{
						cookies.append( value ).append( "; " );
					}
				}
			}
			cookies.append( this.cookie );
			headers.put( cookieName, Collections.singletonList( cookies.toString() ) );
			return headers;
		}
	}

	// At most 64 requests run at once and 32 per first origin, kept across redirects; the others wait in order.
	private static final class RequestPool
	{
		static final RequestPool INSTANCE = new RequestPool();

		private static final int MAX_RUNNING = 64;
		private static final int MAX_RUNNING_PER_ORIGIN = 32;

		private final ThreadPoolExecutor fExecutor;
		private final Map<String, LinkedHashSet<Task>> fWaiting = new HashMap<String, LinkedHashSet<Task>>();
		private final Map<String, Integer> fRunning = new HashMap<String, Integer>();
		private int fRunningCount = 0;
		private long fNextOrder = 0;

		final class Task implements Runnable
		{
			final String origin;
			final long order;
			final Runnable work;

			Task( String origin, long order, Runnable work )
			{
				this.origin = origin;
				this.order = order;
				this.work = work;
			}

			@Override
			public void run()
			{
				try
				{
					this.work.run();
				}
				finally
				{
					finished( this );
				}
			}
		}

		private RequestPool()
		{
			final AtomicInteger threadCount = new AtomicInteger();
			fExecutor = new ThreadPoolExecutor( MAX_RUNNING, MAX_RUNNING, 30, TimeUnit.SECONDS, new LinkedBlockingQueue<Runnable>(), new ThreadFactory()
			{
				@Override
				public Thread newThread( Runnable runnable )
				{
					return new Thread( runnable, "network-request-" + threadCount.incrementAndGet() );
				}
			});
			fExecutor.allowCoreThreadTimeOut( true );
		}

		synchronized Task submit( String origin, Runnable work )
		{
			Task task = new Task( origin, fNextOrder++, work );
			LinkedHashSet<Task> queue = fWaiting.get( origin );
			if ( null == queue )
			{
				queue = new LinkedHashSet<Task>();
				fWaiting.put( origin, queue );
			}
			queue.add( task );
			startWaiting();
			return task;
		}

		// Removes a task that has not started yet.
		synchronized void remove( Task task )
		{
			LinkedHashSet<Task> queue = ( null == task ) ? null : fWaiting.get( task.origin );
			if ( null != queue && queue.remove( task ) && queue.isEmpty() )
			{
				fWaiting.remove( task.origin );
			}
		}

		private synchronized void finished( Task task )
		{
			fRunningCount--;
			int running = fRunning.get( task.origin ) - 1;
			if ( running == 0 )
			{
				fRunning.remove( task.origin );
			}
			else
			{
				fRunning.put( task.origin, running );
			}
			startWaiting();
		}

		private void startWaiting()
		{
			Task next;
			while ( fRunningCount < MAX_RUNNING && null != ( next = firstStartable() ) )
			{
				remove( next );
				fRunningCount++;
				fRunning.put( next.origin, runningTo( next.origin ) + 1 );
				fExecutor.execute( next );
			}
		}

		// The oldest waiting task whose origin is below its limit.
		private Task firstStartable()
		{
			Task first = null;
			for ( Map.Entry<String, LinkedHashSet<Task>> entry : fWaiting.entrySet() )
			{
				if ( runningTo( entry.getKey() ) >= MAX_RUNNING_PER_ORIGIN )
				{
					continue;
				}
				Task head = entry.getValue().iterator().next();
				if ( null == first || head.order < first.order )
				{
					first = head;
				}
			}
			return first;
		}

		private int runningTo( String origin )
		{
			Integer running = fRunning.get( origin );
			return ( null == running ) ? 0 : running;
		}
	}

	private class AsyncNetworkRequestRunnable implements Runnable
	{
		private 	NetworkRequestParameters			requestParameters;
		private		final int							serial;
		public 		NetworkRequestState					requestState;
		private		RequestPool.Task					poolTask			= null;
		private		volatile HttpExchange				currentExchange		= null;
		private		boolean								isReleased			= false; // read and written on the Corona thread only

		public AsyncNetworkRequestRunnable( NetworkRequestParameters requestParameters, int serial )
		{
			this.requestParameters = requestParameters;
			this.serial = serial;
			// Check for null here instead of in extractRequestParameters is so that we can return an isError to the callback function.
			String url = "";
			if(this.requestParameters.requestURL != null) {
				url = this.requestParameters.requestURL.toString();
			}
			this.requestState = new NetworkRequestState(url, this.requestParameters.isDebug );
		}

		public void submit()
		{
			this.poolTask = RequestPool.INSTANCE.submit( originOf( this.requestParameters.requestURL ), this );
		}

		// Must be called on the Corona thread. A waiting request is never sent; a running one stops at once.
		public void cancel( LuaState luaState )
		{
			this.requestState.isRequestCancelled.set( true );
			RequestPool.INSTANCE.remove( this.poolTask );
			HttpExchange exchange = this.currentExchange;
			if ( null != exchange )
			{
				exchange.cancel();
			}
			release( luaState );
		}

		// Must be called on the Corona thread. Releases the listener and the id; the id keeps the last cancel flag.
		private void release( LuaState luaState )
		{
			if ( this.isReleased )
			{
				return;
			}
			this.isReleased = true;

			if (this.requestParameters.callback != null)
			{
				this.requestParameters.callback.release( luaState );
			}

			int idRef = this.requestState.requestIdRef;
			if ( idRef != CoronaLua.REFNIL )
			{
				luaState.rawGet(LuaState.REGISTRYINDEX, idRef);
				setIdEntry( luaState, -1, this.requestState.isRequestCancelled.get() );
				luaState.pop( 1 );
				CoronaLua.deleteRef( luaState, idRef );
			}
			fOpenRequests.remove( this.serial );
		}

		private void postRelease()
		{
			if ( null == this.requestParameters.dispatcher )
			{
				return;
			}
			this.requestParameters.dispatcher.send( new CoronaRuntimeTask()
			{
				@Override
				public void executeUsing( CoronaRuntime runtime )
				{
					release( runtime.getLuaState() );
				}
			});
		}

		// The first hop: the app's headers, with the charset added to a text body's Content-Type.
		private Hop firstHop() throws Exception
		{
			URL url = this.requestParameters.requestURL;
			Map<String, List<String>> headers = new LinkedHashMap<String, List<String>>();

			if (url.getUserInfo() != null)
			{
				debug("Adding basic auth header");
				String basicAuth = "Basic " + new String(Base64.encodeToString(url.getUserInfo().getBytes(), Base64.DEFAULT));
				headers.put("Authorization", Collections.singletonList(basicAuth));
			}

			debug("Opening connection to: %s", url);

			String requestBodyCharset = "UTF-8";

			if (this.requestParameters.requestHeaders != null)
			{
				for (Map.Entry<String, String> entry : this.requestParameters.requestHeaders.entrySet())
				{
					String key = entry.getKey();
					String value = entry.getValue();

					if ( "Content-Type".equalsIgnoreCase( key ) )
					{
						debug("Content-Type header value for POST/PUT is: %s", value);

						if ( this.requestParameters.bBodyIsText )
						{
							// If the request body is text, we need to record the specified character encoding (if any) from
							// the supplied Content-Type header so we can apply it to the request body later.  If there is no
							// character encoding specified on the Content-Type header, then we need to set it's charset attribute
							// explicitly here (to the default).
							//
							String ctCharset = getContentTypeEncoding( value );
							if ( null != ctCharset )
							{
								try
								{
									Charset.forName(ctCharset);
									requestBodyCharset = ctCharset;
								}
								catch (Exception e)
								{
									// This is bad, caller supplied a charset in the Content-Type header that we don't support - error out.
									//
									throw new Exception("Caller specified an unsupported character encoding in Content-Type charset, was: " + ctCharset);
								}
							}
							else
							{
								value += "; charset=" + requestBodyCharset;
								debug("Adding default charset to Content-Type header: %s", value);
							}
						}
					}

					headers.put(key, Collections.singletonList(value));
				}
			}

			String method = this.requestParameters.method;
			RequestBody body = null;
			if ( isBodyMethod( method ) && ( null != this.requestParameters.requestBody ) )
			{
				body = new RequestBody( this.requestParameters.requestBody, requestBodyCharset );
			}
			return new Hop( url, method, headers, null, body );
		}

		// Sets up the exchange of a hop through the client the gate picks; it is sent later.
		private HttpExchange exchangeFor( Hop hop ) throws IOException
		{
			Map<String, List<String>> headers = hop.headersToSend();
			int timeoutMs = this.requestParameters.timeout * 1000;
			HttpExchange exchange = new HttpExchange.UrlConnectionExchange( hop.url, hop.method, headers, hop.body, timeoutMs );
			String closedBy = fGate.closedBy( hop.url, headers, this.requestParameters.bHandleRedirects );
			if ( null == closedBy )
			{
				exchange = new HttpEngineTransport( hop.url, hop.method, headers, hop.body, timeoutMs, exchange );
			}
			this.requestState.setDebugValue( "gate", ( null == closedBy ) ? "open" : closedBy );
			this.currentExchange = exchange;
			if ( this.requestState.isRequestCancelled.get() )
			{
				exchange.cancel();
			}
			return exchange;
		}

		// The request body of POST, PUT and PATCH, opened again for each hop that sends it.
		private class RequestBody implements HttpExchange.Body
		{
			private final Object source; // byte[] or CoronaFileSpec
			private final long length;
			private long bytesReported = 0;

			public RequestBody( Object requestBody, String charset ) throws IOException
			{
				if ( requestBody instanceof String )
				{
					debug("Request body is text from Lua string (requestBodyCharset: %s)", charset);
					this.source = ((String)requestBody).getBytes(charset);
				}
				else
				{
					this.source = requestBody;
				}

				// A body file that cannot be read fails the request before any event.
				open().close();
				if ( this.source instanceof byte[] )
				{
					this.length = ((byte[])this.source).length;
				}
				else
				{
					this.length = ((CoronaFileSpec)this.source).getFileSize();
				}
				debug("Request body size: %d", this.length);
			}

			@Override
			public InputStream open() throws IOException
			{
				if ( this.source instanceof byte[] )
				{
					return new ByteArrayInputStream( (byte[])this.source );
				}
				return ((CoronaFileSpec)this.source).getInputStream();
			}

			@Override
			public long length()
			{
				return this.length;
			}

			@Override
			public void sent( long bytesSent )
			{
				// A later hop sends the body again from its start, and the progress must not go back.
				if ( bytesSent <= this.bytesReported )
				{
					return;
				}
				this.bytesReported = bytesSent;
				if ( requestParameters.progressDirection == ProgressDirection.UPLOAD )
				{
					requestState.bytesTransferred = bytesSent;
					if (requestParameters.callback != null)
					{
						requestParameters.callback.call( requestState );
					}
				}
			}
		}

		public void run()
		{
			if ( this.requestState.isRequestCancelled.get() )
			{
				return;
			}

			long bytesToDownload = 0; // 0 == Definitively no download body
			long bytesDownloaded = 0;

			try
			{
				try
				{
					Hop hop = firstHop();
					HttpExchange exchange = exchangeFor( hop );

					if ( this.requestParameters.progressDirection == ProgressDirection.UPLOAD )
					{
						// Sent also without a body, so that bytesEstimated shows that no upload progress is coming.
						this.requestState.phase = "began";
						this.requestState.bytesEstimated = ( null != hop.body ) ? hop.body.length() : 0;
						if (this.requestParameters.callback != null)
						{
							this.requestParameters.callback.call( this.requestState );
						}
					}
					this.requestState.phase = "progress";

					debug("Waiting for response code (%s)", hop.url.toString());
					int responseCode = exchange.send();
					debug("Got response code %d (%s)", responseCode, hop.url.toString());

					// Handle redirects ourselves (unless the caller opts to handle them theirselves)
					// since the HttpURLConnection class doesn't do so properly on some
					// Android forks (e.g. Galaxy S3, HTC One)
					// (it messes up content-lengths, cookies and probably other things)
					// It also gives us the opportunity to go ahead and redirect to URLs with a
					// different method (e.g. POST -> GET) which is against the RFC rules but
					// is the behavior the ordinary programmer is going to expect
					// See: https://tools.ietf.org/html/rfc2616#section-10.3.3
					int numRedirects = 0;
					final int maxRedirects = 10;

					while (this.requestParameters.bHandleRedirects && isFollowed(responseCode, hop.url, exchange.headers()))
					{
						String locHeader = lastHeaderValue(exchange.headers(), "Location"); // get the location
						String origURL = hop.url.toString();
						List<String> cookies = headerValues(exchange.headers(), "Set-Cookie");

						if (locHeader == null || locHeader.equals(""))
						{
							throw new RuntimeException( String.format( "no Location: header in %d redirect response from %s", responseCode, origURL ) );
						}

						++numRedirects;

						if (numRedirects == maxRedirects)
						{
							throw new RuntimeException( String.format( "more than maximum number of redirects attempted (%d) (%s -> %s)", maxRedirects, origURL, locHeader ) );
						}

						if (origURL.substring(5).equalsIgnoreCase("https") && locHeader.substring(5).equalsIgnoreCase("http:"))
						{
							System.out.println("WARNING: " + String.format("redirecting from HTTPS to HTTP (%s -> %s)", origURL, locHeader));
						}

						URL url = new URL(hop.url, locHeader);

						debug("Handling %d redirect to: %s", responseCode, locHeader);

						hop = hop.next( responseCode, url, reflectedCookies( cookies ) );
						exchange.cancel();
						exchange = exchangeFor( hop );

						// TODO: we need to change all 4 platforms at the same time do this
						// Put the new location in the networkRequest event
						// this.requestState.url = hop.url.toString();

						debug("Waiting for response code (%s)", hop.url.toString());
						responseCode = exchange.send();
						debug("Got response code %d (%s)", responseCode, hop.url.toString());
					}

					Boolean isErrorStream = false;
					InputStream is = exchange.body();

					if ( responseCode >= 200 && responseCode < 300 )
					{
						if ( null != is )
						{
							// If we have an input stream, lets make sure that there's some data on it (some "success" responses do not
							// actually have any response body, and so they provide an "empty" input stream).
							//
							is = new PushbackInputStream(is);
							int b = is.read();

							if ( -1 != b )
							{
								((PushbackInputStream)is).unread( b );
							}
							else
							{
								is.close();
								is = null;
							}
						}
					}
					else if ( null != is )
					{
						isErrorStream = true;
					}

					Map<String, List<String>> responseHeaders = exchange.headers();
					requestState.status = responseCode;
					requestState.responseHeaders = responseHeaders;

					if ( null != is )
					{
						bytesToDownload = contentLength( responseHeaders ); // Fairly unreliable, will often be -1 (length unknown, usually chunked transfer)
					}

					if ( this.requestParameters.progressDirection == ProgressDirection.DOWNLOAD )
					{
						// We're going to send this whether or not there is a download, since you will at least see that the bytesToDownload
						// is zero, and know that no more progress is coming...
						//
						this.requestState.phase = "began";
						this.requestState.bytesEstimated = bytesToDownload;
						if (this.requestParameters.callback != null)
						{
							this.requestParameters.callback.call( this.requestState );
						}
					}

					// If we have a valid response body (even if it's an error response), then we process the "download"...
					//
					if ( null != is )
					{
						this.requestState.phase = "progress";

						// If we get an encoding from the Content-Type header, then we will treat the content as text and
						// decode it using that encoding.  If not, then we need to determine whether the Content-Type itself
						// implies text, and if so, assign a default encoding.  In that case, we will also attempt to
						// determine whether the encoding is contained in the content (as an xml or html meta tag).
						//
						String contentType = lastHeaderValue(responseHeaders, "Content-Type");
						if (contentType == null) {
							contentType = "";
						}

						String charset = NetworkRequest.getContentTypeEncoding(contentType);
						if ( null != charset )
						{
							debug("Writing protocol charset debug");
							this.requestState.setDebugValue("charset", charset);
							this.requestState.setDebugValue("charsetSource", "protocol");

							// Validate the character encoding we got from the Content-Type header...
							//
							try
							{
								Charset.forName(charset);
							}
							catch (Exception e)
							{
								debug("The character encoding found in the Content-Type header was not supported, was: " + charset);
								charset = null;
							}
						}

						if ( null == charset )
						{
							if (NetworkRequest.isContentTypeText(contentType))
							{
								// We need to get a "preview" of the content (enough to get the headers) in order to scan it for
								// indicators of encoding.  We need to then push this back so the readers below will get the full
								// stream to decode.
								//
								final byte[] previewBuffer = new byte[1024];

								is = new PushbackInputStream(is, previewBuffer.length);

								int previewLength = is.read(previewBuffer);
								if (previewLength > 0)
								{
									String preview = new String(previewBuffer, 0, previewLength, "usascii");

									String contentCharset = NetworkRequest.getEncodingFromContent(contentType, preview);
									if (contentCharset != null)
									{
										// A content encoding was found in the content itself!
										//
										debug("Writing content charset debug");
										this.requestState.setDebugValue("charset", contentCharset);
										this.requestState.setDebugValue("charsetSource", "content");

										// Validate the character encoding we got from the content...
										//
										try
										{
											Charset.forName(contentCharset);
											charset = contentCharset;
										}
										catch (Exception e)
										{
											charset = "UTF-8";
											debug("The character encoding found in the content itself was not supported, was: " + contentCharset + ", content will be decoded using UTF-8");
										}
									}
									((PushbackInputStream)is).unread(previewBuffer, 0, previewLength);
								}

								if (charset == null)
								{
									// If it is a "text" Content-Type and no implicit charset was found, then we're going to
									// assume a default encoding of UTF-8.  Most text types have an implied default encoding
									// of UTF-8, and the others tend to default to USASCII (which will decode properly with
									// UTF-8), so we just default to UTF-8.
									//
									charset = "UTF-8";

									debug("Writing implicit charset debug");
									this.requestState.setDebugValue("charset", charset);
									this.requestState.setDebugValue("charsetSource", "implicit");
								}
							}

							if ( isErrorStream && ( null == charset ))
							{
								// Error stream should always be text of some kind, and should never overwrite a file, so we'll
								// force an encoding here if one wasn't already found...
								//
								charset = "UTF-8";
							}
						}

						final int bufferSize = 1024;

						// If requestParameters.response then response should go to indicated file, otherwise to string/byte[].
						//
						// However, if requestParameters.response was indicated and isErrorStream, then go ahead and just write the response
						// to response, as opposed to the file indicated (to avoid writing/overwriting file with error response).
						//

						if (( null != charset ) && (( null == this.requestParameters.response )  || isErrorStream))
						{
							// If the content is text and we're NOT writing it to a file...
							//
							debug("Response content was text, to be decoded with: %s", charset);
							requestState.responseType = "text";

							Reader in = null;
							Writer out = null;

							try
							{
								in = new BufferedReader(new InputStreamReader(is, charset));
								out = new StringWriter();

								// Create a buffer...
								final char[] buffer = new char[bufferSize];
								int bufferLength = 0;

								// Now, read through the input buffer and write the contents to the output
								while (!this.requestState.isRequestCancelled.get() && ((bufferLength = in.read(buffer)) > 0))
								{
									out.write(buffer, 0, bufferLength);
									bytesDownloaded += bufferLength;

									if ( this.requestParameters.progressDirection == ProgressDirection.DOWNLOAD )
									{
										this.requestState.bytesTransferred = bytesDownloaded;
										if (this.requestParameters.callback != null)
										{
											this.requestParameters.callback.call( this.requestState );
										}
									}
								}

								if ( out instanceof StringWriter )
								{
									this.requestState.response = ((StringWriter)out).toString();
								}
							}
							finally
							{
								if (in != null)
								{
									in.close();
								}
								if (out != null)
								{
									out.close();
								}
							}
						}
						else
						{
							debug("Response content was binary");
							requestState.responseType = "binary";

							InputStream in = null;
							OutputStream out = null;

							File tempFile = null;

							if ( ( this.requestParameters.response == null) || isErrorStream )
							{
								out = new ByteArrayOutputStream();
							}
							else
							{
								CoronaFileSpec fileSpec = (CoronaFileSpec)this.requestParameters.response;


								// We will stream to a temp file, and upon successfull completion, rename (with overwrite)
								// the temp file to the specified file, and only then set response to the provided fileSpec.
								//

								//Let's feed the same volume/folder in for the temp path to be sure it's in the final
								//destination folder


								File dstFolder = null;
								if (null != fileSpec.fullPath)
								{

									int lastIndex = fileSpec.fullPath.lastIndexOf(File.separator);
									if (lastIndex > 0)
									{
										String destPath = fileSpec.fullPath.substring(0,lastIndex);
										if (null != destPath)
										{
											dstFolder = new File(destPath);
											dstFolder.mkdirs();
										}
									}
								}

								tempFile = File.createTempFile("download", ".tmp", dstFolder); // Create uniquely named temp file (in cache directory on Android)
								debug("Temp file path: %s", tempFile.getPath());
								out = new FileOutputStream( tempFile );

							}

							try
							{
								in = new BufferedInputStream(is);

								// Create a buffer...
								//
								byte[] buffer = new byte[bufferSize];
								int bufferLength = 0; //used to store a temporary size of the buffer

								// This is our poor-mans request cancelling - just continue to wait on the read and bail
								// when it returns.

								// Now, read through the input buffer and write the contents to the output
								//
								while (!this.requestState.isRequestCancelled.get() && ((bufferLength = in.read(buffer)) > 0))
								{
									out.write(buffer, 0, bufferLength);
									bytesDownloaded += bufferLength;

									if ( this.requestParameters.progressDirection == ProgressDirection.DOWNLOAD )
									{
										this.requestState.bytesTransferred = bytesDownloaded;
										if (this.requestParameters.callback != null)
										{
											this.requestParameters.callback.call( this.requestState );
										}
									}
								}

								if ( out instanceof ByteArrayOutputStream )
								{
									out.close();
									this.requestState.response = ((ByteArrayOutputStream)out).toByteArray();
									out = null;
								}
								else if ( out instanceof FileOutputStream )
								{
									out.close();
									out = null;

									if (!this.requestState.isRequestCancelled.get())
									{
										// Successfull completion.  Now rename (with overwrite) the temp file to the specified file, and
										// only then set response to the provided fileSpec.
										//
										CoronaFileSpec fileSpec = (CoronaFileSpec)this.requestParameters.response;

										if ( null != tempFile )
										{
											File destFile = new File( fileSpec.fullPath );
											if ( destFile.exists() )
											{
												destFile.delete();
											}
											boolean bRenamed = tempFile.renameTo( destFile );
											if (bRenamed)
											{
												debug("Temp file successfully renamed");
											}
											else
											{
												// Failure to rename temp file to desired output file.  Error out...
												//
												throw new Exception("Failed to renamed temporary download file at path " + tempFile.getPath() + " to final file at path " + destFile.getPath());
											}

											this.requestState.response = fileSpec;
										}
									}
									else
									{
										// Cancelled, let's just delete the temp file...
										//
										if ( null != tempFile )
										{
											tempFile.delete();
										}
									}

									tempFile = null;
								}
							}
							finally
							{
								if ( null != in )
								{
									in.close();
								}
								if ( null != out )
								{
									out.close();
								}
								if ( null != tempFile )
								{
									tempFile.delete();
								}
							}
						}
					}
				}
				finally
				{
					HttpExchange exchange = this.currentExchange;
					if ( null != exchange )
					{
						exchange.cancel();
					}
				}
			}
			catch (Exception e)
			{
				String message = e.getMessage();
				if ( null == message )
				{
					if (e instanceof java.net.SocketTimeoutException)
					{
						message = "Request timed out";
					}
					else if (e.getCause() != null)
					{
						message = e.getCause().toString();
					}
					else
					{
						message = "";
					}
				}
				boolean bReportError = true;
				if (this.requestParameters != null)
				{
					if (this.requestParameters.requestURL != null)
					{
						String urlRequest = this.requestParameters.requestURL.toString();
						if (urlRequest.startsWith("https://stats.coronalabs.com") ||
							urlRequest.startsWith("https://monetize-api.coronalabs.com") ||
							urlRequest.startsWith("https://api.intercom.io"))
						{
							// Don't report errors for our own analytics
							bReportError = false;
						}
						else if (message.startsWith(urlRequest))
						{
							// If we get an error message that just consists of the URL, elaborate
							message = "Invalid URL: " + message;
						}
						else
						{
							message += ": " + urlRequest;
						}
					}
				}
				if (bReportError)
				{
					error(message + " (" + e.getClass().getCanonicalName() + ")");
				}

				debug("Exception during request: %s", message);
				this.requestState.isError = true;
				this.requestState.response = message;
				this.requestState.setDebugValue("errorMessage", message);
			}

			// On an empty response body, we set it to a text response with an empty string to be consistent
			// with what is done on the other platforms.
			//
			if ( ( !this.requestState.isError ) && ( null == this.requestState.response ) )
			{
				this.requestState.response = "";
				this.requestState.responseType = "text";
			}

			// Post a success notification to the status bar, if configured.
			if ((this.requestState.isError == false) &&
			    ((this.requestState.status >= 200) && (this.requestState.status < 300)) &&
			    !this.requestState.isRequestCancelled.get()
			   )
			{
				if (this.requestParameters.successNotificationSettings != null)
				{
					NotificationServices notificationServices;
					notificationServices = new NotificationServices(CoronaEnvironment.getApplicationContext());
					StatusBarNotificationSettings statusBarSettings = this.requestParameters.successNotificationSettings;
					statusBarSettings.setId(notificationServices.reserveId());
					statusBarSettings.setTimestamp(new java.util.Date());
					notificationServices.post(statusBarSettings);
				}
			}

			this.requestState.phase = "ended";
			if ( this.requestParameters.progressDirection == ProgressDirection.NONE )
			{
				// If no progress was specified, set the bytesEstimated/bytesTransfered to values for the
				// downloaded content (if any).
				//
				this.requestState.bytesTransferred = bytesDownloaded;
				this.requestState.bytesEstimated = bytesToDownload;
			}
			if (this.requestParameters.callback != null)
			{
				this.requestParameters.callback.call( this.requestState, true );
			}

			postRelease();
		}
	}

	/**
	 * Gets the name of the Lua function as it would appear in the Lua script.
	 * @return Returns the name of the custom Lua function.
	 */
	@Override
	public String getName()
	{
		return "request_native";
	}

	/**
	 * This method is called when the Lua function is called.
	 * <p>
	 * Warning! This method is not called on the main UI thread.
	 * @param luaState Reference to the Lua state.
	 *                 Needed to retrieve the Lua function's parameters and to return values back to Lua.
	 * @return Returns the number of values to be returned by the Lua function.
	 */
	@Override
	public int invoke ( LuaState luaState )
	{
		// Throw an exception if this application does not have the following permission.
		android.content.Context context = com.ansca.corona.CoronaEnvironment.getApplicationContext();
		if (context != null) {
			context.enforceCallingOrSelfPermission(android.Manifest.permission.INTERNET, null);
		}

		debug("network.request() - thread: %d", Thread.currentThread().getId());
		debug("network.request() - luaState %s", Integer.toHexString(System.identityHashCode(luaState)));
		//
		// network.request( url, method, listener [, params] )
		//
		//     params.headers
		//     params.body
		//     params.bodyType
		//     params.successNotification
		//     params.progress
		//     params.response
		//     params.timeout
		//
		//     listener( event )
		//
		//    	   event.name = "networkRequest"
		//         event.phase
		//    	   event.url
		//         event.requestId
		//    	   event.isError
		//    	   event.status
		//    	   event.responseHeaders
		//         event.responseType
		//         event.response
		//         event.bytesTransferred
		//         event.bytesEstimated
		//
		final NetworkRequestParameters requestParameters = new NetworkRequestParameters();
		if (requestParameters.extractRequestParameters(luaState))
		{
			int serial = ++this.fLastSerial;
			AsyncNetworkRequestRunnable request = new AsyncNetworkRequestRunnable( requestParameters, serial );

			// Return the "requestId" object: a Lua value, or else the AtomicBoolean to cancel the request
			//
			if ( this.fIdTableRef != CoronaLua.REFNIL )
			{
				request.requestState.requestIdRef = pushNewId( luaState, serial );
			}
			else
			{
				luaState.pushJavaObjectRaw( request.requestState.isRequestCancelled );
			}

			this.fOpenRequests.put( serial, request );
			request.submit();

			return 1;
		}
		else
		{
			// Parameter validation failure, return nothing to indicate failure....
			//
			return 0;
		}

	}
}
