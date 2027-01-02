//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include "Core/Rtt_Build.h"

#ifdef Rtt_USE_ALMIXER

#ifdef Rtt_ANDROID_ENV
	#define USE_STATIC_MIXER
#endif

#include "Rtt_PlatformOpenALPlayer.h"
#include "Rtt_LuaContext.h"
#include "Rtt_Event.h"
#include "Rtt_Runtime.h"
#include "ALmixer.h"
#include "LuaHashMap.h"
#include "Rtt_PlatformAudioSessionManager.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <string>
#ifdef Rtt_ANDROID_ENV
	#include "NativeToJavaBridge.h"
	#include <android/api-level.h>
#endif

static unsigned int s_playerFrequency = 0;
static bool s_playerFrequencyConfigured = false;
static bool s_idlePauseEnabled = true;
static unsigned int s_maxSources = 0;
static const char kCompressedCacheKeyMarker[] = "\x01" "compressed:";
#ifdef Rtt_ANDROID_ENV
static std::string s_audioConfigDirectory;
// When true, an app with no audioPlayFrequency key whose native rate is read outputs through Oboe on API 27 and above.
static const bool kOboeOutputEnabled = false;
static const int kOboeMinimumApiLevel = 27;
#endif

#ifdef __APPLE__
#include <unistd.h>
#include <TargetConditionals.h>
#include "alc.h"
	#if (TARGET_OS_IOS == 1)
	#include "Rtt_IPhoneAudioSessionManager.h"
	#endif // #if (TARGET_OS_IOS == 1)
#endif /* __APPLE__ */

// Largest channel count config.lua maxSources can set, on every platform.
// On iOS, Apple's OpenAL plays one sound fewer at once than the channel count, at every count
// including the default 32: the play on the last free channel fails (31 of 32, 255 of 256).
// tvOS uses the same Apple OpenAL and the same cap; the one-fewer behaviour is expected there
// too but was measured on iOS only.
static const unsigned int kMaxSourcesCap = 256;

static void Internal_WarnMaxSourcesOutOfRange(int requested_sources, unsigned int number_of_channels)
{
	Rtt_LogException( "WARNING: config.lua maxSources (%d) is out of range; using %u channels.\n", requested_sources, number_of_channels );
}

#ifdef Rtt_ANDROID_ENV
static bool Internal_UsesOboeOutput(bool uses_native_rate, int device_api_level)
{
	return kOboeOutputEnabled && uses_native_rate && device_api_level >= kOboeMinimumApiLevel;
}

static bool Internal_WriteAudioConfig(bool use_oboe)
{
	static bool s_attempted = false;
	static bool s_wroteOboe = false;
	if ( s_attempted )
	{
		return s_wroteOboe;
	}
	s_attempted = true;

	const char* drivers = use_oboe ? "drivers = oboe\n" : "drivers = opensl\n";
	// These keys keep the previous OpenAL Soft library's output rate, buffer, resampler, dither and limiter.
	static const char kConfig[] =
		"frequency = 44100\n"
		"period_size = 882\n"
		"periods = 3\n"
		"sample-type = int16\n"
		"resampler = linear\n"
		"stereo-encoding = basic\n"
		"dither = true\n"
		"output-limiter = true\n";
	const std::string path = s_audioConfigDirectory + "/alsoft.conf";
	FILE* file = s_audioConfigDirectory.empty() ? NULL : fopen( path.c_str(), "w" );
	bool written = ( NULL != file && fputs( drivers, file ) >= 0 && fputs( kConfig, file ) >= 0 );
	if ( NULL != file )
	{
		written = ( 0 == fclose( file ) ) && written;
	}
	if ( ! written )
	{
		Rtt_LogException( "WARNING: could not write the audio configuration; audio uses OpenAL Soft's defaults.\n" );
		// Without the file, OpenAL Soft's own order would pick Oboe, which has no disconnect recovery here; keep OpenSL.
		setenv( "ALSOFT_DRIVERS", "opensl", 1 );
		return false;
	}
	setenv( "ALSOFT_CONF", path.c_str(), 1 );
	s_wroteOboe = use_oboe;
	return s_wroteOboe;
}
#endif

static bool Internal_HasSourceForEveryChannel(unsigned int number_of_channels)
{
	for ( unsigned int i = 0; i < number_of_channels; i++ )
	{
		if ( ! alIsSource( ALmixer_GetSource( (ALint)i ) ) )
		{
			return false;
		}
	}
	return true;
}

#ifdef __APPLE__
static void Internal_RaiseMixerBusses(unsigned int number_of_channels)
{
	typedef ALvoid (*MixerMaximumBussesFunc)(const ALint);
	MixerMaximumBussesFunc set_mixer_busses = (MixerMaximumBussesFunc)alcGetProcAddress( NULL, "alcMacOSXMixerMaxiumumBusses" );
	if ( NULL == set_mixer_busses )
	{
		Rtt_LogException( "WARNING: could not raise the audio mixer bus count; some of the %u audio channels may not play.\n", number_of_channels );
		return;
	}
#if ( TARGET_OS_IPHONE == 1 )
	set_mixer_busses( (ALint)number_of_channels );
#else
	const unsigned int default_mixer_busses = 64;
	set_mixer_busses( (ALint)std::max( number_of_channels, default_mixer_busses ) );
#endif
}
#endif /* __APPLE__ */

// Warning: ALmixer callbacks may occur on a background thread.
// Rule: Never call ALmixer functions from within a callback background thread.
// Generally it is a better idea to schedule the Lua callback to happen on the main thread.
static void Internal_SoundFinishedCallback(ALint which_channel, ALuint al_source, ALmixer_Data* almixer_data, ALboolean finished_naturally, void* user_data)
{
	Rtt::PlatformOpenALPlayer* openal_player = (Rtt::PlatformOpenALPlayer*)user_data;
	openal_player->NotificationCallback((int)which_channel, (unsigned int)al_source, almixer_data, (bool)finished_naturally);
}

#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
// Simulator and Debug builds only: a play that asked ALmixer to pick a channel (-1)
// fails silently when every unreserved channel is busy, so say so in the console.
static void Internal_WarnIfNoFreeChannel(LuaHashMap* map_of_data_to_file_names, ALmixer_Data* almixer_data, int requested_channel)
{
	if ( -1 != requested_channel || NULL == almixer_data )
	{
		return;
	}
	// A total of 0 or less means ALmixer is uninitialised or in an audio interruption: the play fails and the free count reads 0, but no channel is in use.
	ALint total_channels = ALmixer_CountTotalChannels();
	if ( total_channels <= 0 || 0 != ALmixer_CountUnreservedFreeChannels() )
	{
		return;
	}
	ALint reserved_channels = ALmixer_CountReservedChannels();
	const char* file_path = NULL;
	if ( LuaHashMap_ExistsKeyPointer(map_of_data_to_file_names, almixer_data) )
	{
		file_path = LuaHashMap_GetValueStringForKeyPointer(map_of_data_to_file_names, almixer_data);
	}
	if ( NULL != file_path )
	{
		const char* base_name = file_path;
		for ( const char* c = file_path; '\0' != *c; ++c )
		{
			if ( '/' == *c || '\\' == *c )
			{
				base_name = c + 1;
			}
		}
		Rtt_TRACE_SIM(( "WARNING: audio.play() found no free channel for \"%s\" (%d channels, %d reserved, all in use). The sound was not played.\n", base_name, (int)total_channels, (int)reserved_channels ));
	}
	else
	{
		// Streams loaded with audio.loadStream are not in the name map.
		Rtt_TRACE_SIM(( "WARNING: audio.play() found no free channel for a stream (%d channels, %d reserved, all in use). The sound was not played.\n", (int)total_channels, (int)reserved_channels ));
	}
}
#endif

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------


const char ALmixerSoundCompletionEvent::kName[] = "audio";

// local event

ALmixerSoundCompletionEvent::ALmixerSoundCompletionEvent()
	:
	whichChannel( -1 ), // add 1 to convert from ALmixer starts arrays at 0 to Lua starts arrays at 1
	alSource( 0 ),
	almixerData( NULL ),
	finishedNaturally( false )/*,
	platformALmixerPlaybackFinishedCallback( NULL )*/
{		
}

// Bug:5724. There seems to be a race condition bug with the callback system.
// Our workaround is to take ownership of the platform notifier and delete when the event is destroyed.
ALmixerSoundCompletionEvent::~ALmixerSoundCompletionEvent()
{
//	Rtt_DELETE( platformALmixerPlaybackFinishedCallback );
}

ALmixerSoundCompletionEvent::ALmixerSoundCompletionEvent(int which_channel, unsigned int al_source, ALmixer_Data* almixer_data, bool finished_naturally )//, PlatformALmixerPlaybackFinishedCallback* callback_notifier)
	:	
	whichChannel( which_channel + 1 ), // add 1 to convert from ALmixer starts arrays at 0 to Lua starts arrays at 1
	alSource( al_source ),
	almixerData( almixer_data ),
	finishedNaturally( finished_naturally )/*,
	platformALmixerPlaybackFinishedCallback( callback_notifier )*/
{

}

void ALmixerSoundCompletionEvent::SetProperties(int which_channel, unsigned int al_source, ALmixer_Data* almixer_data, bool finished_naturally )//, PlatformALmixerPlaybackFinishedCallback* callback_notifier)
{
	whichChannel = which_channel + 1; // add 1 to convert from ALmixer starts arrays at 0 to Lua starts arrays at 1
	alSource = al_source;
	almixerData = almixer_data;
	finishedNaturally = finished_naturally;
//	platformALmixerPlaybackFinishedCallback = callback_notifier;
}

const char*
ALmixerSoundCompletionEvent::Name() const
{
	return Self::kName;
}

int
ALmixerSoundCompletionEvent::Push( lua_State *L ) const
{
	if ( Rtt_VERIFY( Super::Push( L ) ) )
	{
		lua_pushinteger( L, whichChannel );
		lua_setfield( L, -2, "channel" );

		lua_pushinteger( L, alSource );
		lua_setfield( L, -2, "source" );

		lua_pushlightuserdata( L, almixerData );
		lua_setfield( L, -2, "handle" );

		lua_pushboolean( L, finishedNaturally );
		lua_setfield( L, -2, "completed" );

		// Future phases might relate to "fade"
		lua_pushstring( L, "stopped" );
		lua_setfield( L, -2, "phase" );
	}
	return 1;
}

// ----------------------------------------------------------------------------

PlatformALmixerPlaybackFinishedCallback::PlatformALmixerPlaybackFinishedCallback( const ResourceHandle<lua_State> & handle )
:	PlatformNotifier( handle )
{
}

PlatformALmixerPlaybackFinishedCallback::~PlatformALmixerPlaybackFinishedCallback()
{
}

// ----------------------------------------------------------------------------

PlatformOpenALPlayer::PlatformOpenALPlayer()
:	numberOfChannels( kOpenALPlayerDefaultNumberOfSources ),
	isInitialized( false ),
	isSuspended( false ),
	mapOfLoadedFileNamesToData(NULL),
	mapOfLoadedDataToFileNames(NULL),
	mapOfLoadedDataToReferenceCountNumber(NULL),
	isPausedForFocus( false ),
	focusDuckFactor( 1.0f ),
	appMasterVolume( 1.0f ),
	useAudioSessionInitializationFailureToAbortEndInterruption(true), // iOS 4/5 need this on
	notifier( NULL ),
	pendingFreeDrainQueued( false )
{
	if ( 0 != s_maxSources )
	{
		numberOfChannels = s_maxSources;
		s_maxSources = 0;
	}
	const unsigned int default_array_length = kOpenALPlayerDefaultNumberOfSources;
	const unsigned int array_length = std::max( numberOfChannels, default_array_length );
	arrayOfChannelToLuaCallbacks.reset( new int[array_length] );
	arrayOfChannelStatesForInterruption.reset( new int[array_length]() );
	channelBusy.reset( new std::atomic_flag[array_length] );
	arrayOfHaltedChannels.reset( new int[array_length] );

	// It's possible that InitializeOpenALPlayer() is never called 
	// by the time RuntimeWillTerminate() is called in which case we have
	// uninitialized variables being accessed, so we make sure to init them
	// to NULL.
	InitializeCallbacks();
}

PlatformOpenALPlayer::~PlatformOpenALPlayer()
{
	QuitOpenALPlayer();
}


static PlatformOpenALPlayer *sOpenALPlayer = NULL;
static int sRefCount = 0;

const float PlatformOpenALPlayer::kFocusDuckFactor = 0.2f;

class PendingFreeDrainTask : public Task
{
	public:
		PendingFreeDrainTask( unsigned int drain_token ) : Task(), fDrainToken( drain_token ) {}

	public:
		virtual void operator()( Scheduler& sender );

	private:
		unsigned int fDrainToken;
};

#ifdef ALMIXER_MACOS
static std::atomic<bool> sReleaseDeletedBuffersQueued( false );

class ReleaseDeletedBuffersTask : public Task
{
	public:
		virtual void operator()( Scheduler& sender );
};

static void
AppendReleaseDeletedBuffers( Scheduler& scheduler )
{
	if ( ! sReleaseDeletedBuffersQueued.exchange( true ) )
	{
		scheduler.Append( Rtt_NEW( scheduler.GetOwner().Allocator(), ReleaseDeletedBuffersTask ) );
	}
}

void
ReleaseDeletedBuffersTask::operator()( Scheduler& sender )
{
	sReleaseDeletedBuffersQueued = false;
	if ( ALmixer_ReleaseDeletedBuffers() )
	{
		AppendReleaseDeletedBuffers( sender );
	}
}
#endif

void
PendingFreeDrainTask::operator()( Scheduler& sender )
{
	PlatformOpenALPlayer* player = PlatformOpenALPlayer::SharedInstance();
	ALuint next_drain_token = 0;
	player->pendingFreeDrainQueued = false;
	if ( ALmixer_FreePendingData( fDrainToken, AL_FALSE, &next_drain_token ) )
	{
		player->AppendPendingFreeDrain( sender, next_drain_token );
	}
#ifdef ALMIXER_MACOS
	AppendReleaseDeletedBuffers( sender );
#endif
}

static void
Internal_ForceFreePendingData()
{
	ALuint next_drain_token = 0;
	ALmixer_FreePendingData( 0, AL_TRUE, &next_drain_token );
}

void
PlatformOpenALPlayer::RuntimeWillTerminate( const Runtime& sender )
{
//	lua_State *L = sender.VMContext().L();

	// Find all channels used by this Runtime instance
	for ( unsigned int i = 0; i < numberOfChannels; i++ )
	{
		//PlatformALmixerPlaybackFinishedCallback *callback = arrayOfChannelToLuaCallbacks[i];
		int callback = SwapChannelCallback( (int)i, LUA_NOREF );
		if ( LUA_NOREF != callback )
		{
		//	lua_State *callbackL = callback->GetLuaState();

			// Channel is used by Runtime if the L states match
		//	if ( callbackL == L )
			{
				// Remove callback *before* calling StopChannel,
				// b/c the latter triggers notification to the callback
			//	arrayOfChannelToLuaCallbacks[i] = NULL;
			//	Rtt_DELETE( callback );
				
				// Ensure audio does not continue to play for this Runtime.
				StopChannel( i );
			}
		}
	}
	Internal_ForceFreePendingData();
	pendingFreeDrainQueued = false;
#ifdef ALMIXER_MACOS
	sReleaseDeletedBuffersQueued = false;
#endif
	ResetFocusState();
}

bool
PlatformOpenALPlayer::IsInitialized() const
{
	return isInitialized;
}

void
PlatformOpenALPlayer::InitializeCallbacks()
{
	for(unsigned int i=0; i<numberOfChannels; i++)
	{
		arrayOfChannelToLuaCallbacks[i] = LUA_NOREF;//NULL;

		channelBusy[i].clear();
	}
}

#ifdef USE_STATIC_MIXER
static bool sQuitAtExitRegistered = false;

static void
QuitAudioAtExit()
{
	ALmixer_Quit();
}
#endif

bool
PlatformOpenALPlayer::InitializeOpenALPlayer()
{
	// Don't reinitialize
	if(true == isInitialized)
	{
		return true;
	}
	
	/* AudioSession stuff is only for iOS.
	 */
	PlatformAudioSessionManager* audioSessionMananger = PlatformAudioSessionManager::SharedInstance();
#if (TARGET_OS_IOS == 1)
	// On iOS, the OpenAL way of setting the frequency has no effect and we must set a special setting via AudioSession Services
	((IPhoneAudioSessionManager*)(audioSessionMananger))->SetProperty(kAudioSessionProperty_PreferredHardwareSampleRate, (Float64)s_playerFrequency);

#endif
	unsigned int frequency = s_playerFrequency;
#ifdef Rtt_ANDROID_ENV
	NativeToJavaBridge::OnAudioEnabled();
	ALmixer_SetIdlePauseDelay( s_idlePauseEnabled ? kIdlePauseSilenceMilliseconds : 0 );
	// With no audioPlayFrequency key in config.lua, open the output at the device's native rate.
	bool uses_native_rate = false;
	if ( ! s_playerFrequencyConfigured )
	{
		std::vector<int> settings;
		NativeToJavaBridge::getAudioOutputSettings( settings );
		if ( ! settings.empty() && settings[0] >= 44100 && settings[0] <= 48000 )
		{
			frequency = settings[0];
			uses_native_rate = true;
		}
	}
	if ( Internal_WriteAudioConfig( Internal_UsesOboeOutput( uses_native_rate, android_get_device_api_level() ) ) )
	{
		ALmixer_SetDisconnectRecovery( AL_TRUE );
	}
#endif
	audioSessionMananger->SetAudioSessionActive(true);
	
#ifdef __APPLE__
	if( numberOfChannels > kOpenALPlayerDefaultNumberOfSources )
	{
		Internal_RaiseMixerBusses( numberOfChannels );
	}
#endif
	ALboolean did_init = ALmixer_Init(frequency, numberOfChannels, 0);
	if( did_init && kOpenALPlayerDefaultNumberOfSources != numberOfChannels && ! Internal_HasSourceForEveryChannel( numberOfChannels ) )
	{
		ALmixer_Quit();
		did_init = AL_FALSE;
	}
	if( ! did_init && kOpenALPlayerDefaultNumberOfSources != numberOfChannels )
	{
		const unsigned int requested_channels = numberOfChannels;
		numberOfChannels = kOpenALPlayerDefaultNumberOfSources;
		InitializeCallbacks();
		Rtt_LogException( "WARNING: could not create %u audio channels; using %u.\n", requested_channels, numberOfChannels );
		did_init = ALmixer_Init(frequency, numberOfChannels, 0);
	}
	// Windows users may not have sound cards	
//	Rtt_ASSERT( AL_TRUE == did_init );

	isInitialized = did_init;
	
	if(false == isInitialized)
	{
		return isInitialized;
	}

#ifdef USE_STATIC_MIXER
	// Audio must quit before exit() destroys OpenAL's static locks.
	if( ! sQuitAtExitRegistered )
	{
		atexit( QuitAudioAtExit );
		sQuitAtExitRegistered = true;
	}
#endif
	
	ALmixer_SetPlaybackFinishedCallback(Internal_SoundFinishedCallback, this);
	InitializeCallbacks();
		
	mapOfLoadedFileNamesToData = LuaHashMap_Create();
	mapOfLoadedDataToFileNames = LuaHashMap_CreateShare(mapOfLoadedFileNamesToData);
	mapOfLoadedDataToReferenceCountNumber = LuaHashMap_CreateShare(mapOfLoadedFileNamesToData);

	// Initialize the interruption array just for good measure.
	for( unsigned int i=0; i<numberOfChannels; i++ )
	{
		arrayOfChannelStatesForInterruption[i] = 0;
	}
	
	return isInitialized;
}
	
bool
PlatformOpenALPlayer::InitializeOpenALPlayer() const
{
	PlatformOpenALPlayer* player = const_cast<PlatformOpenALPlayer*>(this);
	return player->InitializeOpenALPlayer();
}

void
PlatformOpenALPlayer::QuitOpenALPlayer()
{
	if(false == isInitialized)
	{
		return;
	}
	
	PlatformAudioSessionManager::Destroy();

	// When ALmixer_Quits, Halt is called on all channels and callbacks are still invoked for final cleanups.
	// However, this is a problem for us because we have hooks into the Lua scripts.
	// It is possible that the lua state is already destroyed in which case a callback into Lua will cause problems.
	// So we need to do something to make sure Lua isn't called back into.
	// I could disable ALmixer callbacks entirely here, but thinking about long term planning for automatically 
	// managing memory for ALmixer_Data, we need the callback system to monitor data exit points.
	// So I am hesistant to disable callbacks.
	// Alternatively, I can delete the callback mappings and check for NULL.
	// But I need to state that this problem may be worse than that. The problem is I need to really shut down 
	// before the Lua state is destroyed because callbacks happen on a background thread. There is a potential
	// race condition that will allow a sound to finish playing and trigger a callback while the similator is in
	// relaunching transition.
/*
	for(unsigned int i=0; i<numberOfChannels; i++)
	{
		Rtt_DELETE( arrayOfChannelToLuaCallbacks[i] );
		arrayOfChannelToLuaCallbacks[i] = NULL; // Set to NULL to try to avoid asynchronus issues on bad pointers.
	}
*/
	ALmixer_Quit();
	
	// ALmixer cleans up all the audio data so we can just free the map
	LuaHashMap_FreeShare(mapOfLoadedFileNamesToData);
	mapOfLoadedFileNamesToData = NULL;
	LuaHashMap_FreeShare(mapOfLoadedDataToFileNames);
	mapOfLoadedDataToFileNames = NULL;
	LuaHashMap_Free(mapOfLoadedDataToReferenceCountNumber);
	mapOfLoadedDataToReferenceCountNumber = NULL;

	isInitialized = false;

	AttachNotifier( NULL );
}

PlatformOpenALPlayer *
PlatformOpenALPlayer::RetainInstance()
{
	if ( NULL == sOpenALPlayer )
	{
		sOpenALPlayer = new PlatformOpenALPlayer;
	}
	else
	{
#ifdef USE_STATIC_MIXER
		const bool starts_clean = ( 0 == sRefCount );
		if ( starts_clean )
		{
			// Ending the interruption can already halt channels, and their callbacks belong to a closed Lua state.
			for ( unsigned int i = 0; i < sOpenALPlayer->numberOfChannels; i++ )
			{
				sOpenALPlayer->SwapChannelCallback( (int)i, LUA_NOREF );
			}
		}
		ALmixer_EndInterruption();
		if ( starts_clean )
		{
			ALmixer_HaltChannel( -1 );
			// A channel keeps its volumes after its sound ends, and the new run's first sounds take these channels.
			ALmixer_SetMinVolumeChannel( -1, 0.0f );
			ALmixer_SetMaxVolumeChannel( -1, 1.0f );
			ALmixer_SetVolumeChannel( -1, 1.0f );
			sOpenALPlayer->isSuspended = false;
			// Only after the halt: a channel that ends lowers its group's channel count.
			ALmixer_ResetGroups();
			sOpenALPlayer->audioGroups = AudioGroups();
		}
		Internal_ForceFreePendingData();
		// The last runtime may have ended ducked while suspended, when the master gain could not be written.
		sOpenALPlayer->RestoreFromFocusDuck();
#endif
	}
	++sRefCount;

	return sOpenALPlayer;
}

void 
PlatformOpenALPlayer::ReleaseInstance()
{
	if ( NULL != sOpenALPlayer )
	{
		if ( --sRefCount <= 0 )
		{
#ifndef USE_STATIC_MIXER
			delete sOpenALPlayer;
			sOpenALPlayer = NULL;
#endif
			sRefCount = 0;
		}
	}
}

PlatformOpenALPlayer *
PlatformOpenALPlayer::SharedInstance()
{
	return sOpenALPlayer;
}

void 
PlatformOpenALPlayer::SetFrequency( unsigned int play_frequency )
{
	// Note: For performance reasons, I do not re-init ALmixer.
	// Instead, the assumption is ALmixer is not already init because the user specifies it in a config file.
	// That means setting will have no effect until the next time ALmixer is reinitialized.
	s_playerFrequency = play_frequency;
}

void 
PlatformOpenALPlayer::SetIdlePauseEnabled( bool enabled )
{
	s_idlePauseEnabled = enabled;
}

void
PlatformOpenALPlayer::SetFrequencyConfigured( bool configured )
{
	s_playerFrequencyConfigured = configured;
}

#ifdef Rtt_ANDROID_ENV
void
PlatformOpenALPlayer::SetAudioConfigDirectory( const char* directory )
{
	s_audioConfigDirectory = directory ? directory : "";
}
#endif


void 
PlatformOpenALPlayer::SetMaxSources( unsigned int max_sources )
{
	const int requested_sources = (int)max_sources;
	if ( requested_sources < 0 )
	{
		Internal_WarnMaxSourcesOutOfRange( requested_sources, kOpenALPlayerDefaultNumberOfSources );
		s_maxSources = 0;
	}
	else if ( max_sources > kMaxSourcesCap )
	{
		Internal_WarnMaxSourcesOutOfRange( requested_sources, kMaxSourcesCap );
		s_maxSources = kMaxSourcesCap;
	}
	else
	{
		s_maxSources = max_sources;
	}
}

void
PlatformOpenALPlayer::AttachNotifier( PlatformNotifier* pnotifier )
{
	if ( notifier != pnotifier )
	{
		Rtt_DELETE( notifier );
	}

	notifier = pnotifier;
}

void
PlatformOpenALPlayer::SetChannelCallback( lua_State* L, int channel, int userCallback )
{
	Rtt_ASSERT( notifier );

	if ( channel >= 0 )
	{
		userCallback = SwapChannelCallback( channel, userCallback );
	}

	lua_unref( L, userCallback );
}

ALmixer_Data* 
PlatformOpenALPlayer::LoadAll( const char* file_path )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	// If the user has already loaded the data, don't load it again, but return the cached pointer.
	ALmixer_Data* ret_data = RetainCachedData(file_path);
	if(NULL != ret_data)
	{
		return ret_data;
	}
	ret_data = ALmixer_LoadAll(file_path, false);
	if(NULL != ret_data)
	{
		CacheLoadedData(file_path, ret_data);
	}
	return ret_data;
}

ALmixer_Data* 
PlatformOpenALPlayer::LoadCompressed( const char* file_path )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	const std::string cache_key = std::string(kCompressedCacheKeyMarker) + file_path;
	ALmixer_Data* ret_data = RetainCachedData(cache_key.c_str());
	if(NULL != ret_data)
	{
		return ret_data;
	}
	ret_data = ALmixer_LoadCompressed(file_path);
	if(NULL == ret_data)
	{
		Rtt_TRACE_SIM(( "WARNING: audio.loadSound() could not keep \"%s\" compressed (%s); loading it as a plain sound.\n", file_path, ALmixer_GetError() ));
		return LoadAll(file_path);
	}
	CacheLoadedData(cache_key.c_str(), ret_data);
	return ret_data;
}

ALmixer_Data* 
PlatformOpenALPlayer::RetainCachedData( const char* cache_key )
{
	LuaHashMapIterator filename_iterator = LuaHashMap_GetIteratorForKeyString(mapOfLoadedFileNamesToData, cache_key);
	if(LuaHashMap_IteratorIsNotFound(&filename_iterator))
	{
		return NULL;
	}
	ALmixer_Data* ret_data = (ALmixer_Data*)LuaHashMap_GetCachedValuePointerAtIterator(&filename_iterator);
	lua_Integer refcount = LuaHashMap_GetValueIntegerForKeyPointer(mapOfLoadedDataToReferenceCountNumber, ret_data);
	LuaHashMap_SetValueIntegerForKeyPointer(mapOfLoadedDataToReferenceCountNumber, refcount+1, ret_data);
	return ret_data;
}

void 
PlatformOpenALPlayer::CacheLoadedData( const char* cache_key, ALmixer_Data* almixer_data )
{
	LuaHashMap_SetValuePointerForKeyString(mapOfLoadedFileNamesToData, almixer_data, cache_key);
	LuaHashMap_SetValueStringForKeyPointer(mapOfLoadedDataToFileNames, cache_key, almixer_data);
	lua_Integer refcount = LuaHashMap_GetValueIntegerForKeyPointer(mapOfLoadedDataToReferenceCountNumber, almixer_data);
	LuaHashMap_SetValueIntegerForKeyPointer(mapOfLoadedDataToReferenceCountNumber, refcount+1, almixer_data);
}

// Note: Don't cache files in mapOfLoadedFiles for LoadStream because we permit multiple unique instances for streams.
ALmixer_Data* 
PlatformOpenALPlayer::LoadStream( const char* file_path, unsigned int buffer_size, unsigned int max_queue_buffers, unsigned int number_of_startup_buffers, unsigned int number_of_buffers_to_queue_per_update_pass )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	if(0 == buffer_size)
	{
		buffer_size = ALMIXER_DEFAULT_BUFFERSIZE;
	}
	if(0 == max_queue_buffers)
	{
		max_queue_buffers = ALMIXER_DEFAULT_QUEUE_BUFFERS;
	}
	if(0 == number_of_startup_buffers)
	{
		number_of_startup_buffers = ALMIXER_DEFAULT_STARTUP_BUFFERS;
	}
	if(0 == number_of_buffers_to_queue_per_update_pass)
	{
		number_of_buffers_to_queue_per_update_pass = ALMIXER_DEFAULT_BUFFERS_TO_QUEUE_PER_UPDATE_PASS;
	}
	
	ALmixer_Data* ret_data = ALmixer_LoadStream(file_path, buffer_size, max_queue_buffers, number_of_startup_buffers, number_of_buffers_to_queue_per_update_pass, false);
	// If the audio data is predecoded, we can treat it like a LoadSound and exploit some additional optimizations that come with it.
	if(ALmixer_IsPredecoded(ret_data))
	{
		// Put the data in the hash maps so we can do quick look ups and caching
		CacheLoadedData(file_path, ret_data);
	}
	return ret_data;
}

void 
PlatformOpenALPlayer::FreeData( ALmixer_Data* almixer_data )
{
	if(NULL == almixer_data)
	{
		return;
	}
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	// If this was LoadAll, then we need to remove it from the map if the ref count is 0.
	if(ALmixer_IsPredecoded(almixer_data))
	{
		if(LuaHashMap_ExistsKeyPointer(mapOfLoadedDataToFileNames, almixer_data))
		{
			lua_Integer refcount = LuaHashMap_GetValueIntegerForKeyPointer(mapOfLoadedDataToReferenceCountNumber, almixer_data);
			Rtt_ASSERT(refcount > 0);
			if(1 == refcount)
			{
				// Remember that the life of file_name is controlled by mapOfLoadedDataToFileNames so only remove that entry from mapOfLoadedDataToFileNames after we are done using that pointer.
				const char* file_name = LuaHashMap_GetValueStringForKeyPointer(mapOfLoadedDataToFileNames, almixer_data);
				LuaHashMap_RemoveKeyString(mapOfLoadedFileNamesToData, file_name);
				LuaHashMap_RemoveKeyPointer(mapOfLoadedDataToFileNames, almixer_data);
				LuaHashMap_RemoveKeyPointer(mapOfLoadedDataToReferenceCountNumber, almixer_data);
				StopAndFreeData(almixer_data);
			}
			else
			{
				LuaHashMap_SetValueIntegerForKeyPointer(mapOfLoadedDataToReferenceCountNumber, refcount-1, almixer_data);
			}
			
		}
		else
		{
			// User has probably double freed the data.
			Rtt_TRACE_SIM(("Error: Over-disposing of the same audio data"));
		}
	}
	else
	{
		// LoadStream always needs to be freed
		if(ALMIXER_DISPOSE_ALREADY_PENDING == StopAndFreeData(almixer_data))
		{
			Rtt_TRACE_SIM(("Error: Over-disposing of the same audio data"));
		}
	}
}

int
PlatformOpenALPlayer::StopAndFreeData( ALmixer_Data* almixer_data )
{
	ALint number_of_halted_channels = 0;
	ALuint drain_token = 0;
	ALmixer_DisposeStatus status = ALmixer_StopAndFreeData( almixer_data, arrayOfHaltedChannels.get(), &number_of_halted_channels, &drain_token );
	if ( ALMIXER_DISPOSE_PENDING == status )
	{
		for ( ALint i = 0; i < number_of_halted_channels; i++ )
		{
			DropChannelFromFocusRecord( arrayOfHaltedChannels[i] );
		}
		AppendPendingFreeDrain( drain_token );
	}
#ifdef ALMIXER_MACOS
	else
	{
		lua_State* L = ( NULL != notifier ) ? notifier->GetLuaState() : NULL;
		if ( NULL != L )
		{
			AppendReleaseDeletedBuffers( LuaContext::GetRuntime( L )->GetScheduler() );
		}
	}
#endif
	return status;
}

void
PlatformOpenALPlayer::AppendPendingFreeDrain( unsigned int drain_token )
{
	lua_State* L = ( NULL != notifier ) ? notifier->GetLuaState() : NULL;
	if ( NULL != L )
	{
		AppendPendingFreeDrain( LuaContext::GetRuntime( L )->GetScheduler(), drain_token );
	}
}

void
PlatformOpenALPlayer::AppendPendingFreeDrain( Scheduler& scheduler, unsigned int drain_token )
{
	if ( ! pendingFreeDrainQueued.exchange( true ) )
	{
		scheduler.Append( Rtt_NEW( scheduler.GetOwner().Allocator(), PendingFreeDrainTask( drain_token ) ) );
	}
}

int
PlatformOpenALPlayer::GetTotalTime( ALmixer_Data* almixer_data ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetTotalTime(almixer_data);
}
	
	
int 
PlatformOpenALPlayer::ReserveChannels( int number_of_reserve_channels )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_ReserveChannels(number_of_reserve_channels);
}

int 
PlatformOpenALPlayer::PlayChannelTimed( int which_channel, ALmixer_Data* almixer_data, int number_of_loops, int number_of_milliseconds )//, PlatformALmixerPlaybackFinishedCallback *callback )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	int selected_channel = ALmixer_PlayChannelTimed(which_channel, almixer_data, number_of_loops, number_of_milliseconds);
	if ( selected_channel >= 0 )
	{
		DropChannelFromFocusRecord( selected_channel );
	}/*
	if(selected_channel >= 0)
	{
		// Cleanup any old callback
		PlatformALmixerPlaybackFinishedCallback *oldCallback = arrayOfChannelToLuaCallbacks[selected_channel];
		if ( oldCallback )
		{
			Rtt_DELETE( oldCallback );
		}

		arrayOfChannelToLuaCallbacks[selected_channel] = callback;
	}
	else
	{
		Rtt_DELETE( callback );
	}*/
#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
	if ( selected_channel < 0 )
	{
		Internal_WarnIfNoFreeChannel(mapOfLoadedDataToFileNames, almixer_data, which_channel);
	}
#endif

	return selected_channel;
}

int
PlatformOpenALPlayer::PlayChannelTimedWithOptions( int which_channel, ALmixer_Data* almixer_data, int number_of_loops, int number_of_milliseconds, const ALmixer_PlayOptions* options )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	int selected_channel = ALmixer_PlayChannelTimedWithOptions(which_channel, almixer_data, number_of_loops, number_of_milliseconds, options);
	if ( selected_channel >= 0 )
	{
		DropChannelFromFocusRecord( selected_channel );
	}
#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
	if ( selected_channel < 0 )
	{
		Internal_WarnIfNoFreeChannel(mapOfLoadedDataToFileNames, almixer_data, which_channel);
	}
#endif

	return selected_channel;
}

int 
PlatformOpenALPlayer::PauseChannel( int which_channel )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	DropChannelFromFocusRecord( which_channel );
	return ALmixer_PauseChannel(which_channel);
}

int 
PlatformOpenALPlayer::ResumeChannel( int which_channel )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	DropChannelFromFocusRecord( which_channel );
	return ALmixer_ResumeChannel(which_channel);
}

int 
PlatformOpenALPlayer::StopChannel( int which_channel )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	DropChannelFromFocusRecord( which_channel );
	return ALmixer_HaltChannel(which_channel);
}
	
unsigned int 
PlatformOpenALPlayer::GetSourceFromChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	// ALmixer will return an available source if you pass less than 0. In our case, we just want a failure value.
	if( which_channel < 0 )
	{
		return 0;
	}
	else
	{
		return ALmixer_GetSource( which_channel );
	}
}

int 
PlatformOpenALPlayer::GetChannelFromSource( unsigned int al_source ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	// ALmixer will return an available channel if you pass 0. In our case, we just want a failure value.
	if( 0 == al_source )
	{
		return -1;
	}
	else
	{
		return ALmixer_GetChannel( al_source );
	}
}
	
int 
PlatformOpenALPlayer::FindFreeChannel( int start_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_FindFreeChannel( start_channel );
}

bool
PlatformOpenALPlayer::RewindData( ALmixer_Data* almixer_data )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return (bool)ALmixer_RewindData( almixer_data );
}
	
bool
PlatformOpenALPlayer::SeekData( ALmixer_Data* almixer_data, unsigned int number_of_milliseconds )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return (bool)ALmixer_SeekData( almixer_data, number_of_milliseconds );
}

int
PlatformOpenALPlayer::SeekChannel( int which_channel, unsigned int number_of_milliseconds )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SeekChannel( which_channel, number_of_milliseconds );
}

int
PlatformOpenALPlayer::RewindChannel( int which_channel )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_RewindChannel( which_channel );
}

int
PlatformOpenALPlayer::IsActiveChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_IsActiveChannel( which_channel );
}

int
PlatformOpenALPlayer::IsActiveSource( unsigned int al_source ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_IsActiveSource( al_source );
}
	
int
PlatformOpenALPlayer::IsPlayingChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_IsPlayingChannel( which_channel );
}

int
PlatformOpenALPlayer::IsPlayingSource( unsigned int al_source ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_IsPlayingSource( al_source );
}

int
PlatformOpenALPlayer::IsPausedChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_IsPausedChannel( which_channel );
}

int
PlatformOpenALPlayer::IsPausedSource( unsigned int al_source ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_IsPausedSource( al_source );
}

unsigned int
PlatformOpenALPlayer::CountAllFreeChannels() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_CountAllFreeChannels();
}

unsigned int
PlatformOpenALPlayer::CountUnreservedFreeChannels() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_CountUnreservedFreeChannels();
}
	
unsigned int
PlatformOpenALPlayer::CountAllUsedChannels() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_CountAllUsedChannels();
}
	
unsigned int
PlatformOpenALPlayer::CountUnreservedUsedChannels() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_CountUnreservedUsedChannels();
}
	
unsigned int
PlatformOpenALPlayer::CountTotalChannels() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_CountTotalChannels();
}

unsigned int
PlatformOpenALPlayer::CountReservedChannels() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_CountReservedChannels();
}

int 
PlatformOpenALPlayer::ExpireChannel( int which_channel, int number_of_milliseconds )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_ExpireChannel(which_channel, number_of_milliseconds);
}

int 
PlatformOpenALPlayer::FadeInChannelTimed( int which_channel, ALmixer_Data* almixer_data, int number_of_loops, unsigned int fade_ticks, unsigned int expire_ticks )//, PlatformALmixerPlaybackFinishedCallback *callback )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	int selected_channel = ALmixer_FadeInChannelTimed(which_channel, almixer_data, number_of_loops, fade_ticks, expire_ticks);
	if ( selected_channel >= 0 )
	{
		DropChannelFromFocusRecord( selected_channel );
	}
/*
	if(selected_channel >= 0)
	{
		// Cleanup any old callback
		PlatformALmixerPlaybackFinishedCallback *oldCallback = arrayOfChannelToLuaCallbacks[selected_channel];
		if ( oldCallback )
		{
			Rtt_DELETE( oldCallback );
		}

		arrayOfChannelToLuaCallbacks[selected_channel] = callback;
	}
	else
	{
		Rtt_DELETE( callback );
	}*/
#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
	if ( selected_channel < 0 )
	{
		Internal_WarnIfNoFreeChannel(mapOfLoadedDataToFileNames, almixer_data, which_channel);
	}
#endif

	return selected_channel;
}
	
int
PlatformOpenALPlayer::FadeInChannelTimedWithOptions( int which_channel, ALmixer_Data* almixer_data, int number_of_loops, unsigned int fade_ticks, unsigned int expire_ticks, const ALmixer_PlayOptions* options )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	int selected_channel = ALmixer_FadeInChannelTimedWithOptions(which_channel, almixer_data, number_of_loops, fade_ticks, expire_ticks, options);
	if ( selected_channel >= 0 )
	{
		DropChannelFromFocusRecord( selected_channel );
	}
#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
	if ( selected_channel < 0 )
	{
		Internal_WarnIfNoFreeChannel(mapOfLoadedDataToFileNames, almixer_data, which_channel);
	}
#endif

	return selected_channel;
}
	
int 
PlatformOpenALPlayer::FadeOutChannel( int which_channel, unsigned int fade_ticks )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_FadeOutChannel(which_channel, fade_ticks);
}
	
int 
PlatformOpenALPlayer::FadeChannel( int which_channel, unsigned int fade_ticks, float to_volume )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_FadeChannel(which_channel, fade_ticks, to_volume);
}
	
bool 
PlatformOpenALPlayer::SetVolumeChannel( int which_channel, float new_volume )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetVolumeChannel( which_channel, new_volume );
}

float 
PlatformOpenALPlayer::GetVolumeChannel(  int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetVolumeChannel( which_channel );
}

bool
PlatformOpenALPlayer::SetPitchChannel( int which_channel, float new_pitch )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetPitchChannel( which_channel, new_pitch );
}

float
PlatformOpenALPlayer::GetPitchChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetPitchChannel( which_channel );
}

bool
PlatformOpenALPlayer::SetPanChannel( int which_channel, float new_pan )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetPanChannel( which_channel, new_pan );
}

float
PlatformOpenALPlayer::GetPanChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetPanChannel( which_channel );
}

int
PlatformOpenALPlayer::GetPositionChannel( int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetPositionChannel( which_channel );
}
	
bool 
PlatformOpenALPlayer::SetMaxVolumeChannel( int which_channel, float new_volume )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetMaxVolumeChannel( which_channel, new_volume );
}

float 
PlatformOpenALPlayer::GetMaxVolumeChannel(  int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetMaxVolumeChannel( which_channel );
}
	
bool 
PlatformOpenALPlayer::SetMinVolumeChannel( int which_channel, float new_volume )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetMinVolumeChannel( which_channel, new_volume );
}

float 
PlatformOpenALPlayer::GetMinVolumeChannel(  int which_channel ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetMinVolumeChannel( which_channel );
}

static_assert( AudioGroups::kMaxGroups == ALMIXER_MAX_GROUPS, "audio group cap differs from ALmixer's" );
static_assert( AudioGroups::kMaxDuckRules == ALMIXER_MAX_DUCK_RULES, "duck rule cap differs from ALmixer's" );

bool
PlatformOpenALPlayer::SetGroupVolume( int group, float new_volume )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetGroupVolume( group, new_volume );
}

float
PlatformOpenALPlayer::GetGroupVolume( int group ) const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_GetGroupVolume( group );
}

bool
PlatformOpenALPlayer::SetDucking( int target, int by, float level, unsigned int attack_ms, unsigned int release_ms )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	return ALmixer_SetDucking( target, by, level, attack_ms, release_ms );
}

bool 
PlatformOpenALPlayer::SetMasterVolume( float new_volume )
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	if( 1.0f != focusDuckFactor )
	{
		appMasterVolume = new_volume;
		new_volume *= focusDuckFactor;
	}
#ifdef __APPLE__ // Ugly hack due to Apple's OpenAL bug. Setting 0 gain on listener is ignored
	if(new_volume == 0) new_volume = __FLT_MIN__;
#endif
	return ALmixer_SetMasterVolume(new_volume);
}

float 
PlatformOpenALPlayer::GetMasterVolume() const
{
	if( ! IsInitialized() )
	{
		InitializeOpenALPlayer();
	}
	if( 1.0f != focusDuckFactor )
	{
		return appMasterVolume;
	}
#ifdef __APPLE__ // Ugly hack due to Apple's OpenAL bug. Setting 0 gain on listener is ignored
	float ret = ALmixer_GetMasterVolume();
	if(ret == __FLT_MIN__) ret = 0;
	return ret;
#else
	return ALmixer_GetMasterVolume();
#endif
}

void 
PlatformOpenALPlayer::SuspendPlayer()
{
	// Ugh. In iOS 5.0, bug rdar://10929452 appeared for suspending/resuming.
	// This causes mediaserverd to crash when suspending/resuming between two different OpenAL apps.
	// Apple tells me they expect me to set the OpenAL context to NULL when backgrounding which may be part of the problem.
	// But we made a differentiation intentionally between Interruptions and Suspend because of bug rdar://10081775
	// In this latter bug, there is a race condition when you set the OpenAL context and try using it too soon resulting
	// in audio not playing.
	// But now we are stuck and must do a full interruption for backgrounding.
	BeginInterruption();
	isSuspended = true;
}
	
void 
PlatformOpenALPlayer::ResumePlayer()
{
	// Don't check for interruption because we may have manually started a fake interruption for SuspendPlayer.
	// Just call EndInterruption() and let it do the right thing.
	if( ! isSuspended )
	{
		return;
	}
	EndInterruption();
	isSuspended = false;
}

bool 
PlatformOpenALPlayer::IsPlayerSuspended() const
{
	return isSuspended;
}

void
PlatformOpenALPlayer::PauseChannelsForInterruption()
{
	for( unsigned int i=0; i<numberOfChannels; i++ )
	{
		// This will return 1 for playing, or 0 for other.
		// We currently don't need to distinguish between paused or stopped/inactive because we only need to resume playing channels later.
		arrayOfChannelStatesForInterruption[i] = ALmixer_IsPlayingChannel(i);
		if( 1 == arrayOfChannelStatesForInterruption[i] )
		{
			ALmixer_PauseChannel(i);
		}
	}
}
void
PlatformOpenALPlayer::ResumeChannelsForInterruption()
{
	// Assertion: PauseChannelsForInterruption was called and we are now resuming from it.
	
	for( unsigned int i=0; i<numberOfChannels; i++ )
	{
		// Resume only those channels we marked as playing; while focus is lost the gain resumes them instead.
		if( 1 != arrayOfChannelStatesForInterruption[i] )
		{
			continue;
		}
		if( isPausedForFocus )
		{
			channelsPausedForFocus.push_back( (int)i );
		}
		else
		{
			ALmixer_ResumeChannel(i);
		}
	}
}

unsigned int
PlatformOpenALPlayer::CountFocusChannels() const
{
	return numberOfChannels;
}

void
PlatformOpenALPlayer::PauseForFocusLoss()
{
	// A second loss keeps the channels of the first.
	if( isPausedForFocus )
	{
		return;
	}
	isPausedForFocus = true;
	if( ! IsInitialized() )
	{
		return;
	}
	for( unsigned int i=0, count=CountFocusChannels(); i<count; i++ )
	{
		if( 1 == ALmixer_IsPlayingChannel(i) )
		{
			ALmixer_PauseChannel(i);
			channelsPausedForFocus.push_back( (int)i );
		}
	}
}

void
PlatformOpenALPlayer::ResumeForFocusGain()
{
	if( ! isPausedForFocus )
	{
		return;
	}
	isPausedForFocus = false;
	for( size_t i=0; i<channelsPausedForFocus.size(); i++ )
	{
		ALmixer_ResumeChannel( channelsPausedForFocus[i] );
	}
	channelsPausedForFocus.clear();
}

void
PlatformOpenALPlayer::DuckForFocusLoss()
{
	// The master gain can be neither read nor written while suspended.
	if( 1.0f != focusDuckFactor || IsInInterruption() )
	{
		return;
	}
	appMasterVolume = GetMasterVolume();
	focusDuckFactor = kFocusDuckFactor;
	SetMasterVolume( appMasterVolume );
}

void
PlatformOpenALPlayer::RestoreFromFocusDuck()
{
	if( 1.0f == focusDuckFactor )
	{
		return;
	}
	const float duckFactor = focusDuckFactor;
	focusDuckFactor = 1.0f;
	// Stays ducked when the gain cannot be written (suspended), so a later call can restore it.
	if( ! SetMasterVolume( appMasterVolume ) )
	{
		focusDuckFactor = duckFactor;
	}
}

void
PlatformOpenALPlayer::DropChannelFromFocusRecord( int which_channel )
{
	// ALmixer treats every negative channel as all channels.
	if( which_channel < 0 )
	{
		channelsPausedForFocus.clear();
		return;
	}
	channelsPausedForFocus.erase( (std::remove)( channelsPausedForFocus.begin(), channelsPausedForFocus.end(), which_channel ), channelsPausedForFocus.end() );
}

void
PlatformOpenALPlayer::ResetFocusState()
{
	isPausedForFocus = false;
	channelsPausedForFocus.clear();
	RestoreFromFocusDuck();
}
void
PlatformOpenALPlayer::BeginInterruption()
{
	if( ! IsInitialized() )
	{
		return;
	}
	// If we are already in an interruption, it is too late to do anything as ALmixer is already disabled
	if ( 1 == ALmixer_IsInInterruption() )
	{
		return;
	}

	PauseChannelsForInterruption();
#if defined( Rtt_IPHONE_ENV ) || defined ( Rtt_MAC_ENV )
	// Workaround for Apple bug rdar://10081775
	// There is a race condition in iOS and Mac with setting the OpenAL context.
	// This causes our attempt to resume audio to sometimes later get clobbered and somehow the audio repauses.
	// Mac will probably never call this code because we decoupled Suspend/Resume from Interruptions, 
	// but just in case, Mac is included in this workaround too.
	// Update: These functions are no longer decoupled because of bug rdar://10929452 and are now run for both.
	// Mac suspend/resume is typically limited to builds and the menu so it probably isn't a huge problem for now.
	// MacApp might complicate this but we have no reason to suspend in MacApp at the moment.
	// Originally, we had this in the  EndInterruption, but my contact tells me the problem is actually in the setting
	// the context to NULL in the BeginInterruption and we are seeing the ripple effects on the other-side.
	// I was told it is better to put the sleep here. Also, it seems that we can use a smaller sleep value.
	// We used 60ms on the end and it failed 1/20 times, but here 15ms seems to work 21/21. I made it 20ms for superstitious reasons.
	usleep(20000); // Tom tested multiple values and found 10ms to fail but 15ms to work on an iPad 2 (iOS 5.1).
#endif

	ALmixer_BeginInterruption();

	// In a real interruption, the audio session is automatically set inactive,
	// but we use this for non-real interruptions and our manager needs to get explicitly set
	// to shadow the state correctly.
	PlatformAudioSessionManager::SharedInstance()->SetAudioSessionActive(false);
}

void 
PlatformOpenALPlayer::EndInterruption()
{
	if( ! IsInitialized() )
	{
		return;
	}
	
	bool is_success = PlatformAudioSessionManager::SharedInstance()->SetAudioSessionActive(true);
	
	// iOS 4/5 bug: A user leaving an app via notification center triggers a unnecessary resume/suspend event in Cocoa.
	// This event forces us to re-initialize the audio system on resume which seems to lead to breaking audio completely.
	// My theory is that Core Audio is trying to shutdown and reactivating OpenAL messes things up.
	// It turns out setting the Audio Session to active seems to always fail here so we might be able to use that as a workaround clue.
	// The problem is that setting the audio session to the currently set state (e.g. on when already on, off when already off) also triggers an error.
	// And since there is no GetActive() API, we can't know the state since Apple may change it for us on audio interruptions or 3rd party API calls may change the state behind our back. So relying on this flag too much will also cause problems. But in a single isolated case of an EndInterruption, this might just work.
	// iOS 6 seems to work with or without this workaround. I'm indecisive on whether to use this on iOS 6 or not because Apple does not really define clearly why AudioSessionSetActive would fail. For simplicity, I'm thinking we will keep the code base the same, but this API is available so we can toggle it as needed (e.g. in AppDelegate after testing for iOS version).
	/*
	radar://12022630 Core Audio breaks when leaving an app via Notification Center and then returning
	radar://12022774 Redundant WillResignActive/BecomeActive when leaving app via Notification Center
	radar://12022812 AudioSessionSetActive should not return errors if setting to false when already false
	radar://12022855 Need API: AudioSessionGetActive() to balance AudioSessionSetActive
	radar://12022872 Want Audio Session Interruptions to trigger for all events that require it
	radar://12022894 Want automatic handling for OpenAL/Core Audio interruptions like AVFoundation
	*/
	if( ! is_success && GetUseAudioSessionInitializationFailureToAbortEndInterruption() )
	{
		PlatformAudioSessionManager::SharedInstance()->SetAudioSessionActive(false);
		return;
	}

	ALmixer_EndInterruption();
	ALuint drain_token = 0;
	if ( ALmixer_GetPendingFreeToken( &drain_token ) )
	{
		AppendPendingFreeDrain( drain_token );
	}
	ResumeChannelsForInterruption();
}

bool
PlatformOpenALPlayer::IsInInterruption() const
{
	if( ! IsInitialized() )
	{
		return false;
	}
	return (bool)ALmixer_IsInInterruption();
}
	

		
void 
PlatformOpenALPlayer::NotificationCallback( int which_channel, unsigned int al_source, ALmixer_Data* almixer_data, bool finished_naturally)
{
	// Bug:5724. There seems to be a race condition bug with the callback system.
	// Ultimately, the problem is that the callback system needs to hold on to the PlatformNotifer until it does the actual callback,
	// but during this period, there is a possibility that a new play() call is invoked which will fight over the platform notifier.
	// This may result in one of two conflicts: 
	// (1) The old notifier gets overwritten with a new callback and the callback calls the wrong function.
	// (2) The new play saves the callback (but happened to point to the same function), but when the old notifier finally gets invoked, it clears the callback
	// so when the new sound ends, no callback happens. (This is what we are reproducing with 5724.)
	// The workaround/solution seems to be to transfer ownership of the callback to the completion event and separate the notifier from the main array.
	// This way, we keep track of two separate instances which won't clobber each other in the race condition.
	// Since ALmixer locks during this callback, it should be safe to move all the book keeping stuff around in this function.
	// One more note on the callback system: It is possible for a channel to be reclaimed by ALmixer to be played on before the user
	// receives the actual callback notification in Lua. I suspect this is due to the order we process the scripts and when we process events.
	// Internally, this should work correctly and our audio engine will work fine, but Lua users might be a little surprised by this.
	// Anybody that builds a partial resource management system on top of our resource system may need to understand this.
	// If they use auto-channel-assignment in play, but use callbacks to record channel availability, their system may get out-of-sync and break.
	// So any user that implements a resource management system should also directly manage channel assignment instead of relying on auto-assignment.
//	PlatformALmixerPlaybackFinishedCallback *notifier = arrayOfChannelToLuaCallbacks[which_channel];
	int callback = SwapChannelCallback( which_channel, LUA_NOREF );

	if ( LUA_NOREF != callback && LUA_REFNIL != callback )//notifier )
	{
		// There's always a notifier attached, but we only dispatch if a listener is attached
		// NOTE: if we need to dispatch, we transfer ownership so that Lua-related data can
		// be freed on the Lua thread.
//		if ( notifier->HasListener() )
		{
			lua_State *L = notifier->GetLuaState();
			Rtt_ASSERT( L );
			if ( L )
			{
				// Ensure that the event is dispatched on the main thread
				// TODO: ensure that ScheduleDispatch() is thread-safe.
				ALmixerSoundCompletionEvent *e = Rtt_NEW( LuaContext::GetRuntime( L )->GetAllocator(), ALmixerSoundCompletionEvent );

				// Bug 5724: In addition to setting all the callback properties, we pass the notifier in to transfer ownership. 
				// We expect when the event is fired and deleted, it will also delete the notifier with it.
				e->SetProperties( which_channel, al_source, almixer_data, finished_naturally );//notifier );
				notifier->ScheduleDispatch( e, callback );
			}
		}/*
		else
		{
			// No Lua data attached (e.g. listener), so it's okay to delete immediately.
			Rtt_DELETE( notifier );
		}

		// Channel is free, so NULL out callback reference.
		arrayOfChannelToLuaCallbacks[which_channel] = NULL;*/
	}

	// I would really like to remove the callback function from our list here, but it appears that it is not safe
	// to remove it yet because nothing else in the callback system holds it.
	// It seems that because the callback happens on the main thread, if I remove it here,
	// there is a random chance the callback fires or it doesn't.
	// Careful with Bug:5724: Now that we transfer ownership, this approach needs to be re-evaluated.
//	arrayOfChannelToLuaCallbacks[which_channel]->CleanupNotifier();
}

void 
PlatformOpenALPlayer::SetUseAudioSessionInitializationFailureToAbortEndInterruption( bool enabled )
{
	useAudioSessionInitializationFailureToAbortEndInterruption = enabled;
}

bool
PlatformOpenALPlayer::GetUseAudioSessionInitializationFailureToAbortEndInterruption() const
{
	return useAudioSessionInitializationFailureToAbortEndInterruption;
}
	
int
PlatformOpenALPlayer::SwapChannelCallback( int channel, int newRef )
{
	std::atomic_flag& flag = channelBusy[channel];

	// see https://en.cppreference.com/w/cpp/atomic/atomic_flag (Aug 15, 2023)

	while ( flag.test_and_set( std::memory_order_acquire ) )
		; // empty

    std::atomic_thread_fence( std::memory_order_acquire );

	int ref = arrayOfChannelToLuaCallbacks[channel];

	arrayOfChannelToLuaCallbacks[channel] = newRef;

    flag.clear( std::memory_order_release );

	return ref;
}


// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

#endif // Rtt_USE_ALMIXER

