//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

/** Picks the vsync slot a paced frame is presented on and keeps later frames on its cadence. */
class PresentationSlots {
	private static final int CAPACITY = 7;
	private static final int GRID_DEADLINE_VSYNCS = 1;
	private static final int EARLIER_AFTER_FRAMES = 1800;

	private final long[] myPresents = new long[CAPACITY];
	private final long[] myDeadlines = new long[CAPACITY];
	private int myCount;
	private boolean myIsLocked;
	private long myLockedPresentNanos;
	private int mySlackFrames;

	void reset() {
		myIsLocked = false;
		mySlackFrames = 0;
	}

	void clear() {
		myCount = 0;
	}

	// Slots must be added in ascending order, one vsync apart.
	void add(long presentNanos, long deadlineNanos) {
		if (myCount == CAPACITY) {
			return;
		}
		myPresents[myCount] = presentNanos;
		myDeadlines[myCount] = deadlineNanos;
		myCount++;
	}

	void addGrid(long frameTimeNanos, long vsyncPeriod, long readyNanos) {
		clear();
		long firstDeadline = frameTimeNanos + ((readyNanos - frameTimeNanos + vsyncPeriod - 1) / vsyncPeriod - 1) * vsyncPeriod;
		for (int i = 0; i < CAPACITY; i++) {
			long deadline = firstDeadline + i * vsyncPeriod;
			add(deadline + GRID_DEADLINE_VSYNCS * vsyncPeriod, deadline);
		}
	}

	/** Returns the value to stamp for a frame that can be queued by readyNanos, or 0 when no slot fits. */
	long stampNanos(long readyNanos, long vsyncsPerFrame, long vsyncPeriod) {
		long period = (myCount >= 2) ? myPresents[1] - myPresents[0] : vsyncPeriod;
		int slot = lockedSlot(readyNanos, vsyncsPerFrame, period);
		if (slot < 0) {
			mySlackFrames = 0;
			slot = earliestSlot(readyNanos);
		}
		if (slot < 0) {
			reset();
			return 0;
		}
		myIsLocked = true;
		myLockedPresentNanos = myPresents[slot];
		return myLockedPresentNanos - period / 2;
	}

	private int lockedSlot(long readyNanos, long vsyncsPerFrame, long period) {
		if (!myIsLocked) {
			return -1;
		}
		int slot = slotNear(myLockedPresentNanos + vsyncsPerFrame * period, period);
		if (slot < 0 || myDeadlines[slot] < readyNanos) {
			return -1;
		}
		if (myDeadlines[slot] < readyNanos + period) {
			mySlackFrames = 0;
			return slot;
		}
		mySlackFrames++;
		if (mySlackFrames < EARLIER_AFTER_FRAMES || slot == 0) {
			return slot;
		}
		mySlackFrames = 0;
		return slot - 1;
	}

	private int earliestSlot(long readyNanos) {
		for (int i = 0; i < myCount; i++) {
			if (myDeadlines[i] >= readyNanos) {
				return i;
			}
		}
		return -1;
	}

	private int slotNear(long presentNanos, long period) {
		for (int i = 0; i < myCount; i++) {
			if (Math.abs(myPresents[i] - presentNanos) <= period / 2) {
				return i;
			}
		}
		return -1;
	}
}
