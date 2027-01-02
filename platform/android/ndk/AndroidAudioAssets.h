//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////


#ifndef _AndroidAudioAssets_H__
#define _AndroidAudioAssets_H__

#include <android/asset_manager.h>

namespace Rtt
{
	class String;
};


/// Lets ALmixer read stored (uncompressed) assets in place from the APK and its install-time asset packs.
class AndroidAudioAssets
{
	private:
		AndroidAudioAssets();

	public:
		static bool Install(AAssetManager *assetManager);
		static bool PathForStoredAsset(const char *assetName, Rtt::String &result);
};

#endif // _AndroidAudioAssets_H__
