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

/** One hop of a network request: one HTTP exchange that never follows a redirect; the redirect loop picks the next hop. */
interface HttpExchange
{
	/** A request body that can be sent again from its start on a later hop. */
	interface Body
	{
		InputStream open() throws IOException;

		/** Length in bytes, or -1 when unknown. */
		long length();

		/** Called after each chunk is written, with the bytes of this hop written so far. */
		void sent( long bytesSent );
	}

	/** Sends the request, blocks until the response headers arrive and returns the status. */
	int send() throws IOException;

	/** The response headers after send(); the null key holds the status line. */
	Map<String, List<String>> headers();

	/** A blocking stream after send(): the 2xx body, the error body for 400 and up, otherwise null. */
	InputStream body() throws IOException;

	/** Stops the hop at once, from any thread: a blocked send() or read fails. Also releases a finished hop. */
	void cancel();

	final class UrlConnectionExchange implements HttpExchange
	{
		private final HttpURLConnection fConnection;
		private final Body fBody;
		private volatile boolean fCancelled = false;
		private int fStatus = -1;

		/** Each header name's first value replaces any set before and the others are added; a null body sends none. */
		public UrlConnectionExchange( URL url, String method, Map<String, List<String>> headers, Body body, int timeoutMs ) throws IOException
		{
			fConnection = (HttpURLConnection) url.openConnection();
			fConnection.setConnectTimeout( timeoutMs );
			fConnection.setReadTimeout( timeoutMs );

			// fix 'PATCH' request Error
			if (method.equals("PATCH") && android.os.Build.VERSION.SDK_INT <= 19) // 19=android.os.Build.VERSION_CODES.KITKAT
			{
				fConnection.setRequestProperty("X-HTTP-Method-Override", "PATCH");
				fConnection.setRequestMethod("POST");
			}
			else
			{
				fConnection.setRequestMethod( method );
			}
			fConnection.setInstanceFollowRedirects( false );

			for (Map.Entry<String, List<String>> entry : headers.entrySet())
			{
				List<String> values = entry.getValue();
				fConnection.setRequestProperty(entry.getKey(), values.get(0));
				for (int i = 1; i < values.size(); i++)
				{
					fConnection.addRequestProperty(entry.getKey(), values.get(i));
				}
			}

			fBody = body;
			if ( null != body )
			{
				fConnection.setDoOutput(true);

				// Without a streaming mode the connection buffers the whole body in memory.
				long length = body.length();
				if ((length > 0) && (length < Integer.MAX_VALUE))
				{
					fConnection.setFixedLengthStreamingMode((int)length);
				}
				else
				{
					fConnection.setChunkedStreamingMode(0);
				}
			}
		}

		@Override
		public int send() throws IOException
		{
			stopIfCancelled();
			fConnection.connect();

			// disconnect() may do nothing while the name is resolved or the socket connects.
			stopIfCancelled();

			if ( null != fBody )
			{
				writeBody();
			}
			fStatus = fConnection.getResponseCode();
			return fStatus;
		}

		@Override
		public Map<String, List<String>> headers()
		{
			return fConnection.getHeaderFields();
		}

		@Override
		public InputStream body() throws IOException
		{
			if ( fStatus >= 200 && fStatus < 300 )
			{
				return fConnection.getInputStream();
			}
			return fConnection.getErrorStream();
		}

		@Override
		public void cancel()
		{
			fCancelled = true;
			try
			{
				fConnection.disconnect();
			}
			catch (RuntimeException e)
			{
				// Closing a TLS connection writes to the network, and Android may refuse that on the UI thread; the request's own thread closes it then.
				NetworkRequest.debug("The connection could not be closed on this thread: %s", e);
			}
		}

		private void stopIfCancelled() throws IOException
		{
			if ( fCancelled )
			{
				throw new IOException("Canceled");
			}
		}

		private void writeBody() throws IOException
		{
			InputStream in = null;
			OutputStream out = null;
			try
			{
				in = new BufferedInputStream( fBody.open() );
				out = new BufferedOutputStream( fConnection.getOutputStream() );

				byte[] buffer = new byte[1024];
				int bufferLength = 0;
				long bytesSent = 0;
				while (!fCancelled && ((bufferLength = in.read(buffer)) > 0))
				{
					out.write(buffer, 0, bufferLength);
					bytesSent += bufferLength;
					fBody.sent( bytesSent );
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
			}
		}
	}
}
