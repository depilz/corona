//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#import "AppleNetworkStatus.h"

#import <Network/Network.h>

#include <dns_sd.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <stddef.h>

// ----------------------------------------------------------------------------

const char kNetworkStatusEvent[] = "networkStatus";

static const int64_t kFirstEventTimeout = 5 * NSEC_PER_SEC;
static const int64_t kFirstPathTimeout = 50 * NSEC_PER_MSEC;

NetworkStatusFields NetworkStatusFieldsFor( NetworkPathFacts path, NetworkHostFacts host )
{
	bool isPathUp = path.isSatisfied || path.isSatisfiable;
	bool isFamilyRouted = ( host.hasIPv4 && path.hasIPv4 ) || ( host.hasIPv6 && path.hasIPv6 );
	// A path that is only satisfiable has no interface yet, so it may know no family.
	bool isFamilyUnknown = path.isSatisfiable && ! path.hasIPv4 && ! path.hasIPv6 && ( host.hasIPv4 || host.hasIPv6 );
	bool isViaPath = ! host.isLocal && isPathUp && ( isFamilyRouted || isFamilyUnknown );

	NetworkStatusFields fields;
	fields.isReachable = host.isLocal || isViaPath;
	fields.isConnectionRequired = isViaPath && path.isSatisfiable;
	fields.isConnectionOnDemand = fields.isConnectionRequired && ! path.usesCellular;
	fields.isInteractionRequired = false;
	fields.isReachableViaCellular = isViaPath && path.usesCellular;
	fields.isReachableViaWiFi = fields.isReachable && ! fields.isReachableViaCellular;
	return fields;
}

// ----------------------------------------------------------------------------

// Lua is only touched on the main thread, in the same run loop mode as the engine's own events.
static void performOnMainThread( dispatch_block_t block )
{
	CFRunLoopRef mainRunLoop = CFRunLoopGetMain();
	CFRunLoopPerformBlock( mainRunLoop, kCFRunLoopDefaultMode, block );
	CFRunLoopWakeUp( mainRunLoop );
}

// The address written in numbers, with the interface of a link-local one ("fe80::1%en0"); nil for a name.
static NSData* numericAddress( const char *name )
{
	struct addrinfo hints = {};
	hints.ai_flags = AI_NUMERICHOST;
	hints.ai_socktype = SOCK_STREAM;

	struct addrinfo *info = NULL;
	if ( 0 != getaddrinfo( name, NULL, &hints, &info ) )
	{
		return nil;
	}

	NSData *address = [NSData dataWithBytes:info->ai_addr length:info->ai_addrlen];
	const struct sockaddr_in6 *ipv6 = (const struct sockaddr_in6*)info->ai_addr;
	if ( AF_INET6 == info->ai_family && IN6_IS_ADDR_V4MAPPED( &ipv6->sin6_addr ) )
	{
		// "::ffff:127.0.0.1" is another way to write 127.0.0.1.
		struct sockaddr_in ipv4 = {};
		ipv4.sin_len = sizeof( ipv4 );
		ipv4.sin_family = AF_INET;
		memcpy( &ipv4.sin_addr, &ipv6->sin6_addr.s6_addr[12], sizeof( ipv4.sin_addr ) );
		address = [NSData dataWithBytes:&ipv4 length:sizeof( ipv4 )];
	}
	freeaddrinfo( info );
	return address;
}

// True when the address is the interface's own or inside the network the interface is connected to.
static bool isOnInterfaceNetwork( const struct sockaddr *address, const struct ifaddrs *interface )
{
	const unsigned int kUpAndRunning = IFF_UP | IFF_RUNNING;
	if ( NULL == interface->ifa_addr || address->sa_family != interface->ifa_addr->sa_family || kUpAndRunning != ( interface->ifa_flags & kUpAndRunning ) )
	{
		return false;
	}

	bool isIPv4 = ( AF_INET == address->sa_family );
	const struct sockaddr_in6 *ipv6 = (const struct sockaddr_in6*)address;
	// A link-local address belongs to one interface; without its interface it cannot be reached.
	if ( ! isIPv4 && IN6_IS_ADDR_LINKLOCAL( &ipv6->sin6_addr ) && ipv6->sin6_scope_id != ( (const struct sockaddr_in6*)interface->ifa_addr )->sin6_scope_id )
	{
		return false;
	}
	size_t offset = isIPv4 ? offsetof( struct sockaddr_in, sin_addr ) : offsetof( struct sockaddr_in6, sin6_addr );
	size_t length = isIPv4 ? sizeof( struct in_addr ) : sizeof( struct in6_addr );

	// A netmask may be shorter than its family's address: the missing bytes are zero.
	uint8_t mask[sizeof( struct in6_addr )] = {};
	bool hasMask = false;
	const struct sockaddr *netmask = interface->ifa_netmask;
	for ( size_t i = 0; netmask && i < length && offset + i < netmask->sa_len; i++ )
	{
		mask[i] = ( (const uint8_t*)netmask )[offset + i];
		hasMask |= ( 0 != mask[i] );
	}

	const uint8_t *hostBytes = (const uint8_t*)address + offset;
	const uint8_t *interfaceBytes = (const uint8_t*)interface->ifa_addr + offset;
	for ( size_t i = 0; i < length; i++ )
	{
		if ( ( hostBytes[i] ^ interfaceBytes[i] ) & ( hasMask ? mask[i] : 0xFF ) )
		{
			return false;
		}
	}
	return true;
}

static void pushField( lua_State *L, const char *name, bool value )
{
	lua_pushboolean( L, value );
	lua_setfield( L, -2, name );
}

// ----------------------------------------------------------------------------

// One host given to network.setStatusListener(): the listener is main-thread only, everything else belongs to the status queue.
@interface CoronaNetworkStatusHost : NSObject
{
	@public
	NSString *fName;
	lua_State *fLuaState;
	CoronaLuaRef fListener;

	CoronaNetworkStatus *fStatus;
	DNSServiceRef fLookup;
	NSMutableSet *fAddresses;
	bool fHasIPv4Answer;
	bool fHasIPv6Answer;
	bool fIsLookedUp;
	bool fIsTimedOut;
	bool fIsRemoved;
	bool fHasReported;
	NetworkStatusFields fLastFields;
}

-(id)initWithName:(NSString*)name listener:(CoronaLuaRef)listener luaState:(lua_State*)luaState status:(CoronaNetworkStatus*)status;
-(void)setListener:(CoronaLuaRef)listener;
-(void)dispatchFields:(NetworkStatusFields)fields;

@end

@implementation CoronaNetworkStatusHost

-(id)initWithName:(NSString*)name listener:(CoronaLuaRef)listener luaState:(lua_State*)luaState status:(CoronaNetworkStatus*)status
{
	self = [super init];
	if ( self )
	{
		fName = [name copy];
		fLuaState = luaState;
		fListener = listener;
		fStatus = status;
		fAddresses = [[NSMutableSet alloc] init];
	}
	return self;
}

-(void)dealloc
{
	[fName release];
	[fAddresses release];
	[super dealloc];
}

-(void)setListener:(CoronaLuaRef)listener
{
	if ( NULL != fListener )
	{
		CoronaLuaDeleteRef( fLuaState, fListener );
	}
	fListener = listener;
}

-(void)dispatchFields:(NetworkStatusFields)fields
{
	if ( NULL == fListener )
	{
		return;
	}

	lua_State *L = fLuaState;
	CoronaLuaNewEvent( L, kNetworkStatusEvent );

	lua_pushstring( L, [fName UTF8String] );
	lua_setfield( L, -2, "address" );

	pushField( L, "isReachable", fields.isReachable );
	pushField( L, "isConnectionRequired", fields.isConnectionRequired );
	pushField( L, "isConnectionOnDemand", fields.isConnectionOnDemand );
	pushField( L, "isInteractionRequired", fields.isInteractionRequired );
	pushField( L, "isReachableViaCellular", fields.isReachableViaCellular );
	pushField( L, "isReachableViaWiFi", fields.isReachableViaWiFi );

	CoronaLuaDispatchEvent( L, fListener, 0 );
}

@end

// ----------------------------------------------------------------------------

@interface CoronaNetworkStatus ()

-(void)host:(CoronaNetworkStatusHost*)host didAnswerWithFlags:(DNSServiceFlags)flags error:(DNSServiceErrorType)error address:(const struct sockaddr*)address;

@end

static void DNSSD_API lookupDidAnswer( DNSServiceRef lookup, DNSServiceFlags flags, uint32_t interfaceIndex, DNSServiceErrorType error, const char *hostName, const struct sockaddr *address, uint32_t ttl, void *context )
{
	CoronaNetworkStatusHost *host = (CoronaNetworkStatusHost*)context;
	[host->fStatus host:host didAnswerWithFlags:flags error:error address:address];
}

@implementation CoronaNetworkStatus
{
	dispatch_queue_t fQueue;
	dispatch_group_t fFirstPath;
	nw_path_monitor_t fMonitor;

	// Status queue only.
	NetworkPathFacts fPath;
	bool fHasPath;
	struct ifaddrs *fInterfaces;
	NSMutableArray *fWatchedHosts;

	// Main thread only.
	NSMutableDictionary *fHosts;
}

-(id)init
{
	self = [super init];
	if ( self )
	{
		fQueue = dispatch_queue_create( "network.status", DISPATCH_QUEUE_SERIAL );
		fFirstPath = dispatch_group_create();
		fWatchedHosts = [[NSMutableArray alloc] init];
		fHosts = [[NSMutableDictionary alloc] init];

		dispatch_group_enter( fFirstPath );
		fMonitor = nw_path_monitor_create();
		nw_path_monitor_set_queue( fMonitor, fQueue );
		nw_path_monitor_set_update_handler( fMonitor, ^( nw_path_t path ) { [self pathDidChange:path]; } );
		nw_path_monitor_start( fMonitor );
	}
	return self;
}

-(void)dealloc
{
	if ( fInterfaces )
	{
		freeifaddrs( fInterfaces );
	}
	[fWatchedHosts release];
	[fHosts release];
	dispatch_release( fFirstPath );
	dispatch_release( fQueue );
	[super dealloc];
}

-(void)getConnectionStatusIsConnected:(bool*)isConnected isMobile:(bool*)isMobile
{
	dispatch_group_wait( fFirstPath, dispatch_time( DISPATCH_TIME_NOW, kFirstPathTimeout ) );

	__block NetworkPathFacts path;
	dispatch_sync( fQueue, ^{ path = fPath; } );

	*isConnected = path.isSatisfied || path.isSatisfiable;
	*isMobile = false;
#if TARGET_OS_IPHONE
	*isMobile = path.usesCellular;
#endif
}

-(void)setListener:(CoronaLuaRef)listener forHost:(NSString*)host luaState:(lua_State*)luaState
{
	CoronaNetworkStatusHost *watched = [fHosts objectForKey:host];
	if ( nil != watched )
	{
		[watched setListener:listener];
		return;
	}

	lua_State *mainState = CoronaLuaGetCoronaThread( luaState );
	watched = [[[CoronaNetworkStatusHost alloc] initWithName:host listener:listener luaState:( mainState ? mainState : luaState ) status:self] autorelease];
	[fHosts setObject:watched forKey:host];
	dispatch_async( fQueue, ^{ [self startWatching:watched]; } );
}

-(void)removeListenerForHost:(NSString*)host
{
	CoronaNetworkStatusHost *watched = [fHosts objectForKey:host];
	if ( nil == watched )
	{
		return;
	}

	[watched setListener:NULL];
	dispatch_async( fQueue, ^{
		[self stopWatching:watched];
		[fWatchedHosts removeObjectIdenticalTo:watched];
	} );
	[fHosts removeObjectForKey:host];
}

-(void)invalidate
{
	for ( CoronaNetworkStatusHost *watched in [fHosts allValues] )
	{
		[watched setListener:NULL];
	}
	[fHosts removeAllObjects];

	dispatch_sync( fQueue, ^{
		nw_path_monitor_cancel( fMonitor );
		for ( CoronaNetworkStatusHost *watched in fWatchedHosts )
		{
			[self stopWatching:watched];
		}
		[fWatchedHosts removeAllObjects];
		if ( ! fHasPath )
		{
			fHasPath = true;
			dispatch_group_leave( fFirstPath );
		}
	} );

	nw_release( fMonitor );
	fMonitor = NULL;
}

// ----------------------------------------------------------------------------
// Status queue

-(void)pathDidChange:(nw_path_t)path
{
	nw_path_status_t status = nw_path_get_status( path );
	fPath.isSatisfied = ( nw_path_status_satisfied == status );
	fPath.isSatisfiable = ( nw_path_status_satisfiable == status );
	fPath.usesCellular = nw_path_uses_interface_type( path, nw_interface_type_cellular );
	fPath.hasIPv4 = nw_path_has_ipv4( path );
	fPath.hasIPv6 = nw_path_has_ipv6( path );

	if ( fInterfaces )
	{
		freeifaddrs( fInterfaces );
		fInterfaces = NULL;
	}
	getifaddrs( &fInterfaces );

	if ( ! fHasPath )
	{
		fHasPath = true;
		dispatch_group_leave( fFirstPath );
	}

	for ( CoronaNetworkStatusHost *watched in fWatchedHosts )
	{
		[self evaluateHost:watched];
	}
}

-(void)startWatching:(CoronaNetworkStatusHost*)watched
{
	[fWatchedHosts addObject:watched];

	const char *name = [watched->fName UTF8String];
	if ( '\0' == name[0] )
	{
		return;
	}

	dispatch_after( dispatch_time( DISPATCH_TIME_NOW, kFirstEventTimeout ), fQueue, ^{
		watched->fIsTimedOut = true;
		[self evaluateHost:watched];
	} );

	NSData *address = numericAddress( name );
	if ( nil != address )
	{
		[watched->fAddresses addObject:address];
		watched->fIsLookedUp = true;
		[self evaluateHost:watched];
		return;
	}

	[self startLookup:watched];
}

-(void)startLookup:(CoronaNetworkStatusHost*)watched
{
	DNSServiceProtocol protocols = kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6;
	DNSServiceErrorType error = DNSServiceGetAddrInfo( &watched->fLookup, kDNSServiceFlagsReturnIntermediates, 0, protocols, [watched->fName UTF8String], lookupDidAnswer, watched );
	if ( kDNSServiceErr_NoError == error )
	{
		error = DNSServiceSetDispatchQueue( watched->fLookup, fQueue );
	}
	if ( kDNSServiceErr_NoError != error )
	{
		if ( NULL != watched->fLookup )
		{
			DNSServiceRefDeallocate( watched->fLookup );
			watched->fLookup = NULL;
		}
		watched->fIsLookedUp = true;
		[self evaluateHost:watched];
	}
}

-(void)stopWatching:(CoronaNetworkStatusHost*)watched
{
	watched->fIsRemoved = true;
	if ( NULL != watched->fLookup )
	{
		DNSServiceRefDeallocate( watched->fLookup );
		watched->fLookup = NULL;
	}
}

-(void)host:(CoronaNetworkStatusHost*)watched didAnswerWithFlags:(DNSServiceFlags)flags error:(DNSServiceErrorType)error address:(const struct sockaddr*)address
{
	if ( kDNSServiceErr_ServiceNotRunning == error )
	{
		DNSServiceRefDeallocate( watched->fLookup );
		watched->fLookup = NULL;
		[self startLookup:watched];
		return;
	}

	if ( NULL == address )
	{
		watched->fHasIPv4Answer = true;
		watched->fHasIPv6Answer = true;
	}
	else
	{
		watched->fHasIPv4Answer |= ( AF_INET == address->sa_family );
		watched->fHasIPv6Answer |= ( AF_INET6 == address->sa_family );
		if ( kDNSServiceErr_NoError == error )
		{
			NSData *data = [NSData dataWithBytes:address length:address->sa_len];
			if ( flags & kDNSServiceFlagsAdd )
			{
				[watched->fAddresses addObject:data];
			}
			else
			{
				[watched->fAddresses removeObject:data];
			}
		}
	}

	if ( flags & kDNSServiceFlagsMoreComing )
	{
		return;
	}
	watched->fIsLookedUp |= ( watched->fHasIPv4Answer && watched->fHasIPv6Answer );
	[self evaluateHost:watched];
}

-(NetworkHostFacts)factsForHost:(CoronaNetworkStatusHost*)watched
{
	NetworkHostFacts facts = { false, false, false };
	for ( NSData *data in watched->fAddresses )
	{
		const struct sockaddr *address = (const struct sockaddr*)[data bytes];
		facts.hasIPv4 |= ( AF_INET == address->sa_family );
		facts.hasIPv6 |= ( AF_INET6 == address->sa_family && ! IN6_IS_ADDR_LINKLOCAL( &( (const struct sockaddr_in6*)address )->sin6_addr ) );
		for ( const struct ifaddrs *interface = fInterfaces; interface && ! facts.isLocal; interface = interface->ifa_next )
		{
			facts.isLocal = isOnInterfaceNetwork( address, interface );
		}
	}
	return facts;
}

// The first event waits for the name's answer (or the timeout); later ones only come when a field changes.
-(void)evaluateHost:(CoronaNetworkStatusHost*)watched
{
	bool isReady = watched->fHasReported || watched->fIsTimedOut || ( watched->fIsLookedUp && fHasPath );
	if ( watched->fIsRemoved || ! isReady )
	{
		return;
	}

	NetworkStatusFields fields = NetworkStatusFieldsFor( fPath, [self factsForHost:watched] );
	if ( watched->fHasReported && 0 == memcmp( &fields, &watched->fLastFields, sizeof( fields ) ) )
	{
		return;
	}

	watched->fHasReported = true;
	watched->fLastFields = fields;
	performOnMainThread( ^{ [watched dispatchFields:fields]; } );
}

@end

// ----------------------------------------------------------------------------
