//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona.graphics;


/** Reads Android's "high contrast text" accessibility setting, which can change while the application runs. */
class HighContrastText {
	/** The value kept current by the Android 16 listener. Null if there is no listener or its first value is not known yet. */
	private static final java.util.concurrent.atomic.AtomicReference<Boolean> sListenedValue =
						new java.util.concurrent.atomic.AtomicReference<Boolean>();

	private static boolean sHasTriedToListen = false;
	private static boolean sHasLookedUpMethod = false;
	private static java.lang.reflect.Method sMethod = null;
	private static boolean sHasLoggedError = false;

	static synchronized boolean isEnabled(android.content.Context context) {
		try {
			android.content.Context applicationContext = context.getApplicationContext();
			if (applicationContext != null) {
				context = applicationContext;
			}
			android.view.accessibility.AccessibilityManager manager = (android.view.accessibility.AccessibilityManager)
					context.getSystemService(android.content.Context.ACCESSIBILITY_SERVICE);
			if (manager == null) {
				throw new IllegalStateException("There is no accessibility manager");
			}

			if (android.os.Build.VERSION.SDK_INT >= 36 && !sHasTriedToListen) {
				sHasTriedToListen = true;
				try {
					Api36.startListening(manager);
				}
				catch (Throwable ex) { }
			}

			Boolean value = sListenedValue.get();
			if (value == null) {
				value = invokeMethod(manager);
			}
			if (value == null) {
				value = android.provider.Settings.Secure.getInt(context.getContentResolver(), "high_text_contrast_enabled", 0) != 0;
			}
			return value;
		}
		catch (Throwable ex) {
			if (!sHasLoggedError) {
				sHasLoggedError = true;
				android.util.Log.e("Corona", "Error while determining high contrast text accessibility setting: " + ex);
			}
			return false;
		}
	}

	/** Reads the setting through the manager's method, hidden before Android 16. Returns null if that is not possible. */
	private static Boolean invokeMethod(android.view.accessibility.AccessibilityManager manager) {
		if (!sHasLookedUpMethod) {
			sHasLookedUpMethod = true;
			for (String name : new String[] { "isHighContrastTextEnabled", "isHighTextContrastEnabled" }) {
				try {
					sMethod = manager.getClass().getMethod(name);
					break;
				}
				catch (Throwable ex) { }
			}
		}
		if (sMethod == null) {
			return null;
		}
		try {
			return (Boolean)sMethod.invoke(manager);
		}
		catch (Throwable ex) {
			return null;
		}
	}

	/** Everything that references Android 16 types lives here, so older devices never load them. */
	private static class Api36 {
		// Android can call this while it holds its own lock, so it must not wait for the lock of isEnabled().
		private static final android.view.accessibility.AccessibilityManager.HighContrastTextStateChangeListener sListener =
				(boolean isEnabled) -> sListenedValue.set(isEnabled);

		static void startListening(android.view.accessibility.AccessibilityManager manager) {
			manager.addHighContrastTextStateChangeListener((Runnable command) -> command.run(), sListener);
			// Does not replace a value the listener has already received, which is newer.
			sListenedValue.compareAndSet(null, manager.isHighContrastTextEnabled());
		}
	}
}
