//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include "Core/Rtt_Build.h"
#include "Rtt_IPhoneTimer.h"

#import "CoronaViewControllerPrivate.h"

#include <objc/runtime.h>

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

// fViewController is registered with the runtime's weak functions, so it is zeroed when the controller is freed.
// Start and Stop load it through objc_loadWeak: Stop runs at runtime teardown, and a CoronaCards host
// may release the view controller before the view, so the controller may already be deallocating there.
static Rtt_GLKViewController *
LoadController( Rtt_GLKViewController * const *location )
{
	return (Rtt_GLKViewController *)objc_loadWeak( (id *)location );
}

IPhoneTimer::IPhoneTimer( MCallback& callback, Rtt_GLKViewController *viewController )
:	Super( callback ),
	fViewController( nil ),
	fInterval( 0x8000000 )
{
	objc_storeWeak( (id *)&fViewController, viewController );
}

// The view controller may already be released here, so the destructor does not pause it.
IPhoneTimer::~IPhoneTimer()
{
	objc_storeWeak( (id *)&fViewController, nil );
}
	
void
IPhoneTimer::Start()
{
	if ( ! IsRunning() )
	{
		SetViewControllerFPS();
	}

	// Written even when IsRunning(): before the view is in a window GLKit has no display link and reports "not
	// paused", and it creates the link later in the state last written here.
	// A controller that another one covers stays paused: GLKit unpauses it when its view appears. MetalANGLE has
	// already unpaused it above, because its frame rate setter does.
	// No check of the runtime's suspended state here: resuming calls Start before it clears that state.
	Rtt_GLKViewController *controller = LoadController( &fViewController );
	bool isCorona = [controller isKindOfClass:[CoronaViewController class]];
	if ( ! isCorona || ((CoronaViewController *)controller).isCoronaViewShown )
	{
		controller.paused = NO;
	}
}

void
IPhoneTimer::Stop()
{
	LoadController( &fViewController ).paused = YES;
}

void
IPhoneTimer::SetViewControllerFPS()
{
	NSInteger fps = 1000.0 / fInterval;
	fViewController.preferredFramesPerSecond = fps;
}

void
IPhoneTimer::SetInterval( U32 milliseconds )
{
	if ( fInterval != milliseconds )
	{
		bool wasRunning = IsRunning();

		if ( wasRunning ) { Stop(); }

		fInterval = milliseconds;
		SetViewControllerFPS();
		
		if ( wasRunning ) { Start(); }
	}
}

bool
IPhoneTimer::IsRunning() const
{
	return !fViewController.paused;
}

// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

