//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#ifndef _Rtt_Texture_H__
#define _Rtt_Texture_H__

#include "Renderer/Rtt_CPUResource.h"
#include "Core/Rtt_Types.h"
#include <stdlib.h>

// ----------------------------------------------------------------------------

namespace Rtt
{

class WorkerPool;

// ----------------------------------------------------------------------------

class Texture : public CPUResource
{
	public:
		typedef CPUResource Super;
		typedef Texture Self;

		typedef enum _Format
		{
			kAlpha,
			kLuminance,
			kRGB,
			kRGBA,
			kBGRA,
			kABGR,
			kARGB,
			kLuminanceAlpha,
			kNumFormats
		}
		Format;

		typedef enum _Filter
		{
			kNearest,
			kLinear,
			kNumFilters
		}
		Filter;

		typedef enum _Wrap
		{
			kClampToEdge,
			kRepeat,
			kMirroredRepeat,

			kNumWraps
		}
		Wrap;

		typedef enum _Unit
		{
			kFill0,
			kFill1,
			kMask0,
			kMask1,
			kMask2,
			kNumUnits
		}
		Unit;

	public:

		Texture( Rtt_Allocator* allocator );
		virtual ~Texture();

		virtual ResourceType GetType() const;
		virtual void Allocate();
		virtual void Deallocate();

		virtual U32 GetWidth() const = 0;
		virtual U32 GetHeight() const = 0;
		virtual Format GetFormat() const = 0;
		virtual Filter GetFilter() const = 0;
		virtual Wrap GetWrapX() const;
		virtual Wrap GetWrapY() const;
		virtual bool GetMipmaps() const;
		virtual size_t GetSizeInBytes() const;

		// GetSizeInBytes() is the length of the level 0 buffer, so the GPU memory of all levels is counted apart.
		virtual size_t GetFootprintInBytes() const;
		virtual U8 GetByteAlignment() const;

		virtual const U8* GetData() const;
		virtual void ReleaseData();

		// Off-thread decode hook. Both queries default to false.
		// IsLazyUndecoded(): GetData() would decode pixels that are not decoded yet.
		// CanDecodeOffThread(): Prefetch() may run on a worker thread; implies IsLazyUndecoded().
		// Prefetch(): decodes and caches the pixels the later GetData() returns.
		virtual bool IsLazyUndecoded() const { return false; }
		virtual bool CanDecodeOffThread() const { return false; }
		virtual void Prefetch() const {}

		// Background preload: the decode starts now on the pool and nobody waits for it, unless GetData() comes first.
		virtual void StartAhead( WorkerPool& ) {}
		virtual bool IsAheadRunning() const { return false; }

		// Decoded size in bytes (4 bytes per pixel), known before decoding
		size_t GetDecodedCost() const { return (size_t)GetWidth() * GetHeight() * 4; }

		virtual void SetFilter( Filter newValue );
		virtual void SetWrapX( Wrap newValue );
		virtual void SetWrapY( Wrap newValue );
	
	public:
		void SetRetina( bool newValue ){ fIsRetina = newValue; }
		bool IsRetina(){ return fIsRetina; }
		void SetTarget( bool newValue ){ fIsTarget = newValue; }
		bool IsTarget() const { return fIsTarget; }

		// True when the last GetData() found no pixels to upload.
		virtual bool LoadFailed() const { return false; }

	private:
		bool fIsRetina;
		bool fIsTarget;
};

// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

#endif // _Rtt_Texture_H__
