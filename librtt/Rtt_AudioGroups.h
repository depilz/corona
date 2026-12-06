//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#ifndef _Rtt_AudioGroups_H__
#define _Rtt_AudioGroups_H__

#include "Core/Rtt_Assert.h"

#include <set>
#include <string>
#include <vector>

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

// Maps audio volume group names to ids 1..kMaxGroups (0 is no group), in the order the names are first used.
// Names are case-sensitive and never freed, so kMaxGroups is a lifetime cap, except that a refused audio.setDucking gives back the names it added.
class AudioGroups
{
	public:
		static const int kMaxGroups = 16;
		static const int kMaxDuckRules = 8;

	public:
		// The id of a name already in use; 0 for any other name, which stays unused.
		int Find( const char *name ) const
		{
			for ( size_t i = 0; NULL != name && i < fNames.size(); i++ )
			{
				if ( fNames[i] == name )
				{
					return (int)i + 1;
				}
			}
			return 0;
		}

		// The id of a name, put in use on first call; 0 for NULL, an empty name or a new name past the cap.
		int Acquire( const char *name )
		{
			int id = Find( name );
			if ( 0 != id || NULL == name || '\0' == name[0] )
			{
				return id;
			}
			if ( fNames.size() < (size_t)kMaxGroups )
			{
				fNames.push_back( name );
				return (int)fNames.size();
			}
#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
			bool was_warned = ! fNamesWarned.insert( name ).second;
			Rtt_WARN_SIM( was_warned, ( "WARNING: audio group \"%s\" is past the limit of %d groups and is ignored.\n", name, kMaxGroups ) );
#endif
			return 0;
		}

		// The number of names in use.
		int Count() const
		{
			return (int)fNames.size();
		}

		// Takes back the names put in use since Count() returned count, so a refused call uses none of them.
		// Names in use before that stay.
		void Release( int count )
		{
			if ( count >= 0 && (size_t)count < fNames.size() )
			{
				fNames.resize( count );
			}
		}

	private:
		std::vector< std::string > fNames;
#if defined( Rtt_DEBUG ) || defined( Rtt_AUTHORING_SIMULATOR )
		std::set< std::string > fNamesWarned;
#endif
};

// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

#endif // _Rtt_AudioGroups_H__
