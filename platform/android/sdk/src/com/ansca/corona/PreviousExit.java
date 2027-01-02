//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

import android.content.Context;
import android.os.Build;
import android.util.Log;

import com.naef.jnlua.LuaState;

import java.util.Hashtable;

/** Tells Lua how the app's previous process ended, and marks the endings the engine causes itself. Needs Android 11. */
final class PreviousExit {
	private static final int MAX_TRACE_BYTES = 1024 * 1024;

	/** Tells the engine's own state summaries from those of the app and its libraries. */
	private static final String TAG_PREFIX = "solar2d:";

	/** Set while this process carries a mark. */
	private static boolean sIsTagged;

	private PreviousExit() {}

	/** Pushes a table with the record of the app's previous process. Returns 0 and pushes nothing before Android 11. */
	static int push(LuaState luaState, Context context) {
		if (Build.VERSION.SDK_INT < 30) {
			return 0;
		}
		Hashtable<Object, Object> fields;
		try {
			fields = ApiLevel30.readFields(context);
		}
		catch (Throwable ex) {
			Log.e("Corona", "Failed to read how the app ended the last time: " + ex);
			fields = new Hashtable<Object, Object>();
			fields.put("status", "failed");
		}
		CoronaLua.pushHashtable(luaState, fields);
		return 1;
	}

	/** Pushes the bytes of that process' trace, cut at MAX_TRACE_BYTES. Returns 0 and pushes nothing when there is none. */
	static int pushTrace(LuaState luaState, Context context) {
		if (Build.VERSION.SDK_INT < 30) {
			return 0;
		}
		byte[] trace = null;
		try {
			trace = ApiLevel30.readTrace(context);
		}
		catch (Throwable ex) {
			Log.e("Corona", "Failed to read the trace of how the app ended the last time: " + ex);
		}
		if (trace == null) {
			return 0;
		}
		luaState.pushString(trace);
		return 1;
	}

	/** Leaves a word for this process' own record. To be called right before the engine ends the app; never throws. */
	static synchronized void tag(Context context, String word) {
		if (Build.VERSION.SDK_INT < 30 || context == null) {
			return;
		}
		try {
			ApiLevel30.writeSummary(context, TAG_PREFIX + word);
			sIsTagged = true;
		}
		catch (Throwable ex) {
			Log.e("Corona", "Failed to mark the app's ending as " + word + ": " + ex);
		}
	}

	/** Takes the mark away. To be called when a new runtime starts in a process that outlived the ending it was marked for. */
	static synchronized void untag(Context context) {
		if (!sIsTagged) {
			return;
		}
		try {
			ApiLevel30.writeSummary(context, null);
			sIsTagged = false;
		}
		catch (Throwable ex) {
			Log.e("Corona", "Failed to take away the mark of the app's ending: " + ex);
		}
	}

	/** The calls of Android 11 (API Level 30): to be used only behind a check of SDK_INT. */
	private static class ApiLevel30 {
		/** Lua's names for the ApplicationExitInfo.REASON_* numbers, which are the indexes. */
		private static final String[] REASONS = {
			"unknown", "exitSelf", "signaled", "lowMemory", "crash", "crashNative", "anr", "initializationFailure",
			"permissionChange", "excessiveResourceUsage", "userRequested", "userStopped", "dependencyDied", "other",
			"freezer", "packageStateChange", "packageUpdated"
		};

		private ApiLevel30() {}

		static Hashtable<Object, Object> readFields(Context context) {
			Hashtable<Object, Object> fields = new Hashtable<Object, Object>();
			android.app.ApplicationExitInfo record = findRecord(context);
			if (record == null) {
				fields.put("status", "none");
				return fields;
			}

			int reason = record.getReason();
			fields.put("status", "available");
			fields.put("reason", (reason >= 0 && reason < REASONS.length) ? REASONS[reason] : "unknown");
			fields.put("code", reason);
			fields.put("exitStatus", record.getStatus());
			fields.put("time", (double)(record.getTimestamp() / 1000));
			fields.put("importance", getImportanceName(record.getImportance()));
			String description = record.getDescription();
			if (description != null && !description.isEmpty()) {
				fields.put("description", description);
			}
			if (record.getPss() > 0) {
				fields.put("pss", (double)record.getPss());
			}
			if (record.getRss() > 0) {
				fields.put("rss", (double)record.getRss());
			}
			byte[] summary = record.getProcessStateSummary();
			String tag = (summary != null) ? new String(summary, java.nio.charset.StandardCharsets.US_ASCII) : "";
			if (tag.startsWith(TAG_PREFIX)) {
				fields.put("engineTag", tag.substring(TAG_PREFIX.length()));
			}
			return fields;
		}

		static byte[] readTrace(Context context) throws java.io.IOException {
			android.app.ApplicationExitInfo record = findRecord(context);
			if (record == null) {
				return null;
			}
			try (java.io.InputStream stream = record.getTraceInputStream()) {
				if (stream == null) {
					return null;
				}
				byte[] buffer = new byte[MAX_TRACE_BYTES];
				int length = 0;
				int count;
				while (length < buffer.length && (count = stream.read(buffer, length, buffer.length - length)) > 0) {
					length += count;
				}
				return java.util.Arrays.copyOf(buffer, length);
			}
		}

		static void writeSummary(Context context, String summary) {
			getActivityManager(context).setProcessStateSummary(
					(summary != null) ? summary.getBytes(java.nio.charset.StandardCharsets.US_ASCII) : null);
		}

		/** Returns the newest record of the app's main process, or null. Android lists the newest first. */
		private static android.app.ApplicationExitInfo findRecord(Context context) {
			String processName = context.getApplicationInfo().processName;
			for (android.app.ApplicationExitInfo record
					: getActivityManager(context).getHistoricalProcessExitReasons(null, 0, 0)) {
				if (processName.equals(record.getProcessName())) {
					return record;
				}
			}
			return null;
		}

		private static android.app.ActivityManager getActivityManager(Context context) {
			return (android.app.ActivityManager)context.getSystemService(Context.ACTIVITY_SERVICE);
		}

		private static String getImportanceName(int importance) {
			switch (importance) {
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND:
					return "foreground";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE:
					return "foregroundService";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE:
					return "visible";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_PERCEPTIBLE:
					return "perceptible";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_SERVICE:
					return "service";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_TOP_SLEEPING:
					return "topSleeping";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_CANT_SAVE_STATE:
					return "cantSaveState";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_CACHED:
					return "cached";
				case android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_GONE:
					return "gone";
				default:
					return "unknown";
			}
		}
	}
}
