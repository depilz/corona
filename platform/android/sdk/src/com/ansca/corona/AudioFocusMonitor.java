//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona;

import android.media.AudioManager;

import com.ansca.corona.events.AudioFocusTask;


/**
 * Holds Android audio focus while the Corona runtime runs, for apps that set build.settings android.audioFocus.
 * Focus is requested when the runtime resumes and abandoned when it suspends. Each change of focus is posted to the
 * runtime thread as an {@link AudioFocusTask}, which pauses, ducks or resumes the audio.* sounds and raises the Lua
 * "audioFocus" event. Only created when the app opts in, so other apps never call AudioManager.
 * All methods are called on the UI thread, where focus callbacks also arrive.
 */
public class AudioFocusMonitor {
	private static final int NO_LOSS = 0;

	private final CoronaActivity fActivity;
	/** True in "duck" mode: a loss that allows ducking lowers the volume instead of pausing. */
	private final boolean fDucksWhenAllowed;

	/** True from a request until its abandon, even when the request could not be made. */
	private boolean fIsRequested = false;
	private AudioManager fAudioManager = null;
	/** The listener of the request in effect; callbacks of any other listener arrived after an abandon. */
	private AudioManager.OnAudioFocusChangeListener fListener = null;
	/** The android.media.AudioFocusRequest in effect on Android 8.0 and above. */
	private Object fFocusRequest = null;

	/** The loss last posted to the runtime, NO_LOSS after a gain. It outlives an abandon, as the engine's state does. */
	private int fLossAction = NO_LOSS;
	private boolean fLossIsTransient = false;
	private boolean fLossCanDuck = false;

	private AudioFocusMonitor(CoronaActivity activity, boolean ducksWhenAllowed) {
		fActivity = activity;
		fDucksWhenAllowed = ducksWhenAllowed;
	}

	/**
	 * Creates a monitor for the "audioFocus" manifest meta-data value.
	 * @param mode "pause", "duck" or true (meaning "pause").
	 * @return Returns null for any other value, including a missing one, which leaves audio focus alone.
	 */
	public static AudioFocusMonitor create(CoronaActivity activity, Object mode) {
		if (activity == null) {
			return null;
		}
		if ("duck".equals(mode)) {
			return new AudioFocusMonitor(activity, true);
		}
		if ("pause".equals(mode) || Boolean.TRUE.equals(mode)) {
			return new AudioFocusMonitor(activity, false);
		}
		return null;
	}

	/** Requests focus. To be called right after the runtime resumes. Safe to call more than once. */
	public void requestFocus() {
		if (fIsRequested) {
			return;
		}
		fIsRequested = true;

		// Any failure leaves focus alone until the next resume.
		AudioManager audioManager = (AudioManager)fActivity.getSystemService(android.content.Context.AUDIO_SERVICE);
		if (audioManager == null) {
			android.util.Log.i("Corona", "Audio focus is unavailable: no AudioManager");
			return;
		}
		final AudioManager.OnAudioFocusChangeListener listener = new AudioManager.OnAudioFocusChangeListener() {
			@Override
			public void onAudioFocusChange(int focusChange) {
				onFocusChange(this, focusChange);
			}
		};
		Object focusRequest = null;
		int result;
		try {
			if (android.os.Build.VERSION.SDK_INT >= 26) {
				android.media.AudioAttributes attributes = new android.media.AudioAttributes.Builder()
						.setUsage(android.media.AudioAttributes.USAGE_GAME)
						.setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION)
						.build();
				android.media.AudioFocusRequest request = new android.media.AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
						.setAudioAttributes(attributes)
						.setAcceptsDelayedFocusGain(true)
						.setWillPauseWhenDucked(true)
						.setOnAudioFocusChangeListener(listener, new android.os.Handler(android.os.Looper.getMainLooper()))
						.build();
				focusRequest = request;
				result = audioManager.requestAudioFocus(request);
			}
			else {
				result = audioManager.requestAudioFocus(listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN);
			}
		}
		catch (RuntimeException ex) {
			android.util.Log.i("Corona", "Audio focus could not be requested: " + ex.getMessage());
			return;
		}
		fAudioManager = audioManager;
		fListener = listener;
		fFocusRequest = focusRequest;

		if (result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
			onGain();
		}
		else if (result == AudioManager.AUDIOFOCUS_REQUEST_DELAYED) {
			onLoss(true, false);
		}
		else {
			// Failed: a loss that lasts until the next resume requests again.
			onLoss(false, false);
		}
	}

	/** Abandons focus. To be called when the runtime suspends. Safe to call more than once. */
	public void abandonFocus() {
		if (!fIsRequested) {
			return;
		}
		fIsRequested = false;
		AudioManager.OnAudioFocusChangeListener listener = fListener;
		Object focusRequest = fFocusRequest;
		fListener = null;
		fFocusRequest = null;
		if (listener == null) {
			return;
		}
		try {
			if (android.os.Build.VERSION.SDK_INT >= 26) {
				fAudioManager.abandonAudioFocusRequest((android.media.AudioFocusRequest)focusRequest);
			}
			else {
				fAudioManager.abandonAudioFocus(listener);
			}
		}
		catch (RuntimeException ex) {
			android.util.Log.i("Corona", "Audio focus could not be abandoned: " + ex.getMessage());
		}
	}

	private void onFocusChange(AudioManager.OnAudioFocusChangeListener source, int focusChange) {
		if (source != fListener) {
			return;
		}
		switch (focusChange) {
			case AudioManager.AUDIOFOCUS_GAIN:
				onGain();
				break;
			case AudioManager.AUDIOFOCUS_LOSS:
				onLoss(false, false);
				break;
			case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
				onLoss(true, false);
				break;
			case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK:
				onLoss(true, true);
				break;
		}
	}

	private void onLoss(boolean isTransient, boolean canDuck) {
		// Once paused, the sounds stay paused until the gain, whatever the next loss allows.
		int action = (fDucksWhenAllowed && canDuck && fLossAction != AudioFocusTask.ACTION_PAUSE)
				? AudioFocusTask.ACTION_DUCK : AudioFocusTask.ACTION_PAUSE;
		if (action == fLossAction && isTransient == fLossIsTransient && canDuck == fLossCanDuck) {
			return;
		}
		fLossAction = action;
		fLossIsTransient = isTransient;
		fLossCanDuck = canDuck;
		post(new AudioFocusTask(action, isTransient, canDuck));
	}

	private void onGain() {
		// The grant of a request with no loss outstanding changes nothing.
		if (fLossAction == NO_LOSS) {
			return;
		}
		fLossAction = NO_LOSS;
		fLossIsTransient = false;
		fLossCanDuck = false;
		post(new AudioFocusTask(AudioFocusTask.ACTION_RESUME, false, false));
	}

	private void post(AudioFocusTask task) {
		CoronaRuntimeTaskDispatcher dispatcher = fActivity.getRuntimeTaskDispatcher();
		if (dispatcher != null) {
			dispatcher.send(task);
		}
	}
}
