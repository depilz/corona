//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Conact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

'use strict';


var audioLibrary =
{
	$audioCtx: null,
	$audioReservedChannels: 0,
	$audioSounds: [],		// loaded sounds
	$audioSoundEvents: [],
	$audioChannels: [],
	$audioContextResumed: false,
	$audioMaxGroups: 16,  // as Rtt::AudioGroups::kMaxGroups
	$audioMaxDuckRules: 8,  // as Rtt::AudioGroups::kMaxDuckRules
	$audioGroups: [],  // by group id: volume and duck GainNodes to the master, bound channel count and the duck's ramp
	$audioDuckRules: [],  // while a channel of group by is bound, group target's duck goes to level; target 0 is a free entry

	$clamp: function(a,b,c)
	{
		return Math.max(b,Math.min(c,a));
	},

	$isAudioGroup: function (id) {
		return !!audioCtx && id >= 1 && id <= audioMaxGroups;
	},

	// The group's volume -> duck node pair, created on first use
	$audioGroup: function (id) {
		var group = audioGroups[id];
		if (!group) {
			group = { volume: audioCtx.createGain(), duck: audioCtx.createGain(), channels: 0, duckFrom: 1, duckGoal: 1, duckStart: 0, duckTicks: 0, duckRelease: 0 };
			group.volume.connect(group.duck);
			group.duck.connect(audioCtx.gainNode);
			audioGroups[id] = group;
		}
		return group;
	},

	// The duck's value at now on its ramp from duckFrom at duckStart to duckGoal duckTicks seconds later
	$audioDuckAt: function (group, now) {
		var elapsed = now - group.duckStart;
		if (elapsed >= group.duckTicks) {
			return group.duckGoal;
		}
		return group.duckFrom + (group.duckGoal - group.duckFrom) * (elapsed / group.duckTicks);
	},

	// The duck goal is the lowest level of the group's rules whose trigger group has a channel bound, else 1; a new goal
	// ramps from the duck's value now, over the new rule's attack going down or the old rule's release going up
	$audioUpdateDuckGoal: function (id) {
		var group = audioGroup(id);
		var goal = 1;
		var attack = 0;
		var release = group.duckRelease;
		for (var i = 0; i < audioDuckRules.length; i++) {
			var rule = audioDuckRules[i];
			if (rule.target == id && audioGroups[rule.by] && audioGroups[rule.by].channels > 0 && rule.level < goal) {
				goal = rule.level;
				attack = rule.attack;
				release = rule.release;
			}
		}
		if (goal != group.duckGoal) {
			var now = audioCtx.currentTime;
			var param = group.duck.gain;
			group.duckFrom = audioDuckAt(group, now);
			group.duckGoal = goal;
			group.duckStart = now;
			group.duckTicks = (goal < group.duckFrom ? attack : group.duckRelease) / 1000;
			param.cancelScheduledValues(now);
			if (group.duckTicks > 0) {
				param.setValueAtTime(group.duckFrom, now);
				param.linearRampToValueAtTime(goal, now + group.duckTicks);
			} else {
				param.setValueAtTime(goal, now);
			}
		}
		group.duckRelease = release;
	},

	// A trigger group's first channel was bound or its last one ended
	$audioUpdateDuckGoalsBy: function (by) {
		for (var i = 0; i < audioDuckRules.length; i++) {
			if (audioDuckRules[i].by == by) {
				audioUpdateDuckGoal(audioDuckRules[i].target);
			}
		}
	},

	// Ensure audio context is running (fixes Firefox/Chrome/Safari autoplay issues)
	$ensureAudioContext: function() {
		if (!audioCtx) return false;
		
		if (audioCtx.state === 'suspended') {
			audioCtx.resume().then(function() {
				audioContextResumed = true;
			}).catch(function(err) {
				console.log('Failed to resume audio context:', err);
			});
			return false;
		}
		return audioCtx.state === 'running';
	},

	// channel
	$audioChannel: function (channel) {
		this.fChannel = channel;
		this.fVolume = 1;
		this.fFade1 = 0;
		this.fFade2 = 0;
		this.fFadeDuration = 0;
		this.fSource = null;
		this.fStartedAt = 0;
		this.fSoundID = -1;
		this.fLoops = 0;
		this.fLoopsLeft = 0;  // repeats still to play; startSound and stopSound must not reset it
		this.fTicks = 0;
		this.fStartPosition = 0;
		this.fLuaCallback = null;  // notifier owned by the channel, released exactly once
		this.fMinVolume = 0;
		this.fMaxVolume = 1;
		this.fPitch = 1;
		this.fPlayPitch = 0;  // rate the play options or setPitchChannel set on this play, 0 when none
		this.fPan = null;  // pan set on this play, null when none; mono sounds only
		this.fAnchorTime = 0;  // position = fAnchorPos + (now - fAnchorTime) * rate, rebased at each start and rate change
		this.fAnchorPos = 0;
		this.fPaused = false;
		this.fStopRequested = false;  // NEW: Track if stop was requested
		this.fGroup = 0;  // volume group of this play, 0 when none; kept across stopSound so restarts reconnect to it

		this.getSource = function () { return this.fSource; }

		this.startSound = function (isRepeat) {
			if (this.fSoundID < 0 || this.fSoundID >= audioSounds.length || !audioSounds[this.fSoundID] || audioSounds[this.fSoundID].buffer == null) {
				return;
			}

			if (!this.canPan()) {
				this.fPan = null;
			}

			// Ensure audio context is running
			if (!ensureAudioContext()) {
				return;
			}

			// Stop any existing sound on this channel
			this.stopSound();
			
			// Reset stop flag
			this.fStopRequested = false;

			try {
				this.fSource = audioCtx.createBufferSource();
				this.fSource.buffer = audioSounds[this.fSoundID].buffer;	
				this.fSource.parent = this;
				this.fSource.channelIndex = this.fChannel;  // Store for debugging

				var rate = this.fPlayPitch || this.fPitch;
				if (rate) {
					this.fSource.playbackRate.value = rate;
				}

				var gain = audioCtx.createGain();
				// Initialize gain: if fading, start at 0; otherwise use channel volume
				if (this.fFadeDuration > 0) {
					gain.gain.value = 0;  // Will fade from 0
				} else {
					gain.gain.value = this.fVolume;  // Use channel volume immediately
				}
				
				this.fSource.connect(gain);
				gain.connect(this.fGroup ? audioGroups[this.fGroup].volume : audioCtx.gainNode);
				this.fSource.gainNode = gain;
				this.applyPan();
				this.fSource.loop = this.fLoops == -1;

				// Set volume BEFORE starting playback
				var scheduleTime = audioCtx.currentTime + (isRepeat ? 0 : 0.08);  // Tiny delay, none for a repeat
				
				if (this.fFadeDuration > 0) {
					// Fade enabled - use fade values (allow 0 volume)
					var startVol = Math.max(0, Math.min(1, this.fFade1));
					var endVol = Math.max(0, Math.min(1, this.fFade2));
					// Schedule the fade
					gain.gain.setValueAtTime(startVol, scheduleTime);
					gain.gain.linearRampToValueAtTime(endVol, scheduleTime + this.fFadeDuration);
				} else {
					// No fade - use current channel volume
					gain.gain.setValueAtTime(this.fVolume, scheduleTime);
				}
				
				this.fFade1 = 0;
				this.fFade2 = 0;
				this.fFadeDuration = 0;

				// Handle sound completion
				this.fSource.onended = function () {
					var ch = this.parent;
					if (!ch) return;
					
					// If this source is not the current source, ignore (already replaced)
					if (ch.fSource !== this) {
						return;
					}
					
					// If stop was requested, don't treat as natural completion
					if (ch.fStopRequested) {
						ch.fStopRequested = false;
						return;
					}

					ch.fStartedAt = 0;
					ch.fPaused = false;
					
					if (ch.fLoops < 0) {
						return;
					}

					if (ch.fLoopsLeft > 0) {
						ch.fLoopsLeft--;
						ch.stopSound();  // no source left, so the context-resume restart picks up a repeat a suspended context holds back
						ch.startSound(true);
						// A repeat that neither started nor waits for that restart ends the play
						if (ch.fSource || audioCtx.state === 'suspended' || audioCtx.state === 'interrupted') {
							return;
						}
					}

					var soundID = ch.fSoundID;
					var notifier = ch.fLuaCallback;
					ch.fLuaCallback = null;
					ch.clear();
					ch.notifyEnded(notifier, true, soundID);
				}

				// Start playback with the same schedule delay
				var pos = Math.min(this.fStartPosition, this.fSource.buffer.duration);
				var duration = this.fTicks > 0 ? Math.min(this.fTicks, this.fSource.buffer.duration) : 0;

				if (audioCtx.state === 'running') {
					if (duration > 0 && pos > 0) {
						this.fSource.start(scheduleTime, pos, duration);
					} else if (pos > 0) {
						this.fSource.start(scheduleTime, pos);
					} else {
						this.fSource.start(scheduleTime);
					}
					this.fStartedAt = scheduleTime;
					this.fAnchorTime = scheduleTime;
					this.fAnchorPos = pos;
				}
			} catch(e) {
				console.log('Error starting sound on channel', this.fChannel, ':', e);
				this.fSource = null;
			}
		}

		this.clear = function () {
			if (this.fLuaCallback) {
				_jsReleaseNotifier(this.fLuaCallback);
			}
			this.fSource = null;
			this.fStartedAt = 0;
			this.fSoundID = -1;
			this.fLoops = 0;
			this.fLoopsLeft = 0;
			this.fTicks = 0;
			this.fStartPosition = 0;
			this.fLuaCallback = null;
			this.fPaused = false;
			this.fStopRequested = false;
			this.fPlayPitch = 0;
			this.fPan = null;
			this.fAnchorTime = 0;
			this.fAnchorPos = 0;
			if (this.fGroup) {
				var group = this.fGroup;
				this.fGroup = 0;
				if (--audioGroups[group].channels == 0) {
					audioUpdateDuckGoalsBy(group);
				}
			}
		}

		this.stopAndNotify = function () {
			var soundID = this.fSoundID;
			var notifier = this.fLuaCallback;
			this.fLuaCallback = null;  // null the notifier before clear() so it is handed off, not released
			this.stopSound();
			this.clear();
			if (notifier) {
				this.notifyEnded(notifier, false, soundID);
			}
		}

		this.notifyEnded = function (notifier, completed, soundID) {
			if (_jsOnSoundEnded(this.fChannel, notifier, completed, soundID)) {
				audioSoundEvents[soundID] = (audioSoundEvents[soundID] || 0) + 1;
			}
		}

		// Binds this play to a group, moving its gain from the master to the group's nodes
		this.setGroup = function (id) {
			if (!this.isUsed() || this.fGroup || !isAudioGroup(id)) {
				return;
			}
			var group = audioGroup(id);
			this.fGroup = id;
			var source = this.getSource();
			if (source && source.gainNode) {
				source.gainNode.disconnect();
				source.gainNode.connect(group.volume);
			}
			if (++group.channels == 1) {
				audioUpdateDuckGoalsBy(id);
			}
		}
		 
		this.stopSound = function () {
			this.fStopRequested = true;
			var source = this.getSource();
			
			if (source) {
				try {
					// Mark as stopped immediately
					this.fStartedAt = 0;
					
					// Try to stop the source
					if (source.stop) {
						try {
							source.stop();
						} catch(e) {
							// Already stopped or never started - this is OK
						}
					}
					
					// Disconnect nodes
					if (source.panNode) {
						try {
							source.panNode.disconnect();
						} catch(e) {
							// Already disconnected
						}
					}
					if (source.gainNode) {
						try {
							source.gainNode.disconnect();
						} catch(e) {
							// Already disconnected
						}
					}
					
					try {
						source.disconnect();
					} catch(e) {
						// Already disconnected
					}
				} catch(e) {
					// Ignore errors - channel will be cleared anyway
				}
			}
			
			this.fSource = null;
			this.fPaused = false;
			this.fStartPosition = 0;
		};

		this.resumeSound = function () {
			if (this.fPaused && this.fSoundID >= 0) {
				this.startSound();
				this.fPaused = false;
			}
		}

		this.seekSound = function (position) {
			var source = this.getSource();
			if (source && source.buffer) {
				this.fStartPosition = position;
				this.stopSound();
				this.startSound();
			}
		};

		this.pauseSound = function () {
			var source = this.getSource();
			if (!source || !source.buffer) {
				return;
			}
			
			if (this.fStartedAt > 0) {
				var playtime = audioCtx.currentTime - this.fStartedAt;
				var playloops = Math.floor(playtime / source.buffer.duration);
				this.fStartPosition = playtime - playloops * source.buffer.duration;
				this.fPaused = true;
			}
			this.stopSound();
		}

		this.setVolume = function (vol) {
			this.fVolume = vol;
			var source = this.getSource();
			if (source && source.gainNode) {
				try {
					// Cancel any active ramps/fades
					source.gainNode.gain.cancelScheduledValues(audioCtx.currentTime);
					// Set volume immediately
					source.gainNode.gain.setValueAtTime(vol, audioCtx.currentTime);
				} catch(e) {
					console.log('Error setting volume:', e);
				}
			}
		}

		this.getVolume = function () {
			var source = this.getSource();
			if (source && source.gainNode) {
				try {
					this.fVolume = source.gainNode.gain.value;
				} catch(e) {
					// Ignore
				}
			}
			return this.fVolume;
		};

		this.attachSound = function (soundID, loops, ticks, callback, fade_duration, pitch, pan) {
			if (soundID < 0 || soundID >= audioSounds.length) {
				_jsReleaseNotifier(callback);
				return;
			}

			this.stopSound();

			if (this.fLuaCallback) {
				_jsReleaseNotifier(this.fLuaCallback);
			}
			this.fSoundID = soundID;
			this.fLoops = loops;
			this.fLoopsLeft = loops > 0 ? loops : 0;
			this.fTicks = ticks;
			this.fLuaCallback = callback;
			this.fPlayPitch = pitch === pitch ? clamp(pitch, 0.5, 2) : 0;  // NaN: no pitch option
			this.fPan = pan === pan ? clamp(pan, -1, 1) : null;  // NaN: no pan option
			
			// Store the CURRENT volume before any potential Lua setVolume calls
			var targetVolume = this.fVolume;
			
			// If fade_duration provided, fade from 0 to the volume that was set BEFORE play
			if (fade_duration > 0) {
				this.fFade1 = 0;
				this.fFade2 = targetVolume;
				this.fFadeDuration = fade_duration;
			} else {
				this.fFade1 = 0;
				this.fFade2 = 0;
				this.fFadeDuration = 0;
			}
			
			this.fStartPosition = 0;
			this.fPaused = false;
		};

		this.isUsed = function () {
			return this.fSoundID != -1;
		}

		this.isFree = function () {
			return this.fSoundID == -1 && this.fSource == null;
		}

		this.startFading = function (fade_ticks, from_volume, to_volume) {
			this.fFade1 = clamp(from_volume, 0, 1);
			this.fFade2 = clamp(to_volume, 0, 1);
			this.fFadeDuration = fade_ticks;
			
			if (this.fSource && this.fSource.gainNode) {
				try {
					var gain = this.fSource.gainNode;
					gain.gain.setValueAtTime(clamp(this.fFade1, 0.01, 1), audioCtx.currentTime);
					gain.gain.linearRampToValueAtTime(clamp(this.fFade2, 0.01, 1), audioCtx.currentTime + fade_ticks);
					return 1;
				} catch(e) {
					console.log('Error fading:', e);
				}
			}
			return 0;
		}

		this.getMinVolume = function () { return this.fMinVolume; }
		this.getMaxVolume = function () { return this.fMaxVolume; }
		this.setMinVolume = function (val) { this.fMinVolume = val; }
		this.setMaxVolume = function (val) { this.fMaxVolume = val; }
		this.setPitch = function (val) {
			this.fPitch = val;
			if (!this.fPlayPitch) {
				this.applyRate(val);
			}
		}

		this.applyRate = function (rate) {
			var source = this.getSource();
			if (source) {
				try {
					this.fAnchorPos = this.getPosition();
					this.fAnchorTime = Math.max(audioCtx.currentTime, this.fAnchorTime);
					source.playbackRate.value = rate;
				} catch(e) {
					// Ignore
				}
			}
		}

		this.setPlayPitch = function (val) {
			if (!this.isUsed() || val !== val) {
				return false;
			}
			this.fPlayPitch = clamp(val, 0.5, 2);
			this.applyRate(this.fPlayPitch);
			return true;
		}

		this.getPlayPitch = function () {
			return this.fPlayPitch || this.fPitch;
		}

		// A panner only for a mono sound, decided once its buffer is decoded
		this.canPan = function () {
			var snd = audioSounds[this.fSoundID];
			return !!(audioCtx && audioCtx.createStereoPanner) && !(snd && snd.buffer && snd.buffer.numberOfChannels != 1);
		}

		// Inserts the play's panner between its source and gain on first use
		this.applyPan = function () {
			var source = this.getSource();
			if (!source || this.fPan === null) {
				return;
			}
			if (!source.panNode) {
				source.panNode = audioCtx.createStereoPanner();
				source.disconnect();
				source.connect(source.panNode);
				source.panNode.connect(source.gainNode);
			}
			source.panNode.pan.value = this.fPan;
		}

		this.setPan = function (val) {
			if (!this.isUsed() || val !== val || !this.canPan()) {
				return false;
			}
			this.fPan = clamp(val, -1, 1);
			try {
				this.applyPan();
			} catch(e) {
				console.log('Error setting pan:', e);
			}
			return true;
		}

		this.getPan = function () {
			return this.fPan === null ? 0 : this.fPan;
		}

		// Seconds of sound time within the current repetition; the start offset until the source plays
		this.getPosition = function () {
			var source = this.getSource();
			if (!source || !this.fStartedAt) {
				return this.fStartPosition;
			}
			var pos = this.fAnchorPos + Math.max(0, audioCtx.currentTime - this.fAnchorTime) * source.playbackRate.value;
			var duration = source.buffer.duration;
			return this.fLoops == -1 ? pos % duration : Math.min(pos, duration);
		}
	},

	//
	//  audio c++ interface
	//

	jsAudioInit: function () {
		// create channels
		for (var i = 0; i < 32; i++) {
			audioChannels.push(new audioChannel(i));
		}

		// Fix up for prefixing
		window.AudioContext = window.AudioContext || window.webkitAudioContext;
		if (!window.AudioContext) {
			console.log('Failed to init sound subsystem, browser does not support AudioContext');
			return;
		}

		audioCtx = new AudioContext();
		if (audioCtx.state == undefined) {
			audioCtx.state = 'running';
		}

		// Create a gain node to control master volume
		audioCtx.gainNode = audioCtx.createGain();
		audioCtx.gainNode.connect(audioCtx.destination);

		// Try to resume audio context immediately
		if (audioCtx.state === 'suspended') {
			ensureAudioContext();
		}

		// Add user interaction listeners to resume audio context
		var resumeAudio = function() {
			if (audioCtx && audioCtx.state === 'suspended') {
				ensureAudioContext();
			}
		};
		
		document.addEventListener('click', resumeAudio, { once: false });
		document.addEventListener('touchstart', resumeAudio, { once: false });
		document.addEventListener('keydown', resumeAudio, { once: false });

		// Handle state changes
		audioCtx.onstatechange = function (e) {
			if (this.state == 'running') {
				audioContextResumed = true;
				// Restart any channels that were waiting
				for (var i = 0; i < audioChannels.length; i++) {
					if (audioChannels[i].fSoundID >= 0 && !audioChannels[i].getSource()) {
						audioChannels[i].startSound();
					}
				}
			}
		};
	},

	jsAudioGet: function (file) {
		var file_path = UTF8ToString(file);
		for (var i = 0; i < audioSounds.length; i++) {
			if (audioSounds[i] && audioSounds[i].file_path == file_path) {
				audioSounds[i].refs++;  // its only caller is a load, so a hit is one more reference
				return i;
			}
		}
		return -1;
	},

	jsAudioDecode: function (file, data, size) {
		var file_path = UTF8ToString(file);

		// get ID
		var soundID = -1;
		for (var i = 0; i < audioSounds.length; i++) {
			if (audioSounds[i] == null) {
				soundID = i;
				break;
			}
		}
		if (soundID < 0) {
			audioSounds.push(null);
			soundID = audioSounds.length - 1;
		}
		audioSounds[soundID] = { buffer: null, file_path: file_path, duration: 0, refs: 1 };

		// Convert to ArrayBuffer
		var buf = new Uint8Array(size);
		for (var i = 0; i < size; i++) {
			buf[i] = getValue(data + i, 'i8');
		}
		var audio = buf.buffer;

		audioCtx.decodeAudioData(audio, function (audioBuffer) {
			var snd = audioSounds[soundID];
			if (snd && snd.buffer == null && snd.file_path == file_path && snd.duration == 0) {
				snd.buffer = audioBuffer;
				snd.duration = audioBuffer.duration;

				// Start any channels waiting for this sound
				for (var i = 0; i < audioChannels.length; i++) {
					if (audioChannels[i].fSoundID == soundID) {
						audioChannels[i].startSound();
					}
				}
			}
		}, function (e) {
			console.log('Failed to decode audio', e);
		});

		return soundID;
	},

	jsAudioPlay: function (channel, soundID, loops, ticks, callback, fade_ticks, pitch, pan) {
		ensureAudioContext();

		var ch = channel;
		if (ch < 0) {
			// Auto-select from unreserved channels
			for (var i = audioReservedChannels; i < audioChannels.length; i++) {
				if (audioChannels[i].isFree()) {
					ch = i;
					break;
				}
			}
			
			if (ch < 0) {
				_jsReleaseNotifier(callback);
				return -1;
			}
		} else {
			// Explicit channel - stop whatever is there
			if (ch >= 0 && ch < audioChannels.length && audioChannels[ch].isUsed()) {
				audioChannels[ch].stopSound();
				audioChannels[ch].clear();
			}
		}

		if (ch < 0 || ch >= audioChannels.length) {
			_jsReleaseNotifier(callback);
			return -1;
		}

		// IMPORTANT: Attach sound FIRST, but don't start yet
		audioChannels[ch].attachSound(soundID, loops, ticks / 1000, callback, fade_ticks / 1000, pitch, pan);
		
		// NOW start the sound (after attachSound has set up fade parameters)
		audioChannels[ch].startSound();

		return ch;
	},

	jsAudioSetGroupChannel: function (channel, group) {
		if (channel >= 0 && channel < audioChannels.length) {
			audioChannels[channel].setGroup(group);
		}
	},

	jsAudioSetGroupVolume: function (group, vol) {
		if (!isAudioGroup(group) || vol !== vol) {
			return false;
		}
		audioGroup(group).volume.gain.value = clamp(vol, 0, 1);
		return true;
	},

	jsAudioGetGroupVolume: function (group) {
		return isAudioGroup(group) && audioGroups[group] ? audioGroups[group].volume.gain.value : 1;
	},

	// Adds or replaces the rule for the pair; a level of 1 or more removes it
	jsAudioSetDucking: function (target, by, level, attack, release) {
		if (!isAudioGroup(target) || !isAudioGroup(by) || target == by || level !== level) {
			return false;
		}
		level = Math.max(0, level);
		var entry = -1;
		for (var i = 0; i < audioMaxDuckRules; i++) {
			var rule = audioDuckRules[i] || (audioDuckRules[i] = { target: 0 });
			if (rule.target == target && rule.by == by) {
				entry = i;
				break;
			}
			if (entry < 0 && rule.target == 0) {
				entry = i;
			}
		}
		if (entry < 0 && level < 1) {
			return false;
		}
		if (level >= 1) {
			if (entry >= 0 && audioDuckRules[entry].target == target) {
				audioDuckRules[entry] = { target: 0 };
			}
		} else {
			audioDuckRules[entry] = { target: target, by: by, level: level, attack: attack >>> 0, release: release >>> 0 };  // unsigned ms
		}
		audioUpdateDuckGoal(target);
		return true;
	},

	jsAudioPause: function (channel) {
		if (channel == -1) {
			for (var i = 0; i < audioChannels.length; i++) {
				audioChannels[i].pauseSound();
			}
		} else {
			if (channel >= 0 && channel < audioChannels.length) {
				audioChannels[channel].pauseSound();
			}
		}
		return true;
	},

	jsAudioResume: function (channel) {
		ensureAudioContext();
		
		if (channel == -1) {
			for (var i = 0; i < audioChannels.length; i++) {
				audioChannels[i].resumeSound();
			}
		} else {
			if (channel >= 0 && channel < audioChannels.length) {
				audioChannels[channel].resumeSound();
			}
		}
		return true;
	},

	jsAudioStop: function (channel) {
		if (channel == -1) {
			// Stop all unreserved channels only
			for (var i = audioReservedChannels; i < audioChannels.length; i++) {
				audioChannels[i].stopAndNotify();
			}
		} else {
			if (channel >= 0 && channel < audioChannels.length) {
				audioChannels[channel].stopAndNotify();
			}
		}
		return true;
	},

	jsAudioSeek: function (channel, number_of_milliseconds) {
		if (channel >= 0 && channel < audioChannels.length) {
			audioChannels[channel].seekSound(number_of_milliseconds / 1000);
		}
		return true;
	},

	jsAudioRewind: function (channel) {
		if (channel >= 0 && channel < audioChannels.length) {
			audioChannels[channel].seekSound(0);
		}
		return true;
	},

	jsAudioIsPlaying: function (channel) {
		if (channel >= 0 && channel < audioChannels.length) {
			var source = audioChannels[channel].getSource();
			return source != null && !audioChannels[channel].fPaused;
		}
		return false;
	},

	jsAudioCountAllFreeChannels: function () {
		var k = 0;
		for (var i = 0; i < audioChannels.length; i++) {
			if (audioChannels[i].isFree()) {
				k++;
			}
		}
		return k;
	},

	jsAudioGetVolume: function (channel) {
		if (channel == -1) {
			var sum = 0;
			for (var i = 0; i < audioChannels.length; i++) {
				sum += audioChannels[i].getVolume();
			}
			return sum / audioChannels.length;
		} else {
			if (channel >= 0 && channel < audioChannels.length) {
				return audioChannels[channel].getVolume();
			}
		}
		return 0;
	},

	jsAudioSetVolume: function (channel, vol) {
		if (channel == -1) {
			for (var i = 0; i < audioChannels.length; i++) {
				audioChannels[i].setVolume(vol);
			}
			return true;
		} else {
			if (channel >= 0 && channel < audioChannels.length) {
				audioChannels[channel].setVolume(vol);
				return true;
			}
		}
		return false;
	},

	jsAudioGetMasterVolume: function () {
		return audioCtx.gainNode.gain.value;
	},

	jsAudioSetMasterVolume: function (vol) {
		audioCtx.gainNode.gain.value = vol;
		return true;
	},

	jsAudioSuspendPlayer: function () {
		if (audioCtx && audioCtx.suspend) {
			audioCtx.suspend();
		}
	},

	jsAudioResumePlayer: function () {
		if (audioCtx && audioCtx.resume) {
			audioCtx.resume();
		}
	},

	jsAudioGetTotalTime: function(soundID) {
		if (soundID >= 0 && soundID < audioSounds.length && audioSounds[soundID] && audioSounds[soundID].buffer != null) {
			return Math.floor(audioSounds[soundID].buffer.duration * 1000);
		}
		return 0;
	},

	jsAudioIsActiveChannel: function(ch) {
		if (ch >= 0 && ch < audioChannels.length) {
			return audioChannels[ch].isUsed();
		}

		if (ch < 0) {
			var n = 0;
			for (var i = 0; i < audioChannels.length; i++) {
				if (audioChannels[i].isUsed()) {
					n++;
				}
			}
			return n;
		}
		return 0;
	},

	jsAudioCountUnreservedFreeChannels: function() {
		var allFree = 0;
		for (var i = 0; i < audioChannels.length; i++) {
			if (audioChannels[i].isFree()) {
				allFree++;
			}
		}
		var ret = allFree - audioReservedChannels;
		return ret < 0 ? 0 : ret; 
	},

	jsAudioCountTotalChannels: function() {
		return audioChannels.length;
	},

	jsAudioCountReservedChannels: function() {
		return audioReservedChannels;
	},

	jsAudioReserveChannels: function (number_of_reserve_channels) {
		if (number_of_reserve_channels >= 0) {
			audioReservedChannels = clamp(number_of_reserve_channels, 0, audioChannels.length);
		}
		return audioReservedChannels;
	},

	jsFreeData: function(soundID) {
		if (soundID >= 0 && soundID < audioSounds.length) {
			// Only the last dispose of a sound frees it
			var snd = audioSounds[soundID];
			if (snd) {
				if (snd.refs == 0) {
					return;
				}
				snd.refs = Math.max(0, snd.refs - 1);
				if (snd.refs > 0) {
					return;
				}
				snd.buffer = null;
				snd.file_path = null;
				snd.duration = 0;
			}

			for (var i = 0; i < audioChannels.length; i++) {
				if (audioChannels[i].fSoundID == soundID) {
					if (snd) {
						audioChannels[i].stopAndNotify();
					} else {
						audioChannels[i].stopSound();
						audioChannels[i].clear();
					}
				}
			}

			// a disposed slot stays non-null until its completion events are destroyed, so no load reuses the number
			if (!audioSoundEvents[soundID]) {
				audioSounds[soundID] = null;
			}
		}
	},

	jsAudioSoundEventDone: function (soundID) {
		if (--audioSoundEvents[soundID] > 0) {
			return;
		}
		audioSoundEvents[soundID] = 0;
		var snd = audioSounds[soundID];
		if (snd && snd.refs == 0) {
			audioSounds[soundID] = null;
		}
	},

	jsAudioFadeChannel: function (ch, fade_ticks, to_volume) {
		if (ch >= 0 && ch < audioChannels.length) {
			return audioChannels[ch].startFading(fade_ticks / 1000, audioChannels[ch].getVolume(), to_volume);
		}

		var countFadedChannels = 0;
		if (ch < 0) {
			for (var i = 0; i < audioChannels.length; i++) {
				if (audioChannels[i].isUsed()) {
					countFadedChannels += audioChannels[i].startFading(fade_ticks / 1000, audioChannels[i].getVolume(), to_volume);
				}
			}
		}
		return countFadedChannels;
	},

	jsAudioFindFreeChannel: function(start_channel) {
		for (var i = start_channel; i >= 0 && i < audioChannels.length; i++) {
			if (audioChannels[i].isFree()) {
				return i;
			}
		}
		return -1;
	},

	jsAudioSetMaxVolumeChannel: function (ch, val) {
		if (ch >= 0 && ch < audioChannels.length) {
			audioChannels[ch].setMaxVolume(val);
			return true;
		}

		if (ch < 0) {
			for (var i = 0; i < audioChannels.length; i++) {
				audioChannels[i].setMaxVolume(val);
			}
			return true;
		}
		return false;
	},

	jsAudioGetMaxVolumeChannel: function (ch) {
		if (ch >= 0 && ch < audioChannels.length) {
			return audioChannels[ch].getMaxVolume();
		}

		if (ch < 0) {
			var sum = 0;
			for (var i = 0; i < audioChannels.length; i++) {
				sum += audioChannels[i].getMaxVolume();
			}
			return sum / audioChannels.length;
		}
		return 0;
	},

	jsAudioSetMinVolumeChannel: function (ch, val) {
		if (ch >= 0 && ch < audioChannels.length) {
			audioChannels[ch].setMinVolume(val);
			return true;
		}

		if (ch < 0) {
			for (var i = 0; i < audioChannels.length; i++) {
				audioChannels[i].setMinVolume(val);
			}
			return true;
		}
		return false;
	},

	jsAudioGetMinVolumeChannel: function (ch) {
		if (ch >= 0 && ch < audioChannels.length) {
			return audioChannels[ch].getMinVolume();
		}

		if (ch < 0) {
			var sum = 0;
			for (var i = 0; i < audioChannels.length; i++) {
				sum += audioChannels[i].getMinVolume();
			}
			return sum / audioChannels.length;
		}
		return 0;
	},

	jsAudioStopWithDelay: function() {
		return 1;
	},

	jsAudioSetPitch: function(ch, val) {
		if (ch >= 0 && ch < audioChannels.length) {
			audioChannels[ch].setPitch(val);
			return true;
		}
		return false;
	},

	jsAudioSetPitchChannel: function(ch, val) {
		return ch >= 0 && ch < audioChannels.length && audioChannels[ch].setPlayPitch(val);
	},

	jsAudioGetPitchChannel: function(ch) {
		return ch >= 0 && ch < audioChannels.length ? audioChannels[ch].getPlayPitch() : -1;
	},

	jsAudioSetPanChannel: function(ch, val) {
		return ch >= 0 && ch < audioChannels.length && audioChannels[ch].setPan(val);
	},

	jsAudioGetPanChannel: function(ch) {
		return ch >= 0 && ch < audioChannels.length ? audioChannels[ch].getPan() : 0;
	},

	jsAudioGetPositionChannel: function(ch) {
		if (ch < 0 || ch >= audioChannels.length) {
			return -1;
		}
		return audioChannels[ch].isUsed() ? Math.floor(audioChannels[ch].getPosition() * 1000) : 0;
	},
}

autoAddDeps(audioLibrary, '$clamp');
autoAddDeps(audioLibrary, '$audioReservedChannels');
autoAddDeps(audioLibrary, '$audioCtx');
autoAddDeps(audioLibrary, '$audioSounds');
autoAddDeps(audioLibrary, '$audioSoundEvents');
autoAddDeps(audioLibrary, '$audioChannel');
autoAddDeps(audioLibrary, '$audioChannels');
autoAddDeps(audioLibrary, '$audioContextResumed');
autoAddDeps(audioLibrary, '$ensureAudioContext');
autoAddDeps(audioLibrary, '$audioMaxGroups');
autoAddDeps(audioLibrary, '$audioMaxDuckRules');
autoAddDeps(audioLibrary, '$audioGroups');
autoAddDeps(audioLibrary, '$audioDuckRules');
autoAddDeps(audioLibrary, '$isAudioGroup');
autoAddDeps(audioLibrary, '$audioGroup');
autoAddDeps(audioLibrary, '$audioDuckAt');
autoAddDeps(audioLibrary, '$audioUpdateDuckGoal');
autoAddDeps(audioLibrary, '$audioUpdateDuckGoalsBy');
mergeInto(LibraryManager.library, audioLibrary);