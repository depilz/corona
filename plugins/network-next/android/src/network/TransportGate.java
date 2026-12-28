//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package network;

import java.net.*;
import java.util.*;

import javax.net.ssl.HttpsURLConnection;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;

/** Decides, for each hop, whether HttpEngine may serve it; otherwise HttpURLConnection does. */
final class TransportGate
{
	static final TransportGate INSTANCE = new TransportGate();

	private static final int MIN_API = 34;
	private static final int MAX_UNKNOWN_PER_ORIGIN = 6;
	private static final int MAX_ORIGINS = 256;

	private static final Set<String> RESERVED_HEADERS = new HashSet<String>( Arrays.asList(
		"accept-encoding", "connection", "content-length", "expect", "te", "trailer", "transfer-encoding", "upgrade" ) );

	private static final String[] DEFAULT_NAMES = { "CookieHandler", "ResponseCache", "ProxySelector", "HostnameVerifier", "SSLSocketFactory" };

	private final Object[] fDefaults;
	private Boolean fHasPermission = null;

	// Origin -> whether it answered over HTTP/1.x; the least recently used is forgotten.
	private final Map<String, Boolean> fIsHttp1 = new LinkedHashMap<String, Boolean>( 16, 0.75f, true )
	{
		@Override
		protected boolean removeEldestEntry( Map.Entry<String, Boolean> eldest )
		{
			return size() > MAX_ORIGINS;
		}
	};
	private final Map<String, Integer> fRunning = new HashMap<String, Integer>();

	private TransportGate()
	{
		fDefaults = isApiSupported() ? expectedDefaults() : null;
	}

	/** Null when HttpEngine serves the hop, which then counts as running on its origin until release(); otherwise the rule that closed the gate. */
	synchronized String closedBy( URL url, Map<String, List<String>> headers, boolean handleRedirects )
	{
		if ( !isApiSupported() )
		{
			return "api-level";
		}
		if ( !hasPermission() )
		{
			return "permission";
		}
		if ( !isPlainUrl( url ) )
		{
			return "url";
		}
		if ( !handleRedirects )
		{
			return "redirects-off";
		}
		String header = reservedHeader( url, headers );
		if ( null != header )
		{
			return "header " + header;
		}
		String changedDefault = changedDefault();
		if ( null != changedDefault )
		{
			return "default " + changedDefault;
		}
		String origin = NetworkRequest.originOf( url );
		Boolean isHttp1 = fIsHttp1.get( origin );
		if ( Boolean.TRUE.equals( isHttp1 ) )
		{
			return "http1-origin";
		}
		String engineClosed = HttpEngineTransport.closedBy();
		if ( null != engineClosed )
		{
			return engineClosed;
		}
		if ( null == isHttp1 && running( origin ) >= MAX_UNKNOWN_PER_ORIGIN )
		{
			return "origin-busy";
		}
		fRunning.put( origin, running( origin ) + 1 );
		return null;
	}

	synchronized void learned( String origin, String protocol )
	{
		if ( protocol.startsWith("http/1") )
		{
			fIsHttp1.put( origin, true );
		}
		else if ( protocol.equals("h2") || protocol.startsWith("h3") || protocol.startsWith("quic") )
		{
			fIsHttp1.put( origin, false );
		}
	}

	/** Ends a hop that closedBy() let through. */
	synchronized void release( String origin )
	{
		int running = running( origin ) - 1;
		if ( running <= 0 )
		{
			fRunning.remove( origin );
		}
		else
		{
			fRunning.put( origin, running );
		}
	}

	private int running( String origin )
	{
		Integer running = fRunning.get( origin );
		return ( null == running ) ? 0 : running;
	}

	private static boolean isApiSupported()
	{
		return android.os.Build.VERSION.SDK_INT >= MIN_API;
	}

	// Without ACCESS_NETWORK_STATE, building or using HttpEngine ends the process.
	private boolean hasPermission()
	{
		Context context = com.ansca.corona.CoronaEnvironment.getApplicationContext();
		if ( null == fHasPermission && null != context )
		{
			fHasPermission = context.checkPermission( Manifest.permission.ACCESS_NETWORK_STATE,
				android.os.Process.myPid(), android.os.Process.myUid() ) == PackageManager.PERMISSION_GRANTED;
		}
		return Boolean.TRUE.equals( fHasPermission );
	}

	// https on port 443, no user info or fragment, and only text that HttpEngine's URL parser keeps as it is.
	private static boolean isPlainUrl( URL url )
	{
		return url.getProtocol().equals("https")
			&& ( url.getPort() == -1 || url.getPort() == 443 )
			&& null == url.getUserInfo()
			&& null == url.getRef()
			&& isPlainHost( url.getHost() )
			&& isPlainPathAndQuery( url.getFile() );
	}

	// Lower-case names whose last label starts with a letter: no IP literal or number form to rewrite.
	private static boolean isPlainHost( String host )
	{
		if ( !host.matches("[a-z0-9-]+(\\.[a-z0-9-]+)*\\.?") )
		{
			return false;
		}
		String[] labels = host.split("\\.");
		char first = labels[labels.length - 1].charAt(0);
		return first >= 'a' && first <= 'z';
	}

	private static boolean isPlainPathAndQuery( String file )
	{
		int queryStart = file.indexOf('?');
		String path = ( queryStart < 0 ) ? file : file.substring( 0, queryStart );
		for ( String segment : path.split( "/", -1 ) )
		{
			if ( segment.equals(".") || segment.equals("..") )
			{
				return false;
			}
		}
		for ( int i = 0; i < file.length(); i++ )
		{
			char c = file.charAt( i );
			if ( c == '%' )
			{
				if ( !isKeptEscape( file, i ) )
				{
					return false;
				}
				i += 2;
			}
			else if ( !isUnreserved( c ) && "!$&()*+,;=:@/?".indexOf( c ) < 0 )
			{
				return false;
			}
		}
		return true;
	}

	// Upper-case hex of a byte that is not unreserved: the parser decodes escapes of unreserved bytes.
	private static boolean isKeptEscape( String text, int at )
	{
		if ( at + 2 >= text.length() )
		{
			return false;
		}
		String hex = text.substring( at + 1, at + 3 );
		if ( !hex.matches("[0-9A-F]{2}") )
		{
			return false;
		}
		return !isUnreserved( (char)Integer.parseInt( hex, 16 ) );
	}

	private static boolean isUnreserved( char c )
	{
		return ( c >= 'a' && c <= 'z' ) || ( c >= 'A' && c <= 'Z' ) || ( c >= '0' && c <= '9' ) || c == '-' || c == '.' || c == '_' || c == '~';
	}

	// The first header the app set that HttpEngine sets itself; a Host equal to the URL's is allowed.
	private static String reservedHeader( URL url, Map<String, List<String>> headers )
	{
		for ( Map.Entry<String, List<String>> entry : headers.entrySet() )
		{
			String name = entry.getKey();
			if ( RESERVED_HEADERS.contains( name.toLowerCase(Locale.US) ) )
			{
				return name;
			}
			if ( name.equalsIgnoreCase("Host") && !isUrlHost( url, entry.getValue() ) )
			{
				return name;
			}
		}
		return null;
	}

	private static boolean isUrlHost( URL url, List<String> values )
	{
		for ( String value : values )
		{
			if ( !value.equalsIgnoreCase( url.getHost() ) && !value.equalsIgnoreCase( url.getAuthority() ) )
			{
				return false;
			}
		}
		return true;
	}

	// The first process-wide default that other code replaced since this class loaded; HttpEngine would not use it.
	private String changedDefault()
	{
		Object[] now = processDefaults();
		for ( int i = 0; i < now.length; i++ )
		{
			if ( now[i] != fDefaults[i] )
			{
				return DEFAULT_NAMES[i];
			}
		}
		return null;
	}

	// HttpEngine uses no CookieHandler or ResponseCache and the platform sets none, so one already set when this class loads closes the gate too.
	private static Object[] expectedDefaults()
	{
		Object[] defaults = processDefaults();
		defaults[0] = null; // CookieHandler
		defaults[1] = null; // ResponseCache
		return defaults;
	}

	private static Object[] processDefaults()
	{
		return new Object[] {
			CookieHandler.getDefault(),
			ResponseCache.getDefault(),
			ProxySelector.getDefault(),
			HttpsURLConnection.getDefaultHostnameVerifier(),
			HttpsURLConnection.getDefaultSSLSocketFactory()
		};
	}
}
