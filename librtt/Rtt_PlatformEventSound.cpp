//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include "Core/Rtt_Build.h"

#include "Rtt_PlatformEventSound.h"

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

class EventSoundCompletionEvent : public CompletionEvent
{
	public:
		EventSoundCompletionEvent( PlatformEventSound *sound );
		~EventSoundCompletionEvent();

	private:
		PlatformEventSound *fSound;
};

EventSoundCompletionEvent::EventSoundCompletionEvent( PlatformEventSound *sound )
:	fSound( sound )
{
	++fSound->fNumPendingCompletions;
}

EventSoundCompletionEvent::~EventSoundCompletionEvent()
{
	--fSound->fNumPendingCompletions;
	if ( ! fSound->HasPendingCompletion() && fSound->WantsReleaseOnComplete() )
	{
		// Its listener may have played it again: then its next end frees it
		fSound->ReleaseOnComplete();
	}
}

// ----------------------------------------------------------------------------

CompletionEvent*
PlatformEventSound::CreateCompletionEvent( Rtt_Allocator *a, PlatformEventSound *sound )
{
	CompletionEvent *result = NULL;
	
	if ( a )
	{
		result = Rtt_NEW( a, EventSoundCompletionEvent( sound ) );
	}
	
	return result;
}

PlatformEventSound::PlatformEventSound( const ResourceHandle<lua_State> & handle )
:	Super( handle ),
	fReleaseOnComplete( false ),
	fNumPendingCompletions( 0 )
{
}

PlatformEventSound::~PlatformEventSound()
{
}

// ----------------------------------------------------------------------------

} // Rtt

// ----------------------------------------------------------------------------
