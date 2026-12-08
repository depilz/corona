//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

import android.view.Surface;

/** Sets a surface's frame rate request. API 30+. */
class SurfaceFrameRate {
	/** Returns false when the surface rejects the request; a rate of 0 clears it. */
	static boolean set(Surface surface, float framesPerSecond) {
		try {
			surface.setFrameRate(framesPerSecond, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT);
			return true;
		} catch (RuntimeException ex) {
			return false;
		}
	}
}
