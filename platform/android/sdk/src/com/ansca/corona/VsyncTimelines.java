//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

import android.view.Choreographer;

/** Drives a frame callback from Choreographer vsync callbacks and exposes their frame timelines. API 33+. */
class VsyncTimelines {
	private final Choreographer.FrameCallback myFrameCallback;
	private final Choreographer.VsyncCallback myVsyncCallback;
	private Choreographer.FrameData myFrameData;

	VsyncTimelines(Choreographer.FrameCallback frameCallback) {
		myFrameCallback = frameCallback;
		myVsyncCallback = new Choreographer.VsyncCallback() {
			@Override
			public void onVsync(Choreographer.FrameData frameData) {
				myFrameData = frameData;
				myFrameCallback.doFrame(frameData.getFrameTimeNanos());
				myFrameData = null;
			}
		};
	}

	void post() {
		Choreographer.getInstance().postVsyncCallback(myVsyncCallback);
	}

	void remove() {
		Choreographer.getInstance().removeVsyncCallback(myVsyncCallback);
	}

	// Frame data is only valid inside onVsync, so this is only called from the frame callback.
	void loadInto(PresentationSlots slots) {
		slots.clear();
		if (myFrameData == null) {
			return;
		}
		for (Choreographer.FrameTimeline timeline : myFrameData.getFrameTimelines()) {
			slots.add(timeline.getExpectedPresentationTimeNanos(), timeline.getDeadlineNanos());
		}
	}
}
