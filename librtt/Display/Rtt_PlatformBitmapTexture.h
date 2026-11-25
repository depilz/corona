//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#ifndef _Rtt_PlatformBitmapTexture_H__
#define _Rtt_PlatformBitmapTexture_H__

#include "Renderer/Rtt_Texture.h"

#include "Display/Rtt_PlatformBitmap.h"
#include "Core/Rtt_WorkerPool.h"

// ----------------------------------------------------------------------------

namespace Rtt
{

class PlatformBitmap;

// ----------------------------------------------------------------------------

// Adapter for PlatformBitmap
class PlatformBitmapTexture : public Texture
{
	public:
		typedef Texture Super;

	public:
		static Texture::Format ConvertFormat( PlatformBitmap::Format format );

		PlatformBitmapTexture( Rtt_Allocator *allocator, PlatformBitmap& bitmap );

	public:
		virtual void Allocate();
		virtual void Deallocate();
		virtual bool LoadFailed() const;
		virtual U32 GetWidth() const;
		virtual U32 GetHeight() const;
		virtual Format GetFormat() const;
		virtual Filter GetFilter() const;
		virtual Wrap GetWrapX() const;
		virtual Wrap GetWrapY() const;
		virtual bool GetMipmaps() const;
		virtual size_t GetSizeInBytes() const;
		virtual U8 GetByteAlignment() const;
		virtual const U8* GetData() const;
		virtual void ReleaseData();
		virtual bool IsLazyUndecoded() const;
		virtual bool CanDecodeOffThread() const;
		virtual void Prefetch() const;
		virtual void StartAhead( WorkerPool& pool );
		virtual bool IsAheadRunning() const;
		virtual ~PlatformBitmapTexture();

	public:
		PlatformBitmap& GetBitmap() const { return fBitmap; }

	private:
		void JoinAhead() const;

		WorkerPool* fAheadPool;
		mutable WorkerPool::Ticket fAhead;

	protected:
		PlatformBitmap& fBitmap;

		// Assigned by every GetData(), never latched: a decode that failed on a worker can succeed on a retry.
		mutable bool fLoadFailed;
};

// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

#endif // _Rtt_PlatformBitmapTexture_H__
