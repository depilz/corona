//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.Choreographer;
import android.view.Surface;

import com.ansca.corona.graphics.opengl.GLSurfaceView;

import java.util.Arrays;

class VsyncFrameTimer implements Choreographer.FrameCallback {
	static final int HIGH_FRAME_RATE = 120;

	private static final long HIGH_RATE_PERIOD_NANOS = 1000000000L / HIGH_FRAME_RATE;
	private static final long MAX_HIGH_RATE_VSYNC_DELTA_NANOS = 40000000;
	private static final int VSYNC_SAMPLE_COUNT = 15;
	private static final double MAX_LOCK_ERROR = 0.05;
	private static final double MAX_LOCKED_ERROR = 0.08;
	private static final int HIGH_RATE_REQUEST_COUNT = 3;

	private final Handler myMainHandler;
	private final Runnable myFrameRequest;
	private final Runnable myPacedFrameRequest;
	private final Runnable myClearFrameRate;
	private final RequestLeadEstimator myRequestLead = new RequestLeadEstimator();
	private final PresentationSlots mySlots = new PresentationSlots();
	private final VsyncTimelines myTimelines;
	private final String myPresentationPath;
	private final boolean myCanStampPresentation = Build.VERSION.SDK_INT >= 18;

	private volatile GLSurfaceView myGLView;
	private volatile int myGeneration;
	private volatile boolean myIsRunning;
	private volatile long myContentPeriodNanos;
	private volatile boolean myMayStampPresentation;

	private int myArmedGeneration = -1;
	private long myLastFrameNanos;
	private long myLastFireNanos;
	private long myDueNanos;
	private boolean myIsLockedToVsync;
	private long myLockedVsyncsPerFrame;
	private final long[] myVsyncDeltas = new long[VSYNC_SAMPLE_COUNT];
	private final long[] mySortedVsyncDeltas = new long[VSYNC_SAMPLE_COUNT];
	private int myVsyncDeltaCount;
	private int myNextVsyncDeltaIndex;
	private final long[] myRequestNanos = new long[HIGH_RATE_REQUEST_COUNT];
	private int myNextRequestIndex;
	private long myLastSwapEndNanos;
	private boolean myHasLoggedArm;
	private boolean myHasLoggedPresentationPath;
	private long myRequestPresentationNanos;
	private boolean myUsesTimelines;
	private boolean myHasTriedFrameRate;
	private boolean myHasLoggedFrameRateFailure;
	private Surface myFrameRateSurface;

	VsyncFrameTimer(Handler mainHandler, Runnable frameRequest) {
		myMainHandler = mainHandler;
		myFrameRequest = frameRequest;
		myPacedFrameRequest = new Runnable() {
			@Override
			public void run() {
				setPresentationTimeNanos(myRequestPresentationNanos);
				myFrameRequest.run();
			}
		};
		myClearFrameRate = new Runnable() {
			@Override
			public void run() {
				clearFrameRate();
			}
		};
		myTimelines = (Build.VERSION.SDK_INT >= 33) ? new VsyncTimelines(this) : null;
		if (Build.VERSION.SDK_INT >= 33) {
			myPresentationPath = "Presentation timestamps from frame timelines";
		} else {
			myPresentationPath = "Presentation timestamps from the vsync grid";
		}
	}

	static boolean isHighRateInterval(int milliseconds) {
		return milliseconds <= 12;
	}

	boolean isRunning() {
		return myIsRunning;
	}

	void setGLView(GLSurfaceView glView) {
		myGLView = glView;
	}

	/** Frames get presentation timestamps only when mayStampPresentation is set, that is, with android.vsyncPacing on. */
	synchronized void start(int milliseconds, boolean mayStampPresentation) {
		myContentPeriodNanos = contentPeriodNanos(milliseconds);
		myMayStampPresentation = mayStampPresentation;
		if (myIsRunning) {
			return;
		}
		myIsRunning = true;
		final int generation = myGeneration;
		myMainHandler.post(new Runnable() {
			@Override
			public void run() {
				arm(generation);
			}
		});
	}

	synchronized void stop() {
		if (!myIsRunning) {
			return;
		}
		myIsRunning = false;
		myGeneration++;
		setSwapEndTimestamps(false);
		setPresentationTimeNanos(0);
		myMainHandler.removeCallbacks(myPacedFrameRequest);
		myMainHandler.post(myClearFrameRate);
		if (Looper.myLooper() == Looper.getMainLooper()) {
			removeVsyncCallbacks();
		}
	}

	@Override
	public void doFrame(long frameTimeNanos) {
		if (myArmedGeneration != myGeneration) {
			return;
		}
		updateCallbackKind();
		postVsyncCallback();
		updateVsyncPeriod(frameTimeNanos);
		sampleRequestToSwapEnd();
		long vsyncPeriod = medianVsyncPeriodNanos();
		if (isFrameDue(frameTimeNanos, vsyncPeriod)) {
			long requestNanos = frameTimeNanos + vsyncPeriod - myRequestLead.leadNanos(vsyncPeriod);
			recordRequest(requestNanos);
			myRequestPresentationNanos = presentationNanos(frameTimeNanos, requestNanos, vsyncPeriod);
			// Only once the GL thread has stamped a frame, so a phone without the extension never asks for a rate.
			if (myRequestPresentationNanos != 0 && !myHasTriedFrameRate && presentationTimeSupport() == GLSurfaceView.PRESENTATION_TIME_ON) {
				requestFrameRate(vsyncPeriod);
			}
			myMainHandler.postAtTime(myPacedFrameRequest, (requestNanos + 999999) / 1000000);
		}
	}

	private synchronized void arm(int generation) {
		if (generation != myGeneration) {
			return;
		}
		myArmedGeneration = generation;
		myLastFrameNanos = 0;
		myLastFireNanos = 0;
		myDueNanos = 0;
		myIsLockedToVsync = false;
		myLockedVsyncsPerFrame = 0;
		mySlots.reset();
		myHasLoggedPresentationPath = false;
		myHasTriedFrameRate = false;
		myVsyncDeltaCount = 0;
		myNextVsyncDeltaIndex = 0;
		myRequestLead.reset();
		Arrays.fill(myRequestNanos, 0);
		myNextRequestIndex = 0;
		myLastSwapEndNanos = lastSwapEndNanos();
		setSwapEndTimestamps(true);
		myMainHandler.removeCallbacks(myPacedFrameRequest);
		removeVsyncCallbacks();
		if (myUsesTimelines) {
			myUsesTimelines = false;
			Log.i("Corona", "Presentation timestamps: to FrameCallback, re-armed");
		}
		postVsyncCallback();
		if (!myHasLoggedArm) {
			myHasLoggedArm = true;
			Log.i("Corona", "Frames paced by display vsync");
		}
	}

	// Only one callback kind is ever posted, so a vsync never runs doFrame twice.
	private void postVsyncCallback() {
		if (myUsesTimelines) {
			myTimelines.post();
		} else {
			Choreographer.getInstance().postFrameCallback(this);
		}
	}

	private void removeVsyncCallbacks() {
		Choreographer.getInstance().removeFrameCallback(this);
		if (myTimelines != null) {
			myTimelines.remove();
		}
	}

	private void updateCallbackKind() {
		if (myTimelines == null) {
			return;
		}
		String offReason = stampingOffReason();
		boolean usesTimelines = (offReason == null);
		if (usesTimelines == myUsesTimelines) {
			return;
		}
		myUsesTimelines = usesTimelines;
		removeVsyncCallbacks();
		Log.i("Corona", usesTimelines ? "Presentation timestamps: to VsyncCallback, stamping" : "Presentation timestamps: to FrameCallback, " + offReason);
	}

	private String stampingOffReason() {
		if (!myMayStampPresentation) {
			return "android.vsyncPacing off";
		}
		if (!myCanStampPresentation) {
			return "API level below 18";
		}
		if (myRequestLead.windowMaxNanos() == 0) {
			return "warming up";
		}
		if (myLockedVsyncsPerFrame < 2) {
			return "not locked at 2 or more vsyncs per frame";
		}
		if (presentationTimeSupport() == GLSurfaceView.PRESENTATION_TIME_OFF) {
			return "no EGL_ANDROID_presentation_time";
		}
		return null;
	}

	private long presentationNanos(long frameTimeNanos, long requestNanos, long vsyncPeriod) {
		long coverNanos = myRequestLead.windowMaxNanos();
		if (coverNanos == 0) {
			return 0;
		}
		String offReason = stampingOffReason();
		if (offReason != null) {
			logPresentationPath("Presentation timestamps off: ", offReason);
			return 0;
		}
		if (presentationTimeSupport() == GLSurfaceView.PRESENTATION_TIME_ON) {
			logPresentationPath(myPresentationPath, "");
		}
		long readyNanos = requestNanos + coverNanos;
		if (myTimelines != null) {
			myTimelines.loadInto(mySlots);
		} else {
			mySlots.addGrid(frameTimeNanos, vsyncPeriod, readyNanos);
		}
		return mySlots.stampNanos(readyNanos, myLockedVsyncsPerFrame, vsyncPeriod);
	}

	private void logPresentationPath(String message, String reason) {
		if (!myHasLoggedPresentationPath) {
			myHasLoggedPresentationPath = true;
			Log.i("Corona", message + reason);
		}
	}

	private void requestFrameRate(long vsyncPeriod) {
		myHasTriedFrameRate = true;
		GLSurfaceView glView = myGLView;
		// At fps 120 the GL view already asks for 120 Hz, and clearing a request here would drop that one.
		if (Build.VERSION.SDK_INT < 30 || glView == null || myContentPeriodNanos == HIGH_RATE_PERIOD_NANOS) {
			return;
		}
		Surface surface = glView.getHolder().getSurface();
		if (SurfaceFrameRate.set(surface, Math.round(1e9 / vsyncPeriod))) {
			myFrameRateSurface = surface;
		} else {
			logFrameRateFailure();
		}
	}

	private void clearFrameRate() {
		Surface surface = myFrameRateSurface;
		myFrameRateSurface = null;
		if (surface != null && !SurfaceFrameRate.set(surface, 0)) {
			logFrameRateFailure();
		}
	}

	private void logFrameRateFailure() {
		if (!myHasLoggedFrameRateFailure) {
			myHasLoggedFrameRateFailure = true;
			Log.i("Corona", "Presentation timestamps frame rate request failed");
		}
	}

	private int presentationTimeSupport() {
		GLSurfaceView glView = myGLView;
		return (glView != null) ? glView.getPresentationTimeSupport() : GLSurfaceView.PRESENTATION_TIME_UNKNOWN;
	}

	private void setPresentationTimeNanos(long presentationNanos) {
		GLSurfaceView glView = myGLView;
		if (glView != null) {
			glView.setPresentationTimeNanos(presentationNanos);
		}
	}

	private void setSwapEndTimestamps(boolean enabled) {
		GLSurfaceView glView = myGLView;
		if (glView != null) {
			glView.setSwapEndTimestamps(enabled);
		}
	}

	private long lastSwapEndNanos() {
		GLSurfaceView glView = myGLView;
		return (glView != null) ? glView.getLastSwapEndNanos() : 0;
	}

	private void sampleRequestToSwapEnd() {
		long swapEndNanos = lastSwapEndNanos();
		if (swapEndNanos == myLastSwapEndNanos) {
			return;
		}
		myLastSwapEndNanos = swapEndNanos;
		int requestIndex = latestRequestBefore(swapEndNanos);
		if (requestIndex < 0) {
			return;
		}
		long requestToSwapEnd = swapEndNanos - myRequestNanos[requestIndex];
		if (requestToSwapEnd > myContentPeriodNanos) {
			return;
		}
		myRequestNanos[requestIndex] = 0;
		myRequestLead.addSample(requestToSwapEnd);
	}

	private void recordRequest(long requestNanos) {
		int count = requestCount();
		int index = myNextRequestIndex % count;
		myRequestNanos[index] = requestNanos;
		myNextRequestIndex = (index + 1) % count;
	}

	private int latestRequestBefore(long nanos) {
		int latest = -1;
		for (int i = 0, count = requestCount(); i < count; i++) {
			long requestNanos = myRequestNanos[i];
			if (requestNanos != 0 && requestNanos < nanos && (latest < 0 || requestNanos > myRequestNanos[latest])) {
				latest = i;
			}
		}
		return latest;
	}

	private int requestCount() {
		// A deeper ring at 30 and 60 fps would also change the lead those rates were accepted with.
		return (myContentPeriodNanos == HIGH_RATE_PERIOD_NANOS) ? HIGH_RATE_REQUEST_COUNT : 1;
	}

	private void updateVsyncPeriod(long frameTimeNanos) {
		long delta = frameTimeNanos - myLastFrameNanos;
		if (myLastFrameNanos != 0 && delta > 0 && delta <= maxVsyncDeltaNanos()) {
			myVsyncDeltas[myNextVsyncDeltaIndex] = delta;
			myNextVsyncDeltaIndex = (myNextVsyncDeltaIndex + 1) % VSYNC_SAMPLE_COUNT;
			myVsyncDeltaCount = Math.min(myVsyncDeltaCount + 1, VSYNC_SAMPLE_COUNT);
		}
		myLastFrameNanos = frameTimeNanos;
	}

	private long maxVsyncDeltaNanos() {
		long contentPeriod = myContentPeriodNanos;
		// Most panels have vsyncs longer than this content period, and they must still be measured.
		return (contentPeriod == HIGH_RATE_PERIOD_NANOS) ? MAX_HIGH_RATE_VSYNC_DELTA_NANOS : contentPeriod;
	}

	private long medianVsyncPeriodNanos() {
		if (myVsyncDeltaCount == 0) {
			return 0;
		}
		System.arraycopy(myVsyncDeltas, 0, mySortedVsyncDeltas, 0, myVsyncDeltaCount);
		Arrays.sort(mySortedVsyncDeltas, 0, myVsyncDeltaCount);
		return mySortedVsyncDeltas[myVsyncDeltaCount / 2];
	}

	private boolean isFrameDue(long frameTimeNanos, long vsyncPeriod) {
		long contentPeriod = myContentPeriodNanos;
		if (myLastFireNanos == 0 || vsyncPeriod == 0) {
			markFired(frameTimeNanos, frameTimeNanos + contentPeriod);
			return true;
		}

		long vsyncsPerFrame = Math.max(1, Math.round((double)contentPeriod / vsyncPeriod + 0.05));
		double lockError = Math.abs(vsyncsPerFrame * vsyncPeriod - contentPeriod) / (double)contentPeriod;
		myIsLockedToVsync = lockError <= (myIsLockedToVsync ? MAX_LOCKED_ERROR : MAX_LOCK_ERROR);
		myLockedVsyncsPerFrame = myIsLockedToVsync ? vsyncsPerFrame : 0;
		if (myLockedVsyncsPerFrame < 2) {
			mySlots.reset();
		}
		if (myIsLockedToVsync) {
			long elapsedVsyncs = Math.round((double)(frameTimeNanos - myLastFireNanos) / vsyncPeriod);
			if (elapsedVsyncs < vsyncsPerFrame) {
				return false;
			}
			markFired(frameTimeNanos, frameTimeNanos + contentPeriod);
			return true;
		}

		if (frameTimeNanos - myDueNanos > contentPeriod) {
			myDueNanos = frameTimeNanos;
		}
		// Half a vsync of tolerance, so jitter in the vsync timestamps neither skips nor doubles a frame.
		if (frameTimeNanos < myDueNanos - vsyncPeriod / 2) {
			return false;
		}
		markFired(frameTimeNanos, myDueNanos + contentPeriod);
		return true;
	}

	private void markFired(long frameTimeNanos, long nextDueNanos) {
		myLastFireNanos = frameTimeNanos;
		myDueNanos = nextDueNanos;
	}

	private static long contentPeriodNanos(int milliseconds) {
		int fps;
		if (isHighRateInterval(milliseconds)) {
			fps = HIGH_FRAME_RATE;
		} else if (milliseconds <= 20) {
			fps = 60;
		} else if (milliseconds <= 40) {
			fps = 30;
		} else {
			fps = Math.max(1, Math.round(1000f / milliseconds));
		}
		return 1000000000L / fps;
	}
}
