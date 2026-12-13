//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

import java.util.Arrays;

class RequestLeadEstimator {
	private static final int SAMPLE_COUNT = 64;
	private static final long START_LEAD_NANOS = 500000;

	private final long[] mySamples = new long[SAMPLE_COUNT];
	private final long[] mySortedSamples = new long[SAMPLE_COUNT];
	private int mySampleCount;
	private int myNextSampleIndex;
	private long myLeadNanos = -1;

	void reset() {
		mySampleCount = 0;
		myNextSampleIndex = 0;
		myLeadNanos = -1;
	}

	void addSample(long requestToSwapEndNanos) {
		mySamples[myNextSampleIndex] = requestToSwapEndNanos;
		myNextSampleIndex = (myNextSampleIndex + 1) % SAMPLE_COUNT;
		mySampleCount = Math.min(mySampleCount + 1, SAMPLE_COUNT);
	}

	long leadNanos(long vsyncPeriod) {
		if (mySampleCount < SAMPLE_COUNT || vsyncPeriod <= 0) {
			return START_LEAD_NANOS;
		}
		long median = medianSampleNanos();
		if (!keepsLead(median, vsyncPeriod)) {
			myLeadNanos = wrap(median - vsyncPeriod / 2, vsyncPeriod);
		}
		return myLeadNanos;
	}

	/** The largest request-to-swap-end sample in the window, or 0 until the window is full. */
	long windowMaxNanos() {
		if (mySampleCount < SAMPLE_COUNT) {
			return 0;
		}
		long max = 0;
		for (long sample : mySamples) {
			max = Math.max(max, sample);
		}
		return max;
	}

	private boolean keepsLead(long median, long vsyncPeriod) {
		if (myLeadNanos < 0 || myLeadNanos >= vsyncPeriod) {
			return false;
		}
		long finishPhase = wrap(median - myLeadNanos, vsyncPeriod);
		// The lead only moves when the median frame's finish leaves the middle half of the vsync gap.
		return finishPhase >= vsyncPeriod / 4 && finishPhase <= vsyncPeriod * 3 / 4;
	}

	private long medianSampleNanos() {
		System.arraycopy(mySamples, 0, mySortedSamples, 0, SAMPLE_COUNT);
		Arrays.sort(mySortedSamples);
		return mySortedSamples[SAMPLE_COUNT / 2];
	}

	private static long wrap(long nanos, long period) {
		return ((nanos % period) + period) % period;
	}
}
