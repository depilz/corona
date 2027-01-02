//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona.events;


/** Applies a change of Android audio focus to the audio.* sounds and raises the Lua "audioFocus" event. */
public class AudioFocusTask implements com.ansca.corona.CoronaRuntimeTask {
	/** Actions applied to the audio.* sounds. Native code uses the same numbering. */
	public static final int ACTION_PAUSE = 1;
	public static final int ACTION_DUCK = 2;
	public static final int ACTION_RESUME = 3;

	/** The unique name of this event. */
	public static final String NAME = "audioFocus";

	private final int fAction;
	private final boolean fIsTransient;
	private final boolean fCanDuck;


	/**
	 * Creates a new audio focus change to be applied on the Corona runtime thread.
	 * @param action One of the ACTION_* values. ACTION_RESUME reports a gain, the others a loss.
	 * @param isTransient True when the loss is expected to end. False on a gain.
	 * @param canDuck True when the loss allows playing at a lower volume. False on a gain.
	 */
	public AudioFocusTask(int action, boolean isTransient, boolean canDuck) {
		fAction = action;
		fIsTransient = isTransient;
		fCanDuck = canDuck;
	}

	/** Pauses, ducks or resumes the audio.* sounds, then sends the event to Lua. */
	@Override
	public void executeUsing(com.ansca.corona.CoronaRuntime runtime) {
		com.ansca.corona.JavaToNativeShim.audioFocusChanged(runtime, fAction);

		// Fetch the Corona runtime's Lua state.
		com.naef.jnlua.LuaState luaState = null;
		if (runtime != null) {
			luaState = runtime.getLuaState();
		}
		if (luaState == null) {
			return;
		}

		// Push this event's information to a new Lua table.
		luaState.newTable();
		int luaTableStackIndex = luaState.getTop();
		luaState.pushString(NAME);
		luaState.setField(luaTableStackIndex, "name");
		luaState.pushString((fAction == ACTION_RESUME) ? "gained" : "lost");
		luaState.setField(luaTableStackIndex, "phase");
		luaState.pushBoolean(fIsTransient);
		luaState.setField(luaTableStackIndex, "isTransient");
		luaState.pushBoolean(fCanDuck);
		luaState.setField(luaTableStackIndex, "canDuck");
		luaState.pushString(getActionName());
		luaState.setField(luaTableStackIndex, "action");

		// Dispatch the event at the top of the Lua stack.
		com.ansca.corona.JavaToNativeShim.dispatchEventInLua(runtime);

		// Pop the event from the Lua stack.
		luaState.pop(1);
	}

	private String getActionName() {
		switch (fAction) {
			case ACTION_DUCK: return "ducked";
			case ACTION_RESUME: return "resumed";
			default: return "paused";
		}
	}
}
