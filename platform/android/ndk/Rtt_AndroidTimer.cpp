//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////


#include "Core/Rtt_Build.h"

#include "Rtt_AndroidTimer.h"
#include "NativeToJavaBridge.h"

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

AndroidTimer::AndroidTimer( MCallback& callback, NativeToJavaBridge *ntjb ) 
	: PlatformTimer( callback ), fRunning( false ), fNativeToJavaBridge(ntjb)
{
}

AndroidTimer::~AndroidTimer()
{
}

void
AndroidTimer::Start()
{
	fNativeToJavaBridge->SetTimer( fInterval );
	fRunning = true;
}

void
AndroidTimer::Stop()
{
	fNativeToJavaBridge->CancelTimer();
	fRunning = false;
}

void
AndroidTimer::SetInterval( U32 milliseconds )
{
	fInterval = milliseconds;

	// A running timer takes the new rate at once
	if ( fRunning )
	{
		fNativeToJavaBridge->CancelTimer();
		fNativeToJavaBridge->SetTimer( fInterval );
	}
}

bool
AndroidTimer::IsRunning() const
{
	return fRunning;
}

bool
AndroidTimer::SupportsFrameRate( U8 fps ) const
{
	return 120 == fps || PlatformTimer::SupportsFrameRate( fps );
}


// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

