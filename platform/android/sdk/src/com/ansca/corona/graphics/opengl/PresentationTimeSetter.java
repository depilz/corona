//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona.graphics.opengl;

import android.opengl.EGL14;
import android.opengl.EGLDisplay;
import android.opengl.EGLExt;
import android.opengl.EGLSurface;

/** Sets EGL_ANDROID_presentation_time on the GL thread's current window surface. API 18+, GL thread only. */
class PresentationTimeSetter {
	private static final String EXTENSION = "EGL_ANDROID_presentation_time";
	private static final long MAX_AHEAD_NANOS = 100000000L;
	private static final int MAX_FAILED_CALLS = 3;
	// NATIVE_WINDOW_TIMESTAMP_AUTO: the surface timestamps the next buffer itself when it is queued.
	private static final long AUTO_TIMESTAMP = Long.MIN_VALUE;

	private EGLDisplay myDisplay;
	private EGLSurface mySurface;
	private int mySupport = GLSurfaceView.PRESENTATION_TIME_UNKNOWN;
	private boolean myHasExplicitTimestamp;
	private int myFailedCalls;

	void onSurfaceCreated() {
		myDisplay = null;
		mySurface = null;
		mySupport = GLSurfaceView.PRESENTATION_TIME_UNKNOWN;
		myFailedCalls = 0;
	}

	/** Stamps the next swap with presentationNanos, or puts the surface back on auto when it has none; returns the surface's support state. */
	int stamp(long presentationNanos) {
		long nowNanos = System.nanoTime();
		boolean hasValue = (presentationNanos != 0) && (presentationNanos - nowNanos <= MAX_AHEAD_NANOS);
		// The timestamp is sticky on the surface, so an unpaced frame after a stamped one must not inherit it.
		if (!hasValue && !myHasExplicitTimestamp) {
			return mySupport;
		}
		if (mySupport == GLSurfaceView.PRESENTATION_TIME_UNKNOWN) {
			mySupport = checkSupport();
		}
		if (mySupport != GLSurfaceView.PRESENTATION_TIME_ON) {
			return mySupport;
		}
		if (EGLExt.eglPresentationTimeANDROID(myDisplay, mySurface, hasValue ? presentationNanos : AUTO_TIMESTAMP)) {
			myHasExplicitTimestamp = hasValue;
			myFailedCalls = 0;
		} else if (++myFailedCalls >= MAX_FAILED_CALLS) {
			mySupport = GLSurfaceView.PRESENTATION_TIME_OFF;
		}
		return mySupport;
	}

	private int checkSupport() {
		myDisplay = EGL14.eglGetCurrentDisplay();
		mySurface = EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW);
		String extensions = EGL14.eglQueryString(myDisplay, EGL14.EGL_EXTENSIONS);
		boolean isSupported = (extensions != null) && extensions.contains(EXTENSION);
		return isSupported ? GLSurfaceView.PRESENTATION_TIME_ON : GLSurfaceView.PRESENTATION_TIME_OFF;
	}
}
