//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

// JavaHost.h : Java VM
//
#ifndef _H_JavaHost_
#define _H_JavaHost_

#include <string.h>

namespace Rtt {

class String;

class JavaHost
{
	JavaHost() { }

public:
    static bool IsJavaInstalled();

#ifdef Rtt_WIN_ENV
	static const char *GetJdkPath();
	static const char *GetJrePath();
#endif // Rtt_WIN_ENV
};

} // namespace Rtt

#endif
