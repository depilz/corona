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
#include "Display/Rtt_BufferBitmap.h"
#include "Display/Rtt_Display.h"
#include "Display/Rtt_DisplayDefaults.h"
#include "Display/Rtt_PlatformBitmap.h"
#include "Display/Rtt_Scene.h"
#include "Display/Rtt_TextureFactory.h"
#include "Display/Rtt_TextureResource.h"
#include "Renderer/Rtt_Renderer.h"
#include "Renderer/Rtt_VideoTexture.h"

#include "Display/Rtt_TextureResourceBitmap.h"
#include "Display/Rtt_TextureResourceCanvas.h"
#include "Display/Rtt_TextureResourceCapture.h"
#include "Display/Rtt_TextureResourceExternal.h"

#include <algorithm>
#include <vector>

#include "Rtt_FilePath.h"
#include "Rtt_MPlatform.h"
#include "Rtt_Runtime.h"
#include "CoronaLua.h"

#ifdef Rtt_AUTHORING_SIMULATOR
	#include "Core/Rtt_FileSystem.h"
	#include <string.h>
#endif

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

// Every upload has a fixed cost, so a small texture counts as this many bytes of the preload budget.
static const size_t kMinPreloadCharge = 256 * 1024;

// Decoded pixels waiting for their upload
static const U64 kMaxAheadBytes = 48 * 1024 * 1024;

// ----------------------------------------------------------------------------

TextureFactory::TextureFactory( Display& display )
:	fCache(),
	fDisplay( display ),
	fDefault(),
	fContainerMask(),
	fVideo(),
	fVideoSource(kCamera),
	fTextureMemoryUsed( 0 ),
	fCreateQueue( display.GetAllocator() ),
	fCacheBudget( 0 ),
	fCacheSweepCount( 0 )
{
}

TextureFactory::~TextureFactory()
{
	fCreateQueue.Empty();
}

void
TextureFactory::PathForFile(
	String& filePath,
	const char *filename,
	MPlatform::Directory baseDir )
{
	// Get an absolute path to the given file name.
	// We'll use this as a string key in the runtime's texture resource table too.
	if (baseDir != MPlatform::kUnknownDir)
	{
		// Get a full path to the given file name.
		fDisplay.GetRuntime().Platform().PathForFile( filename, baseDir, MPlatform::kTestFileExists, filePath );
	}
	else
	{
		// The given file name belongs to an unknown directory that is likely outside of the sandbox.
		// Take it as is and hope it is a valid absolute path to an existing file.
		filePath.Set(filename);
	}
}

static bool
IsRequestingMipmaps( U32 flags, const DisplayDefaults& defaults )
{
	if ( flags & PlatformBitmap::kRequestMipmaps )
	{
		return true;
	}

	if ( flags & PlatformBitmap::kRequestNoMipmaps )
	{
		return false;
	}

	return defaults.GetMipmaps();
}

static bool
ShouldMipmap( U32 flags, bool isMask, U32 width, U32 height, const DisplayDefaults& defaults )
{
	return IsRequestingMipmaps( flags, defaults ) && ! isMask && Display::SupportsMipmaps( width, height );
}

// Only the cache holds it. Read through a reference: a SharedPtr copy adds one.
static bool
IsIdle( const SharedPtr< TextureResource >& resource )
{
	return 1 == resource.GetStrongCount();
}

PlatformBitmap *
TextureFactory::CreateBitmap(
	const char *filePath, U32 flags, bool convertToGrayscale )
{
	// Validate.
	if (!filePath)
	{
		return NULL;
	}

	// Load the given image file.
	const Display& display = fDisplay;
	const MPlatform& platform = display.GetRuntime().Platform();
	PlatformBitmap* pBitmap = platform.CreateBitmap( filePath, convertToGrayscale );
	if (!pBitmap)
	{
		return NULL;
	}

#ifdef Rtt_AUTHORING_SIMULATOR

	const DisplayDefaults &defaults = display.GetDefaults();
	if ( defaults.GetTextureWrapX() != RenderTypes::TextureWrap::kClampToEdgeWrap || defaults.GetTextureWrapY() != RenderTypes::TextureWrap::kClampToEdgeWrap )
	{
		const U32 width = pBitmap->Width();
		const U32 height = pBitmap->Height();

		if (!(((width != 0) && !(width & (width - 1))) && ((height != 0) && !(height & (height - 1)))))
		{
			Rtt_TRACE_SIM( ( "WARNING: The dimensions of the image (%s) you provided for a repeating fill are not in a power-of-two. You might have some graphical issues on an actual device", filePath ) );
		}
	}

	// Warn on a PNG whose IHDR bit depth (byte 24) is 16.
	FILE *file = Rtt_FileOpen( filePath, "rb" );
	if ( file )
	{
		static const U8 kPngSignature[] = { 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };
		U8 header[26];
		const size_t bytesRead = Rtt_FileRead( header, 1, sizeof( header ), file );
		Rtt_FileClose( file );

		if ( bytesRead == sizeof( header )
			 && 0 == memcmp( header, kPngSignature, sizeof( kPngSignature ) )
			 && 0 == memcmp( header + 12, "IHDR", 4 )
			 && 16 == header[24] )
		{
			Rtt_TRACE_SIM( ( "WARNING: The image (%s) has 16 bits per channel. The engine converts it to 8 bits per channel when loading, so the extra depth only costs file size and load time. Re-export it at 8 bits per channel.\n", filePath ) );
		}
	}

#endif

	pBitmap->SetMagFilter( display.GetDefaults().GetMagTextureFilter() );
	pBitmap->SetMinFilter( display.GetDefaults().GetMinTextureFilter() );
	pBitmap->SetWrapX( display.GetDefaults().GetTextureWrapX() );
	pBitmap->SetWrapY( display.GetDefaults().GetTextureWrapY() );

	if ( flags )
	{
		const PlatformBitmap::PropertyMask kMasks[] =
		{
			PlatformBitmap::kIsPremultiplied,
			PlatformBitmap::kIsBitsFullResolution,
			PlatformBitmap::kIsBitsAutoRotated,
			PlatformBitmap::kIsNearestAvailablePixelDensity
		};

		for ( int i = 0, iMax = sizeof( kMasks ) / sizeof( * kMasks );
			  i < iMax;
			  i++ )
		{
			PlatformBitmap::PropertyMask mask = kMasks[i];
			if ( mask & flags )
			{
				pBitmap->SetProperty( mask, true );
			}
		}
	}

	// The properties set above can swap the width and height, so mipmaps are decided after them.
	pBitmap->SetMipmaps( ShouldMipmap( flags, convertToGrayscale, pBitmap->Width(), pBitmap->Height(), display.GetDefaults() ) );

	return pBitmap;
}

SharedPtr< TextureResource >
TextureFactory::Find( const std::string& key )
{
	SharedPtr< TextureResource > result;

	Cache::const_iterator element = fCache.find( key );
	if ( element != fCache.end() )
	{
		const CacheEntry& entry = element->second;
		const WeakPtr< TextureResource >& resource = entry.GetResource();
		if ( resource.NotNull() )
		{
			// Found an entry
			result = SharedPtr< TextureResource >( resource );
		}
		else
		{
			// Entry contains a "null" resource, so remove it
			fCache.erase( key );
		}
	}

	return result;
}

	
void TextureFactory::AddToPreloadQueue(SharedPtr< TextureResource > &resource)
{
	const bool isPending = resource.NotNull() && NULL == resource->GetTexture().GetGPUResource();
	const bool hasBudget = fDisplay.GetDefaults().GetPreloadBudget() > 0;

	// With a budget, entries stay for several frames. Keep only one for each pending texture.
	if ( ! hasBudget || ( isPending && ! IsInPreloadQueue( resource ) ) )
	{
		fCreateQueue.Append( resource );
	}

	// The queue is only drained while a frame is rendered, and a scene with no changes
	// is not rendered. Mark it dirty so a preload also happens on a static screen.
	if ( isPending )
	{
		fDisplay.GetScene().Invalidate();
	}
}

bool
TextureFactory::IsInPreloadQueue( const SharedPtr< TextureResource > &resource ) const
{
	for ( int i = 0; i < fCreateQueue.Length(); i++ )
	{
		if ( SharedPtr< TextureResource >( fCreateQueue[i] ) == resource )
		{
			return true;
		}
	}
	return false;
}
	
void TextureFactory::AddToPreloadQueueByKey(std::string cacheKey)
{
	SharedPtr<TextureResource> ptr = Find(cacheKey);
	AddToPreloadQueue(ptr);
}


	
SharedPtr< TextureResource >
TextureFactory::CreateAndAdd( const std::string& key,
								PlatformBitmap *bitmap,
								bool useCache,
								bool isRetina )
{
	TextureResource *resource = TextureResourceBitmap::Create( * this, bitmap, isRetina );
	SharedPtr< TextureResource > result = SharedPtr< TextureResource >( resource );

	bool shouldPreload = fDisplay.GetDefaults().ShouldPreloadTextures();

	if ( shouldPreload )
	{
		// Add to create queue
		AddToPreloadQueue( result );
	}

	if ( useCache )
	{
		fCache[key] = CacheEntry( result );
		result->SetCacheKey(key);
	}
	
	return result;
}

// Every enterframe, this gets called
void
TextureFactory::Preload( Renderer& renderer )
{
	for ( int i = 0; i < fCreateQueue.Length(); i++ )
	{
		const WeakPtr< TextureResource > item = fCreateQueue[i];
		SharedPtr< TextureResource > texture( item );
		if ( texture.NotNull() )
		{
			TextureResource *texResource = & (*texture);
			if ( texResource )
			{
				Texture &tex = texResource->GetTexture();
				GPUResource *gpuResource = tex.GetGPUResource();
				if ( NULL == gpuResource )
				{
					renderer.QueueCreate( & tex );
				}
			}
		}
	}
	fCreateQueue.Empty();
}

static U64
GetPreloadCharge( const TextureResource& resource )
{
	return Max( resource.GetTexture().GetSizeInBytes(), kMinPreloadCharge );
}

// Called after the scene is drawn, so the textures created for drawing use up the budget first.
bool
TextureFactory::PreloadWithinBudget( Renderer& renderer, U32 budget )
{
	// The sum of the charges can be larger than 32 bits
	U64 spent = 0;
	for ( int i = 0; i < fCreateQueue.Length(); i++ )
	{
		SharedPtr< TextureResource > resource( fCreateQueue[i] );
		if ( resource.NotNull() && NULL != resource->GetTexture().GetGPUResource() )
		{
			spent += GetPreloadCharge( *resource );
		}
	}

	// Pending textures decode on the pool; until then they neither block nor use the budget.
	WorkerPool* pool = renderer.GetDecodePool();
	if ( pool )
	{
		U64 inFlight = 0;
		for ( int i = 0; i < fCreateQueue.Length() && inFlight < kMaxAheadBytes; i++ )
		{
			SharedPtr< TextureResource > resource( fCreateQueue[i] );
			if ( resource.NotNull() && NULL == resource->GetTexture().GetGPUResource() )
			{
				resource->GetTexture().StartAhead( *pool );
				inFlight += resource->GetTexture().GetDecodedCost();
			}
		}
	}

	// Create in order until a texture doesn't fit. Only a texture that is first in its frame may
	// exceed the budget. All others stay in the queue, in order, and finished entries are dropped.
	int numPending = 0;
	bool isBlocked = false;
	for ( int i = 0; i < fCreateQueue.Length(); i++ )
	{
		SharedPtr< TextureResource > resource( fCreateQueue[i] );
		if ( resource.IsNull() || NULL != resource->GetTexture().GetGPUResource() )
		{
			continue;
		}

		const U64 charge = GetPreloadCharge( *resource );
		const bool fits = ( 0 == spent || spent + charge <= budget );
		const bool isDecoding = resource->GetTexture().IsAheadRunning();
		if ( ! isBlocked && ! isDecoding && fits )
		{
			renderer.QueueCreate( & resource->GetTexture() );
			spent += charge;
		}
		else
		{
			isBlocked = isBlocked || ! isDecoding;
			fCreateQueue[numPending] = fCreateQueue[i];
			numPending++;
		}
	}

	const int numFinished = fCreateQueue.Length() - numPending;
	if ( numFinished > 0 )
	{
		fCreateQueue.Remove( numPending, numFinished );
	}

	return numPending > 0;
}

SharedPtr< TextureResource >
TextureFactory::FindOrCreate(
	const char *filename,
	MPlatform::Directory baseDir,
	U32 flags,
	bool isMask )
{
	SharedPtr< TextureResource > result;
	
	if( MPlatform::kVirtualTexturesDir == baseDir )
	{
		// Virtual textures can come only from Cache.
		return Find(filename);
	}

	bool isRetina = false;

	// Check for a higher resolution image file using Corona's special suffix notation.
	String suffixedFilename( fDisplay.GetAllocator() );
	if ( PlatformBitmap::kIsNearestAvailablePixelDensity & flags )
	{
		if ( fDisplay.GetImageFilename( filename, baseDir, suffixedFilename ) )
		{
			filename = suffixedFilename.GetString();
			isRetina = true;
		}
	}

	String filePath( fDisplay.GetAllocator() );
	PathForFile( filePath, filename, baseDir );

	if (filePath.IsEmpty())
	{
        CoronaLuaWarning(fDisplay.GetL(), "Failed to find image '%s'", filename);

		Rtt_ASSERT( result.IsNull() );
		return result;
	}

	// Lookup cache
	std::string key( filePath.GetString() );
	DropCachedTextureIfStale( key, flags, isMask, isRetina );
	result = Find( key );

	// Create on a cache miss
	// NOTE: Even if we found an entry, it could still be null.
	if ( result.IsNull() )
	{
		PlatformBitmap *bitmap = CreateBitmap( filePath.GetString(), flags, isMask );

		// Guards the NULL bitmap Linux returns on a failed load; no-op on emscripten (returns an empty bitmap).
		if ( bitmap )
		{
			result = CreateAndAdd( key, bitmap, true, isRetina );

			// Cached only once uploaded (SweepCache): an image dropped before its first draw is never decoded for the cache.
			if ( fCacheBudget > 0 && MPlatform::kResourceDir == baseDir )
			{
				PendingTexture pending = { result, MakeCacheInputs( flags, isMask, isRetina, bitmap->GetMipmaps() ), false };
				fPendingTextures[key] = pending;
			}
		}
	}

	return result;
}

SharedPtr< TextureResource >
TextureFactory::FindOrCreate(
	const FilePath& filePath,
	U32 flags,
	bool isMask )
{
	return FindOrCreate( filePath.GetFilename(), filePath.GetBaseDir(), flags, isMask );
}

SharedPtr< TextureResource >
TextureFactory::FindOrCreate(
	PlatformBitmap *bitmap,
	bool useCache )
{
	SharedPtr< TextureResource > result;

	if ( bitmap )
	{
		const size_t kStrSize = sizeof( void* )*2 + 4;
		char str[ kStrSize ];
		snprintf( str, kStrSize, "%p", bitmap );
		std::string key( str );

		if ( useCache )
		{
			// Lookup cache
			result = Find( key );
		}

		// Create on a cache miss, or create if skipping cache lookup.
		// NOTE: Even if we found an entry, it could still be null.
		if ( result.IsNull() )
		{
			result = CreateAndAdd( key, bitmap, useCache, false );
		}
	}

	return result;
}

SharedPtr< TextureResource >
TextureFactory::GetDefault()
{
	SharedPtr< TextureResource > result( fDefault );

	// Check if ptr is valid, recreate resource if needed
	if ( result.IsNull() )
	{
#if defined( Rtt_OPENGLES )
		const Texture::Format kFormat = Texture::kRGBA;
#else
		const Texture::Format kFormat = Texture::kBGRA;
#endif

		result = SharedPtr< TextureResource >( TextureResourceBitmap::CreateDefault(* this, kFormat, Texture::kNearest ) );
		
		fDefault = result; // Store weak ptr to resource
	}
	
	// Return by value to ensure ref count doesn't go to 0
	return result;
}

SharedPtr< TextureResource >
TextureFactory::GetVideo()
{

	SharedPtr< TextureResource > result( fVideo );

	// Check if ptr is valid, recreate resource if needed
	if ( result.IsNull() )
	{
#if defined( Rtt_IPHONE_ENV )

		result = SharedPtr< TextureResource >( TextureResourceBitmap::CreateVideo(* this ) );
		
		VideoTexture *videoTexture = static_cast<VideoTexture*>(& result->GetTexture());
		videoTexture->SetSource(fVideoSource);
		
#else
	#if defined( Rtt_OPENGLES )
		const Texture::Format kFormat = Texture::kRGBA;
	#else
		const Texture::Format kFormat = Texture::kBGRA;
	#endif
		result = SharedPtr< TextureResource >( TextureResourceBitmap::CreateDefault(* this, kFormat, Texture::kNearest ) );
#endif
		
		fVideo = result; // Store weak ptr to resource
	}
	
	// Return by value to ensure ref count doesn't go to 0
	return result;
}

void
TextureFactory::SetVideoSource( VideoSource source )
{

#if defined( Rtt_IPHONE_ENV )
	fVideoSource = source;
	SharedPtr< TextureResource > currentResource( fVideo );
	// Check if ptr is valid, recreate resource if needed
	if ( currentResource.NotNull() )
	{
		VideoTexture *videoTexture = static_cast<VideoTexture*>(& currentResource->GetTexture());
		videoTexture->SetSource(fVideoSource);
	}
#endif

}

// Create an 8x8 mask with a 2 pixel thick black border and a white interior
static BufferBitmap *
NewContainerMaskBitmap( Rtt_Allocator *pAllocator )
{
#if defined(Rtt_LINUX_ENV)
	const size_t kLength = 8;
	const size_t kBorder = 2;
	const PlatformBitmap::Format kFormat = PlatformBitmap::kRGBA;
	const PlatformBitmap::Orientation kOrientation = PlatformBitmap::kUp;
	const U32 kWhite = 0xFFFFFFFF;

	BufferBitmap *result = Rtt_NEW(pAllocator, BufferBitmap(pAllocator, kLength, kLength, kFormat, kOrientation));

	// Initialize bytes to 0
	U32 *bits = (U32 *)result->WriteAccess();
	memset(bits, 0, result->NumBytes());

	// Set kWhite to center 4x4 pixels
	for (int j = kBorder, jMax = kLength - kBorder; j < jMax; j++)
	{
		for (int i = kBorder, iMax = kLength - kBorder; i < iMax; i++)
		{
			bits[j * kLength + i] = kWhite;
		}
	}
#else
	const size_t kLength = 8;
	const size_t kBorder = 2;
	const PlatformBitmap::Format kFormat = PlatformBitmap::kMask;
	const PlatformBitmap::Orientation kOrientation = PlatformBitmap::kUp;
	const size_t kBytesPerRow = kLength * PlatformBitmap::BytesPerPixel( kFormat );
	const U8 kWhite = 0xFF;

	BufferBitmap *result =
		Rtt_NEW( pAllocator, BufferBitmap( pAllocator, kLength, kLength, kFormat, kOrientation ) );

	// Initialize bytes to 0
	U8 *bits = (U8 *)result->WriteAccess();
	memset( bits, 0, result->NumBytes() );

	// Set kWhite to center 4x4 pixels
	for ( int j = kBorder, jMax = kLength - kBorder; j < jMax; j++ )
	{
		U8 *p = bits + j*kBytesPerRow;
		for ( int i = kBorder, iMax = kLength - kBorder; i < iMax; i++ )
		{
			p[i] = kWhite;
		}
	}
#endif
	return result;
}

SharedPtr< TextureResource >
TextureFactory::GetContainerMask()
{
	SharedPtr< TextureResource > result( fContainerMask );

	// Check if ptr is valid, recreate resource if needed
	if ( result.IsNull() )
	{
		BufferBitmap *pBitmap = NewContainerMaskBitmap( fDisplay.GetAllocator() );

		pBitmap->SetMagFilter( RenderTypes::kNearestTextureFilter );
		pBitmap->SetMinFilter( RenderTypes::kNearestTextureFilter );

		result = FindOrCreate( pBitmap, true );

//		TextureResource *resource = TextureResource::Create( * this, pBitmap, false );
//		result = SharedPtr< TextureResource >( resource );

		fContainerMask = result; // Store weak ptr to resource
	}
	
	// Return by value to ensure ref count doesn't go to 0
	return result;
}


SharedPtr< TextureResource >
TextureFactory::Create(
	int w, int h,
	Texture::Format format,
	Texture::Filter filter,
	Texture::Wrap wrap,
	bool save_to_file )
{
	return SharedPtr< TextureResource >( TextureResourceBitmap::Create(
		* this, w, h, format, filter, wrap, save_to_file ) );
}

SharedPtr< TextureResource >
TextureFactory::Create(
	const char *str,
	const PlatformFont& font,
	Real w, Real h,
	const char alignment[],
	Real& baselineOffset)
{
	PlatformBitmap *pBitmap =
		fDisplay.GetRuntime().Platform().CreateBitmapMask( str, font, w, h, alignment, baselineOffset );

	return SharedPtr< TextureResource >( TextureResourceBitmap::Create( * this, pBitmap, false ) );
}

void
TextureFactory::QueueRelease( Texture *texture )
{
	fDisplay.GetScene().QueueRelease( texture );
}

void
TextureFactory::DidAddTexture( const TextureResource& resource )
{
	// Only count images from application towards total texture memory count.
	// In the Corona simulator, we may load other images like the splash screen
	// or status bar which should *not* count towards the total.
	Runtime& runtime = GetDisplay().GetRuntime();
	if ( runtime.IsProperty( Runtime::kIsApplicationExecuting ) )
	{
		const Texture& texture = resource.GetTexture();
		size_t numTextureBytes = texture.GetFootprintInBytes();
		fTextureMemoryUsed += numTextureBytes;

		// Safe between Preload and Swap: only uploaded textures are cached, so none is in the renderer's create queue.
		EnforceCacheBudget();
	}
}

void
TextureFactory::WillRemoveTexture( const TextureResource& resource )
{
	// Only count images from application towards total texture memory count.
	// In the Corona simulator, we may remove images like the splash screen
	// which should *not* count towards the total.
	Runtime& runtime = GetDisplay().GetRuntime();
	if ( runtime.IsProperty( Runtime::kIsApplicationExecuting ) )
	{
		const Texture& texture = resource.GetTexture();
		size_t numTextureBytes = texture.GetFootprintInBytes();
		fTextureMemoryUsed -= numTextureBytes;
		Rtt_ASSERT( fTextureMemoryUsed >= 0 );
	}
}


SharedPtr< TextureResource >
TextureFactory::FindOrCreateCanvas(const std::string &cacheKey,
								Real width, Real height,
								int pixelWidth, int pixelHeight, bool isMask )

{
	SharedPtr< TextureResource > result = Find(cacheKey);
	if (result.NotNull())
	{
		return result;
	}
	
	TextureResourceCanvas *resource = TextureResourceCanvas::Create( * this, width, height, pixelWidth, pixelHeight, isMask ? Texture::kLuminance : Texture::kRGBA );
	result = SharedPtr< TextureResource >( resource );
	
	fCache[cacheKey] = CacheEntry( result );
	result->SetCacheKey(cacheKey);
	
	
	return result;
}

SharedPtr< TextureResource >
TextureFactory::FindOrCreateCapture(
		const std::string &cacheKey,
		Real w, Real h,
		int pixelW, int pixelH )
{
	SharedPtr< TextureResource > result = Find(cacheKey);
	if (result.NotNull())
	{
		return result;
	}
	
	TextureResourceCapture *resource = TextureResourceCapture::Create( * this, w, h, pixelW, pixelH );
	result = SharedPtr< TextureResource >( resource );
	
	resource->SetWeakResource( result );
	
	fCache[cacheKey] = CacheEntry( result );
	result->SetCacheKey(cacheKey);
	
	
	return result;	
}
	
SharedPtr< TextureResource >
TextureFactory::FindOrCreateExternal(const std::string &cacheKey,
									 const CoronaExternalTextureCallbacks* callbacks,
									 void* context)

{
	if (fOwnedTextures.find(cacheKey) != fOwnedTextures.end())
	{
		Rtt_ASSERT_NOT_REACHED(); //we should create only unique external textures... Something is really wrong.
		return fOwnedTextures[cacheKey];
	}
	
	bool isRetina = GetDisplay().GetDefaults().IsExternalTextureRetina();

	TextureResource *resource = TextureResourceExternal::Create( *this, callbacks, context, isRetina );
	SharedPtr< TextureResource > result = SharedPtr< TextureResource >( resource );
	
	fCache[cacheKey] = CacheEntry( result );
	result->SetCacheKey(cacheKey);
	
	AddToTeardownList(cacheKey);
	
	return result;
}
	
void TextureFactory::Retain(const SharedPtr< TextureResource > &res)
{
	if (res.NotNull())
	{
		if (Rtt_VERIFY( res->GetCacheKey().length() ))
		{
			fOwnedTextures[res->GetCacheKey()] = res;
		}
	}
}

	
void TextureFactory::Release( const std::string &key )
{
	fOwnedTextures.erase(key);
	DropCacheState( key );
}

	
void TextureFactory::ReleaseByType( TextureResource::TextureResourceType type)
{
	if ( TextureResource::kTextureResource_Any == type )
	{
		fOwnedTextures.clear();
		fPendingTextures.clear();
		fCachedTextures.clear();
	}
	else
	{
		OwnedTextures::iterator it = fOwnedTextures.begin();
		while (it != fOwnedTextures.end())
		{
			// erase in case it is empty or matching type 
			if (it->second.IsNull() || it->second->GetType() == type)
			{
				// Store item to erase in another iterator. We can not erase iterator and increment it.
				OwnedTextures::iterator toerase = it;
				// iterate to next element before erasing.
				++it;
				DropCacheState( toerase->first );
				// C++ map has guarantee that erasing iterator would not make invalid other iterators
				fOwnedTextures.erase(toerase);
			}
			else
			{
				++it;
			}
		}
	}
}

void TextureFactory::Teardown()
{
	for(TextureKeySet::iterator it = fTeardownList.begin(); it!=fTeardownList.end(); it++)
	{
		SharedPtr< TextureResource > resource = Find(*it);
		if(resource.NotNull())
		{
			resource->Teardown();
		}
	}
	
	fTeardownList.clear();
}
	
void TextureFactory::AddToTeardownList( const std::string &key )
{
	fTeardownList.insert( key );
}
	
void TextureFactory::RemoveFromTeardownList( const std::string &key )
{
	fTeardownList.erase( key );
}
	
	
void TextureFactory::AddTextureToUpdateList( const std::string &key )
{
	fUpdateTextures.insert(key);
}

	
void TextureFactory::UpdateTextures(Renderer &renderer)
{
	for(TextureKeySet::iterator it = fUpdateTextures.begin(); it!=fUpdateTextures.end(); it++)
	{
		OwnedTextures::iterator ownedTex = fOwnedTextures.find(*it);
		if (ownedTex != fOwnedTextures.end())
		{
			SharedPtr<TextureResource> resource = ownedTex->second;
			if(resource.NotNull())
			{
				resource->Render(renderer);
			}
		}
		else
		{
			SharedPtr<TextureResource> resource = Find(*it);
			if(resource.NotNull())
			{
				resource->Render(renderer);
			}
		}
	}
	
	fUpdateTextures.clear();
}

bool
TextureFactory::CacheInputs::operator==( const CacheInputs& rhs ) const
{
	return flags == rhs.flags
		&& isMask == rhs.isMask
		&& isRetina == rhs.isRetina
		&& magFilter == rhs.magFilter
		&& minFilter == rhs.minFilter
		&& wrapX == rhs.wrapX
		&& wrapY == rhs.wrapY
		&& mipmaps == rhs.mipmaps;
}

TextureFactory::CacheInputs
TextureFactory::MakeCacheInputs( U32 flags, bool isMask, bool isRetina, bool mipmaps ) const
{
	const DisplayDefaults& defaults = fDisplay.GetDefaults();

	CacheInputs result;
	result.flags = flags & ~( PlatformBitmap::kRequestMipmaps | PlatformBitmap::kRequestNoMipmaps );
	result.isMask = isMask;
	result.isRetina = isRetina;
	result.magFilter = defaults.GetMagTextureFilter();
	result.minFilter = defaults.GetMinTextureFilter();
	result.wrapX = defaults.GetTextureWrapX();
	result.wrapY = defaults.GetTextureWrapY();
	result.mipmaps = mipmaps;
	return result;
}

// The key is only the path, so an idle texture is reused only if this request would create the same texture.
void
TextureFactory::DropCachedTextureIfStale( const std::string& key, U32 flags, bool isMask, bool isRetina )
{
	CachedTextures::iterator it = fCachedTextures.find( key );
	if ( it == fCachedTextures.end() || ! IsIdle( it->second.resource ) )
	{
		return;
	}

	const CachedTexture& cached = it->second;
	const PlatformBitmap *bitmap = cached.resource->GetBitmap();
	const bool mipmaps = ShouldMipmap( flags, isMask, bitmap->Width(), bitmap->Height(), fDisplay.GetDefaults() );
	const bool isSameTexture = cached.inputs == MakeCacheInputs( flags, isMask, isRetina, mipmaps );
	if ( ! isSameTexture || cached.resource->GetTexture().LoadFailed() )
	{
		fCachedTextures.erase( it );
	}
}

void
TextureFactory::SetCacheBudget( S32 bytes )
{
	fCacheBudget = Max( bytes, 0 );
	if ( 0 == fCacheBudget )
	{
		fPendingTextures.clear();
		fCachedTextures.clear();
		return;
	}

	EnforceCacheBudget();
}

// Call once per render, after the renderer's Swap: a GPU resource then means the texture was uploaded.
void
TextureFactory::SweepCache()
{
	if ( 0 == fCacheBudget )
	{
		return;
	}

	++fCacheSweepCount;
	PromotePendingTextures();
	StampAndDropCachedTextures();
	EnforceCacheBudget();
}

void
TextureFactory::EmptyIdleCache()
{
	CachedTextures::iterator it = fCachedTextures.begin();
	while ( it != fCachedTextures.end() )
	{
		if ( IsIdle( it->second.resource ) )
		{
			fCachedTextures.erase( it++ );
		}
		else
		{
			++it;
		}
	}
}

void
TextureFactory::PromotePendingTextures()
{
	// Only where Lua and render share an entry: async render (Mac, Win32) renders a static scene once.
	const bool isPromotionDelayed = ! fDisplay.GetRuntime().IsProperty( Runtime::kRenderAsync );

	PendingTextures::iterator it = fPendingTextures.begin();
	while ( it != fPendingTextures.end() )
	{
		PendingTexture& pending = it->second;
		SharedPtr< TextureResource > resource( pending.resource );
		const bool isNotUploaded = resource.NotNull() && NULL == resource->GetTexture().GetGPUResource();

		// Promoted one sweep after upload: where Lua and render share an entry, an object removed in it holds its texture until the entry ends.
		const bool isFirstSeenUploaded = isPromotionDelayed && resource.NotNull() && ! isNotUploaded && ! pending.wasSeenUploaded;
		if ( isNotUploaded || isFirstSeenUploaded )
		{
			pending.wasSeenUploaded = isFirstSeenUploaded;
			++it;
			continue;
		}

		if ( resource.NotNull() && ! resource->GetTexture().LoadFailed() )
		{
			CachedTexture cached = { resource, pending.inputs, fCacheSweepCount };
			fCachedTextures[it->first] = cached;
		}
		fPendingTextures.erase( it++ );
	}
}

void
TextureFactory::StampAndDropCachedTextures()
{
	CachedTextures::iterator it = fCachedTextures.begin();
	while ( it != fCachedTextures.end() )
	{
		CachedTexture& cached = it->second;
		const Texture& texture = cached.resource->GetTexture();
		const bool isIdle = IsIdle( cached.resource );
		const bool isUseless = texture.LoadFailed() || ( isIdle && NULL == texture.GetGPUResource() );
		if ( isUseless )
		{
			fCachedTextures.erase( it++ );
			continue;
		}

		if ( ! isIdle )
		{
			cached.lastUsed = fCacheSweepCount;
		}
		++it;
	}
}

// Evicts idle textures, least recently used first, until texture memory fits the budget. Live textures are never evicted.
void
TextureFactory::EnforceCacheBudget()
{
	if ( 0 == fCacheBudget || fTextureMemoryUsed <= fCacheBudget )
	{
		return;
	}

	std::vector< std::pair< U32, std::string > > idleByAge;
	for ( CachedTextures::const_iterator it = fCachedTextures.begin(); it != fCachedTextures.end(); ++it )
	{
		if ( IsIdle( it->second.resource ) )
		{
			idleByAge.push_back( std::make_pair( it->second.lastUsed, it->first ) );
		}
	}
	std::sort( idleByAge.begin(), idleByAge.end() );

	for ( size_t i = 0; i < idleByAge.size() && fTextureMemoryUsed > fCacheBudget; i++ )
	{
		fCachedTextures.erase( idleByAge[i].second );
	}
}

void
TextureFactory::DropCacheState( const std::string& key )
{
	fPendingTextures.erase( key );
	fCachedTextures.erase( key );
}
	

	
} // namespace Rtt

// ----------------------------------------------------------------------------

