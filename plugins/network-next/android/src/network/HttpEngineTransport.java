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
import java.nio.ByteBuffer;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;

import android.content.Context;
import android.net.http.CallbackException;
import android.net.http.HttpEngine;
import android.net.http.HttpException;
import android.net.http.NetworkException;
import android.net.http.UploadDataProvider;
import android.net.http.UploadDataSink;
import android.net.http.UrlRequest;
import android.net.http.UrlResponseInfo;
import android.os.SystemClock;

/** An exchange over the system's HttpEngine (API 34 and up) whose callbacks feed a blocking stream read on the request's own thread. */
final class HttpEngineTransport implements HttpExchange
{
	private static final int BUFFER_SIZE = 32 * 1024;
	private static final long STATUS_WAIT_MS = 1000;

	// HttpURLConnection gives requests of these methods this Content-Type when the app sets none.
	private static final Set<String> FORM_DEFAULT_METHODS = new HashSet<String>( Arrays.asList( "POST", "PUT", "PATCH", "DELETE", "OPTIONS" ) );
	private static final String FORM_CONTENT_TYPE = "application/x-www-form-urlencoded";

	// The callbacks never run on the request pool: a pool thread waits for them.
	private static final ExecutorService CALLBACKS = Executors.newCachedThreadPool( new ThreadFactory()
	{
		private final AtomicInteger fCount = new AtomicInteger();

		@Override
		public Thread newThread( Runnable runnable )
		{
			return new Thread( runnable, "network-http-engine-" + fCount.incrementAndGet() );
		}
	});

	private static HttpEngine sEngine = null;
	private static boolean sIsBuilding = false;
	private static boolean sHasFailed = false;

	private final URL fUrl;
	private final String fOrigin;
	private final String fMethod;
	private final Map<String, List<String>> fRequestHeaders;
	private final Body fBody;
	private final int fTimeoutMs;
	private final HttpExchange fFallback;

	// Guarded by this.
	private UrlRequest fRequest = null;
	private boolean fUsesFallback = false;
	private boolean fIsCancelled = false;
	private boolean fIsReleased = false;
	private UrlResponseInfo fInfo = null;
	private Map<String, List<String>> fHeaders = null;
	private long fContentLength = -1;
	private boolean fIsDecoded = false;
	private byte[] fChunk = null;
	private int fChunkOffset = 0;
	private boolean fIsReading = false;
	private boolean fIsDone = false;
	private long fBytesRead = 0;
	private long fBytesReceived = 0; // from the network, headers included
	private long fBytesSent = 0;
	private IOException fError = null;
	private boolean fIsCertificateRefused = false;
	private long fLastActivity = 0;

	private long fBytesSentReported = 0; // the request's thread only
	private ByteBuffer fBuffer = null;

	/** Fallback serves the hop when HttpEngine cannot create or start the request. */
	HttpEngineTransport( URL url, String method, Map<String, List<String>> headers, Body body, int timeoutMs, HttpExchange fallback )
	{
		fUrl = url;
		fOrigin = NetworkRequest.originOf( url );
		fMethod = method;
		fRequestHeaders = headers;
		fBody = body;
		fTimeoutMs = timeoutMs;
		fFallback = fallback;
	}

	/** Null when the engine is ready; the first call starts building it in the background. */
	static synchronized String closedBy()
	{
		if ( null != sEngine )
		{
			return null;
		}
		if ( sHasFailed )
		{
			return "engine-failed";
		}
		if ( !sIsBuilding )
		{
			sIsBuilding = true;
			new Thread( new Runnable()
			{
				@Override
				public void run()
				{
					buildEngine( com.ansca.corona.CoronaEnvironment.getApplicationContext() );
				}
			}, "network-http-engine-build" ).start();
		}
		return "engine-not-ready";
	}

	private static void buildEngine( Context context )
	{
		HttpEngine engine = null;
		try
		{
			engine = new HttpEngine.Builder( context )
				.setEnableHttpCache( HttpEngine.Builder.HTTP_CACHE_DISABLED, 0 )
				.setEnableBrotli( false )
				.setEnableQuic( true )
				.setUserAgent( System.getProperty("http.agent") )
				.build();
			NetworkRequest.debug("HttpEngine %s is ready", HttpEngine.getVersionString());
		}
		catch (Throwable e)
		{
			NetworkRequest.error("HttpEngine could not be built, HttpURLConnection serves every request: %s", e);
		}
		synchronized (HttpEngineTransport.class)
		{
			sEngine = engine;
			sHasFailed = ( null == engine );
			sIsBuilding = false;
		}
	}

	private static synchronized HttpEngine engine()
	{
		return sEngine;
	}

	@Override
	public int send() throws IOException
	{
		UrlRequest request;
		try
		{
			request = newRequest();
			synchronized (this)
			{
				throwIfCancelled();
				fRequest = request;
				fLastActivity = SystemClock.uptimeMillis();
			}
			request.start();
			boolean isCancelled;
			synchronized (this)
			{
				isCancelled = fIsCancelled;
			}
			// A cancel before start() is ignored by the request, so it is cancelled again once started.
			if ( isCancelled )
			{
				request.cancel();
			}
		}
		catch (RuntimeException e)
		{
			NetworkRequest.debug("HttpEngine could not start the request, HttpURLConnection serves it: %s", e);
			return sendByFallback();
		}
		try
		{
			awaitHeaders();
		}
		catch (IOException e)
		{
			if ( !isCertificateRefusedBeforeResponse() )
			{
				throw e;
			}
			// The handshake failed before a byte of the request was sent: HttpURLConnection checks the certificate itself and gives its own words.
			NetworkRequest.debug("HttpEngine refused the certificate, HttpURLConnection serves the request: %s", e);
			return sendByFallback();
		}
		synchronized (this)
		{
			return fInfo.getHttpStatusCode();
		}
	}

	private UrlRequest newRequest()
	{
		UrlRequest.Builder builder = engine().newUrlRequestBuilder( fUrl.toString(), CALLBACKS, new Callback() );
		builder.setHttpMethod( fMethod );
		for ( Map.Entry<String, List<String>> entry : fRequestHeaders.entrySet() )
		{
			// The gate lets through only a Host equal to the URL's, which HttpEngine sets itself.
			if ( entry.getKey().equalsIgnoreCase("Host") )
			{
				continue;
			}
			for ( String value : entry.getValue() )
			{
				builder.addHeader( entry.getKey(), value );
			}
		}
		if ( FORM_DEFAULT_METHODS.contains( fMethod ) && null == NetworkRequest.lastHeaderValue( fRequestHeaders, "Content-Type" ) )
		{
			builder.addHeader( "Content-Type", FORM_CONTENT_TYPE );
		}
		if ( null != fBody )
		{
			builder.setUploadDataProvider( new Upload(), CALLBACKS );
		}
		return builder.build();
	}

	private int sendByFallback() throws IOException
	{
		release();
		boolean isCancelled;
		synchronized (this)
		{
			fUsesFallback = true;
			isCancelled = fIsCancelled;
		}
		if ( isCancelled )
		{
			fFallback.cancel();
		}
		return fFallback.send();
	}

	private synchronized boolean isCertificateRefusedBeforeResponse()
	{
		return fIsCertificateRefused && null == fInfo && !fIsCancelled;
	}

	@Override
	public synchronized Map<String, List<String>> headers()
	{
		return fUsesFallback ? fFallback.headers() : fHeaders;
	}

	@Override
	public InputStream body() throws IOException
	{
		synchronized (this)
		{
			if ( fUsesFallback )
			{
				return fFallback.body();
			}
			int status = fInfo.getHttpStatusCode();
			if ( ( status >= 200 && status < 300 ) || status >= 400 )
			{
				return new ResponseStream();
			}
			return null;
		}
	}

	@Override
	public void cancel()
	{
		UrlRequest request;
		boolean usesFallback;
		synchronized (this)
		{
			fIsCancelled = true;
			request = fRequest;
			usesFallback = fUsesFallback;
			notifyAll();
		}
		if ( usesFallback )
		{
			fFallback.cancel();
		}
		else if ( null != request )
		{
			request.cancel();
		}
		release();
	}

	private void release()
	{
		synchronized (this)
		{
			if ( fIsReleased )
			{
				return;
			}
			fIsReleased = true;
		}
		TransportGate.INSTANCE.release( fOrigin );
	}

	private void throwIfCancelled() throws IOException
	{
		if ( fIsCancelled )
		{
			throw new IOException("Canceled");
		}
	}

	private void throwIfFailed() throws IOException
	{
		if ( null != fError )
		{
			throw fError;
		}
		throwIfCancelled();
	}

	// Before the headers the timer allows one more period while the server has the whole request, and waits while the body is still being sent.
	private void awaitHeaders() throws IOException
	{
		boolean hasExtraPeriod = true;
		while ( !await( true ) )
		{
			int status = requestStatus();
			if ( status == UrlRequest.Status.SENDING_REQUEST )
			{
				touch();
			}
			else if ( status == UrlRequest.Status.WAITING_FOR_RESPONSE && hasExtraPeriod )
			{
				hasExtraPeriod = false;
				touch();
			}
			else
			{
				fail( new SocketTimeoutException("timeout") );
			}
		}
	}

	// Waits for the headers, or for the next chunk, the end or a read to issue; false when the timer expired first.
	private boolean await( boolean forHeaders ) throws IOException
	{
		while ( true )
		{
			long bytesSent;
			synchronized (this)
			{
				if ( forHeaders ? ( null != fInfo ) : ( null != fChunk || ( fIsDone && null == fError ) || !fIsReading ) )
				{
					return true;
				}
				throwIfFailed();
				bytesSent = fBytesSent;
				if ( bytesSent == fBytesSentReported )
				{
					long timeLeft = ( fTimeoutMs > 0 ) ? fLastActivity + fTimeoutMs - SystemClock.uptimeMillis() : 0;
					if ( fTimeoutMs > 0 && timeLeft <= 0 )
					{
						return false;
					}
					waitUninterrupted( timeLeft );
					continue;
				}
			}
			fBytesSentReported = bytesSent;
			fBody.sent( bytesSent );
		}
	}

	// The timer counts uptime, which stands still while the phone sleeps, as the socket's own limit does.
	private void waitUninterrupted( long timeoutMs ) throws IOException
	{
		try
		{
			wait( timeoutMs );
		}
		catch (InterruptedException e)
		{
			Thread.currentThread().interrupt();
			throw new InterruptedIOException();
		}
	}

	private synchronized void touch()
	{
		fLastActivity = SystemClock.uptimeMillis();
		notifyAll();
	}

	private int requestStatus()
	{
		UrlRequest request;
		synchronized (this)
		{
			request = fRequest;
		}
		final int[] status = { UrlRequest.Status.INVALID };
		final CountDownLatch answered = new CountDownLatch( 1 );
		request.getStatus( new UrlRequest.StatusListener()
		{
			@Override
			public void onStatus( int value )
			{
				status[0] = value;
				answered.countDown();
			}
		});
		try
		{
			answered.await( STATUS_WAIT_MS, TimeUnit.MILLISECONDS );
		}
		catch (InterruptedException e)
		{
			Thread.currentThread().interrupt();
		}
		return status[0];
	}

	private void fail( IOException error ) throws IOException
	{
		UrlRequest request;
		synchronized (this)
		{
			if ( null == fError )
			{
				fError = error;
			}
			request = fRequest;
		}
		request.cancel();
		release();
		throw error;
	}

	// The body, read on the request's thread; HttpEngine is asked for the next chunk only when the last one was read.
	private final class ResponseStream extends InputStream
	{
		@Override
		public int read() throws IOException
		{
			byte[] one = new byte[1];
			return ( read( one, 0, 1 ) < 0 ) ? -1 : ( one[0] & 0xff );
		}

		@Override
		public int read( byte[] buffer, int offset, int length ) throws IOException
		{
			while ( true )
			{
				UrlRequest readFrom = null;
				synchronized (HttpEngineTransport.this)
				{
					if ( null != fChunk )
					{
						return takeFromChunk( buffer, offset, length );
					}
					if ( fIsDone && null == fError )
					{
						throwIfShort();
						return -1;
					}
					throwIfFailed();
					if ( !fIsReading )
					{
						fIsReading = true;
						fLastActivity = SystemClock.uptimeMillis();
						fBuffer = ( null == fBuffer ) ? ByteBuffer.allocateDirect( BUFFER_SIZE ) : fBuffer;
						fBuffer.clear();
						readFrom = fRequest;
					}
				}
				if ( null != readFrom )
				{
					readNext( readFrom );
				}
				if ( !await( false ) )
				{
					fail( new SocketTimeoutException("timeout") );
				}
			}
		}

		@Override
		public void close()
		{
			HttpEngineTransport.this.cancel();
		}
	}

	private void readNext( UrlRequest request ) throws IOException
	{
		try
		{
			request.read( fBuffer );
		}
		catch (IllegalStateException e)
		{
			// The request ended or was cancelled meanwhile.
			fail( new IOException( e.getMessage() ) );
		}
	}

	private int takeFromChunk( byte[] buffer, int offset, int length )
	{
		int count = Math.min( length, fChunk.length - fChunkOffset );
		System.arraycopy( fChunk, fChunkOffset, buffer, offset, count );
		fChunkOffset += count;
		if ( fChunkOffset == fChunk.length )
		{
			fChunk = null;
		}
		return count;
	}

	// Fewer bytes than the Content-Length is today's error; of a decoded body, the bytes received from the network count, headers included.
	private void throwIfShort() throws IOException
	{
		boolean hasNoBody = fMethod.equals("HEAD") || fInfo.getHttpStatusCode() == 204 || fInfo.getHttpStatusCode() == 304;
		long bytes = fIsDecoded ? fBytesReceived : fBytesRead;
		if ( !hasNoBody && fContentLength >= 0 && bytes < fContentLength )
		{
			throw new ProtocolException("unexpected end of stream");
		}
	}

	private final class Callback implements UrlRequest.Callback
	{
		@Override
		public void onRedirectReceived( UrlRequest request, UrlResponseInfo info, String newLocationUrl )
		{
			// The redirect loop decides the next hop from the raw Location.
			responseStarted( info );
			request.cancel();
		}

		@Override
		public void onResponseStarted( UrlRequest request, UrlResponseInfo info )
		{
			responseStarted( info );
		}

		@Override
		public void onReadCompleted( UrlRequest request, UrlResponseInfo info, ByteBuffer buffer )
		{
			buffer.flip();
			synchronized (HttpEngineTransport.this)
			{
				if ( buffer.hasRemaining() )
				{
					fChunk = new byte[buffer.remaining()];
					fChunkOffset = 0;
					buffer.get( fChunk );
					fBytesRead += fChunk.length;
				}
				fIsReading = false;
				fLastActivity = SystemClock.uptimeMillis();
				HttpEngineTransport.this.notifyAll();
			}
		}

		@Override
		public void onSucceeded( UrlRequest request, UrlResponseInfo info )
		{
			synchronized (HttpEngineTransport.this)
			{
				fBytesReceived = info.getReceivedByteCount();
				fIsDone = true;
				HttpEngineTransport.this.notifyAll();
			}
			release();
		}

		@Override
		public void onFailed( UrlRequest request, UrlResponseInfo info, HttpException error )
		{
			String message = String.valueOf( error.getMessage() );
			synchronized (HttpEngineTransport.this)
			{
				fIsCertificateRefused = message.contains("ERR_CERT_") || message.contains("ERR_SSL_PINNED_KEY_NOT_IN_CERT_CHAIN");
			}
			ended( todaysError( error ) );
		}

		@Override
		public void onCanceled( UrlRequest request, UrlResponseInfo info )
		{
			ended( new IOException("Canceled") );
		}

		private void responseStarted( UrlResponseInfo info )
		{
			TransportGate.INSTANCE.learned( fOrigin, protocolOf( info ) );
			Map<String, List<String>> headers = info.getHeaders().getAsMap();
			synchronized (HttpEngineTransport.this)
			{
				fInfo = info;
				fIsDecoded = isDecoded( headers );
				fContentLength = NetworkRequest.contentLength( headers );
				fHeaders = luaVisibleHeaders( info, fIsDecoded );
				fLastActivity = SystemClock.uptimeMillis();
				HttpEngineTransport.this.notifyAll();
			}
		}

		private void ended( IOException error )
		{
			synchronized (HttpEngineTransport.this)
			{
				if ( null == fError && !fIsDone )
				{
					fError = error;
				}
				fIsDone = true;
				HttpEngineTransport.this.notifyAll();
			}
			release();
		}
	}

	// Today's status line and headers: HttpEngine removes the coding of a body it decoded, but not the headers that describe it.
	private static Map<String, List<String>> luaVisibleHeaders( UrlResponseInfo info, boolean isDecoded )
	{
		Map<String, List<String>> headers = new LinkedHashMap<String, List<String>>();
		headers.put( null, Collections.singletonList( statusLine( info ) ) );
		for ( Map.Entry<String, String> header : info.getHeaders().getAsList() )
		{
			String name = header.getKey();
			if ( isDecoded && ( name.equalsIgnoreCase("Content-Length") || name.equalsIgnoreCase("Content-Encoding") ) )
			{
				continue;
			}
			List<String> values = headers.get( name );
			if ( null == values )
			{
				values = new ArrayList<String>();
				headers.put( name, values );
			}
			values.add( header.getValue() );
		}
		return headers;
	}

	// HttpEngine decodes the codings it asks for.
	private static boolean isDecoded( Map<String, List<String>> headers )
	{
		String coding = NetworkRequest.lastHeaderValue( headers, "Content-Encoding" );
		if ( null == coding )
		{
			return false;
		}
		coding = coding.trim().toLowerCase(Locale.US);
		return coding.equals("gzip") || coding.equals("x-gzip") || coding.equals("deflate");
	}

	private static String protocolOf( UrlResponseInfo info )
	{
		String protocol = info.getNegotiatedProtocol();
		return ( null == protocol ) ? "" : protocol;
	}

	// HTTP/1.x answers keep today's line with its text; HTTP/2 and HTTP/3 have none.
	private static String statusLine( UrlResponseInfo info )
	{
		String protocol = protocolOf( info );
		int status = info.getHttpStatusCode();
		if ( protocol.equals("h2") )
		{
			return "HTTP/2 " + status;
		}
		if ( protocol.startsWith("h3") || protocol.startsWith("quic") )
		{
			return "HTTP/3 " + status;
		}
		String version = protocol.startsWith("http/1") ? protocol.toUpperCase(Locale.US) : "HTTP/1.1";
		return version + " " + status + " " + info.getHttpStatusText();
	}

	// HttpEngine's failures in the words HttpURLConnection uses for them.
	private IOException todaysError( HttpException error )
	{
		// A body that can't be read comes back wrapped; the file's own error is today's text.
		if ( error instanceof CallbackException && error.getCause() instanceof IOException )
		{
			return (IOException)error.getCause();
		}
		String message = String.valueOf( error.getMessage() );
		if ( message.contains("ERR_CONTENT_LENGTH_MISMATCH") || message.contains("ERR_INCOMPLETE_CHUNKED_ENCODING") )
		{
			return new ProtocolException("unexpected end of stream");
		}
		if ( !( error instanceof NetworkException ) )
		{
			return error;
		}
		switch ( ((NetworkException)error).getErrorCode() )
		{
			case NetworkException.ERROR_HOSTNAME_NOT_RESOLVED:
			case NetworkException.ERROR_INTERNET_DISCONNECTED:
				return new UnknownHostException("Unable to resolve host \"" + fUrl.getHost() + "\": No address associated with hostname");
			case NetworkException.ERROR_CONNECTION_REFUSED:
				return new ConnectException("Failed to connect to " + address( fUrl.getHost() ) + ":" + fUrl.getDefaultPort());
			case NetworkException.ERROR_CONNECTION_CLOSED:
			case NetworkException.ERROR_CONNECTION_RESET:
				return new ProtocolException("unexpected end of stream");
			case NetworkException.ERROR_TIMED_OUT:
			case NetworkException.ERROR_CONNECTION_TIMED_OUT:
				return new SocketTimeoutException("timeout");
			default:
				return error;
		}
	}

	// "name/address" as HttpURLConnection writes it.
	private static String address( String host )
	{
		try
		{
			return InetAddress.getByName( host ).toString();
		}
		catch (UnknownHostException e)
		{
			return host;
		}
	}

	// The hop's body, read on a callback thread; the request's thread reports the progress.
	private final class Upload extends UploadDataProvider
	{
		private InputStream fIn = null;
		private final byte[] fBytes = new byte[BUFFER_SIZE];

		@Override
		public long getLength()
		{
			return fBody.length();
		}

		@Override
		public void read( UploadDataSink sink, ByteBuffer buffer ) throws IOException
		{
			if ( null == fIn )
			{
				fIn = fBody.open();
			}
			int count = fIn.read( fBytes, 0, Math.min( fBytes.length, buffer.remaining() ) );
			if ( count < 0 )
			{
				sink.onReadSucceeded( true );
				return;
			}
			buffer.put( fBytes, 0, count );
			synchronized (HttpEngineTransport.this)
			{
				fBytesSent += count;
				fLastActivity = SystemClock.uptimeMillis();
				HttpEngineTransport.this.notifyAll();
			}
			sink.onReadSucceeded( false );
		}

		@Override
		public void rewind( UploadDataSink sink )
		{
			// HttpEngine asks for the body again after it lost a connection it had reused; the server may have the request already.
			sink.onRewindError( new ProtocolException("unexpected end of stream") );
		}

		@Override
		public void close() throws IOException
		{
			if ( null != fIn )
			{
				fIn.close();
				fIn = null;
			}
		}
	}
}
