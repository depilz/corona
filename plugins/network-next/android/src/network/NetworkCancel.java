//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////
package network;

/**
 * Implements the network cancel() function in Lua.
 */
public class NetworkCancel implements com.naef.jnlua.NamedJavaFunction 
{
	private LuaLoader fLoader;

	public NetworkCancel(LuaLoader loader)
	{
		this.fLoader = loader;
	}

	/**
	 * Gets the name of the Lua function as it would appear in the Lua script.
	 * @return Returns the name of the custom Lua function.
	 */
	@Override
	public String getName() 
	{
		return "cancel";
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
	public int invoke(com.naef.jnlua.LuaState luaState) 
	{
		int nPushed = 0;

		NetworkRequest networkRequest = fLoader.getNetworkRequest( luaState );
		if ( ! luaState.isNoneOrNil( 1 ) && null != networkRequest && networkRequest.cancel( luaState, 1 ) )
		{
			NetworkRequest.debug("Cancelling request");

			luaState.pushBoolean(true);
			nPushed++;
		}
		else
		{
			NetworkRequest.paramValidationFailure( luaState, "network.cancel() expects a requestId returned from a call to network.request()" );
		}

		return nPushed;
	}
}
