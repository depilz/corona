//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////


#include "Core/Rtt_Build.h"
#include "Core/Rtt_String.h"
#include "AndroidAudioAssets.h"
#include "AndroidFileWindowReader.h"

#include <string.h>
#include <unistd.h>

// ----------------------------------------------------------------------------

static const char kStoredAssetPrefix[] = "android-asset:";
static const size_t kStoredAssetPrefixLength = sizeof(kStoredAssetPrefix) - 1;

static AAssetManager *sAssetManager = NULL;

/// Returns a new fd on the asset's package file with its byte range, or -1 if it is missing or compressed.
static int OpenStoredAsset(const char *assetName, off64_t *start, off64_t *length)
{
	AAsset *asset = AAssetManager_open(sAssetManager, assetName, AASSET_MODE_STREAMING);
	if (!asset)
	{
		return -1;
	}
	int fd = AAsset_openFileDescriptor64(asset, start, length);
	AAsset_close(asset);
	return fd;
}

static ALmixer_RWops *OpenStoredAssetReader(const char *fileName)
{
	if (strncmp(fileName, kStoredAssetPrefix, kStoredAssetPrefixLength) != 0)
	{
		return NULL;
	}
	off64_t start, length;
	int fd = OpenStoredAsset(fileName + kStoredAssetPrefixLength, &start, &length);
	if (fd < 0)
	{
		return NULL;
	}
	ALmixer_RWops *reader = AndroidFileWindowReader_Create(fd, start, length);
	if (!reader)
	{
		close(fd);
	}
	return reader;
}

// ----------------------------------------------------------------------------

bool
AndroidAudioAssets::Install(AAssetManager *assetManager)
{
	if (!assetManager)
	{
		return false;
	}
	sAssetManager = assetManager;
	ALmixer_SetRWFileOpener(OpenStoredAssetReader);
	return true;
}

/// Sets result to a name only ALmixer can open, if the asset is stored uncompressed; Install() must have succeeded.
bool
AndroidAudioAssets::PathForStoredAsset(const char *assetName, Rtt::String &result)
{
	off64_t start, length;
	int fd = OpenStoredAsset(assetName, &start, &length);
	if (fd < 0)
	{
		return false;
	}
	close(fd);
	result.Set(kStoredAssetPrefix);
	result.Append(assetName);
	return true;
}

// ----------------------------------------------------------------------------
