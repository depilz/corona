//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#import <Foundation/Foundation.h>

#import "CoronaLua.h"

// ----------------------------------------------------------------------------

// What the system's path says about the network as a whole.
struct NetworkPathFacts
{
	bool isSatisfied;
	bool isSatisfiable;
	bool usesCellular;
	bool hasIPv4;
	bool hasIPv6;
};

// What is known about one host: its addresses' families, and whether one of them is this device or on a connected network.
struct NetworkHostFacts
{
	bool hasIPv4;
	bool hasIPv6;
	bool isLocal;
};

// The fields of a "networkStatus" event.
struct NetworkStatusFields
{
	bool isReachable;
	bool isConnectionRequired;
	bool isConnectionOnDemand;
	bool isInteractionRequired;
	bool isReachableViaCellular;
	bool isReachableViaWiFi;
};

NetworkStatusFields NetworkStatusFieldsFor( NetworkPathFacts path, NetworkHostFacts host );

// ----------------------------------------------------------------------------

extern const char kNetworkStatusEvent[];

// Watches the system's network path for network.getConnectionStatus() and the per-host listeners of network.setStatusListener().
@interface CoronaNetworkStatus : NSObject

-(void)getConnectionStatusIsConnected:(bool*)isConnected isMobile:(bool*)isMobile;

-(void)setListener:(CoronaLuaRef)listener forHost:(NSString*)host luaState:(lua_State*)luaState;
-(void)removeListenerForHost:(NSString*)host;

-(void)invalidate;

@end
