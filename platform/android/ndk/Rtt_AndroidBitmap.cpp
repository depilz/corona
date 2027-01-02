//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////


#include "Core/Rtt_Build.h"
#include "librtt/Rtt_GPUStream.h"
#include "AndroidZipFileEntry.h"
#include "NativeToJavaBridge.h"
#include "Rtt_AndroidBitmap.h"
#include "Rtt_PlatformFont.h"
#include "Display/Rtt_Display.h"

// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

AndroidBitmap::AndroidBitmap( Rtt_Allocator & context )
:	fImageData(&context)
{
}

AndroidBitmap::~AndroidBitmap()
{
}

const void * 
AndroidBitmap::GetBits( Rtt_Allocator* context ) const
{
	return (void*)fImageData.GetImageByteBuffer();
}

void 
AndroidBitmap::FreeBits() const
{
	fImageData.DestroyImageByteBuffer();
}

U32 
AndroidBitmap::Width() const
{
	return fImageData.GetWidth();
}

U32 
AndroidBitmap::Height() const
{
	return fImageData.GetHeight();
}

Real
AndroidBitmap::GetScale() const
{
	return fImageData.GetScale();
}

PlatformBitmap::Orientation 
AndroidBitmap::GetOrientation() const
{
	return fImageData.GetOrientation();
}

PlatformBitmap::Format 
AndroidBitmap::GetFormat() const
{
	// TODO: This may not be right. Looks like it *might* be kABGR,
	// but the byte buffer may also be reversed so everything cancels out!
	// TODO: If we fix this to be correct, we should also remove the hard-coded
	// alpha channel index in GraphicsLibrary::newOutline()
	return kRGBA;
}

// ----------------------------------------------------------------------------

static U8
GetInitialPropertiesValue()
{
	return PlatformBitmap::kIsPremultiplied;
}

AndroidAssetBitmap::AndroidAssetBitmap( Rtt_Allocator &context, const char *filePath, NativeToJavaBridge *ntjb )
:	Super( context ),
	fProperties( GetInitialPropertiesValue() ),
	fPath( & context, filePath ),
	fImageDecoder( &context, ntjb )
{
	// Set up the image decoder.
	fImageDecoder.SetTarget(&fImageData);
	fImageDecoder.SetPixelFormatToRGBA();
	fImageDecoder.SetMaxWidth(Rtt::Display::GetMaxTextureSize());
	fImageDecoder.SetMaxHeight(Rtt::Display::GetMaxTextureSize());

	// Fetch the image's information such as pixel width, height, and orientation.
	// The decoder will write this information to the targeted "fImageData" member variable.
	fImageDecoder.SetToDecodeImageInfoOnly();
	fImageDecoder.DecodeFromFile(filePath);

	// Set up the decoder to read the image pixels for when GetBits() gets called.
	fImageDecoder.SetToDecodeAllImageData();
}

AndroidAssetBitmap::~AndroidAssetBitmap()
{
}

const void* 
AndroidAssetBitmap::GetBits( Rtt_Allocator *context ) const
{
	const void *bits = Super::GetBits(context);
	if (!bits)
	{
		fImageDecoder.DecodeFromFile(fPath.GetString());
		bits = Super::GetBits(context);
	}
	return bits;
}

AndroidImageDecoder&
AndroidAssetBitmap::ImageDecoder()
{
	return fImageDecoder;
}

U32
AndroidAssetBitmap::SourceWidth() const
{
	return Super::Width();
}

U32
AndroidAssetBitmap::SourceHeight() const
{
	return Super::Height();
}

U32
AndroidAssetBitmap::Width() const
{
	return ( ! IsPropertyInternal( kIsBitsAutoRotated ) ? SourceWidth() : UprightWidth() );
}

U32
AndroidAssetBitmap::Height() const
{
	return ( ! IsPropertyInternal( kIsBitsAutoRotated ) ? SourceHeight() : UprightHeight() );
}

U32
AndroidAssetBitmap::UprightWidth() const
{
	S32 angle = DegreesToUpright();
	return ( 0 == angle || 180 == Abs( angle ) ) ? SourceWidth() : SourceHeight();
}

U32
AndroidAssetBitmap::UprightHeight() const
{
	S32 angle = DegreesToUpright();
	return ( 0 == angle || 180 == Abs( angle ) ) ? SourceHeight() : SourceWidth();
}

bool
AndroidAssetBitmap::IsProperty( PropertyMask mask ) const
{
	return IsPropertyInternal( mask );
}

void
AndroidAssetBitmap::SetProperty( PropertyMask mask, bool newValue )
{
	if ( ! Super::IsPropertyReadOnly( mask ) )
	{
		const U8 p = fProperties;
		const U8 propertyMask = (U8)mask;
		fProperties = ( newValue ? p | propertyMask : p & ~propertyMask );
	}

	switch ( mask )
	{
		case kIsBitsFullResolution:
			break;
		case kIsBitsAutoRotated:
			break;
		default:
			break;
	}
}

// ----------------------------------------------------------------------------

AndroidMaskAssetBitmap::AndroidMaskAssetBitmap( Rtt_Allocator& context, const char *filePath, NativeToJavaBridge *ntjb )
:	Super( context, filePath, ntjb )
{
	ImageDecoder().SetPixelFormatToGrayscale();
}

PlatformBitmap::Format 
AndroidMaskAssetBitmap::GetFormat() const
{
	return PlatformBitmap::kMask;
}

// ----------------------------------------------------------------------------

AndroidTextBitmap::AndroidTextBitmap( Rtt_Allocator & context, NativeToJavaBridge *ntjb, const char str[], const Rtt::PlatformFont& inFont, int width, int height, const char alignment[], Real &baselineOffset )
:	Super( context ),
	fText( & context, str ),
	fFont( context, inFont.Name(), inFont.Size(), ((Rtt::AndroidFont&)inFont).IsBold() ),
	fWrapWidth( width ),
	fClipWidth( width ),
	fClipHeight( height ),
	fBleedX( 0 ),
	fBleedY( 0 ),
	fAlignment(& context, alignment), 
	fNativeToJavaBridge(ntjb),
	fIsColor( false ),
	fOther( NULL )
{
	// Calculate a clipping width and height so that the bitmap will not exceed OpenGL's max texture size.
	int maxTextureSize = (int)Rtt::Display::GetMaxTextureSize();
	fClipWidth = maxTextureSize;
	if (fClipHeight > maxTextureSize) {
		fClipHeight = maxTextureSize;
	}
	// Render the given text to this object's bitmap.
	GetBits(&context);
	baselineOffset = fBaselineOffset;
}

AndroidTextBitmap::AndroidTextBitmap( Rtt_Allocator & context, const AndroidTextBitmap& mask )
:	Super( context ),
	fFont( mask.fFont ),
	fText( & context, mask.fText.GetString() ),
	fWrapWidth( mask.fWrapWidth ),
	fClipWidth( mask.fClipWidth ),
	fClipHeight( mask.fClipHeight ),
	fBaselineOffset( mask.fBaselineOffset ),
	fBleedX( mask.fBleedX ),
	fBleedY( mask.fBleedY ),
	fAlignment( & context, mask.fAlignment.GetString() ),
	fNativeToJavaBridge( mask.fNativeToJavaBridge ),
	fIsColor( true ),
	fOther( & mask )
{
}

AndroidTextBitmap::~AndroidTextBitmap()
{
	if ( fOther )
	{
		fOther->fOther = NULL;
	}
}

static bool
IsEmpty( const U8 *bytes, U32 rowSize, U32 rowCount, U32 stride )
{
	for ( U32 row = 0; row < rowCount; row++, bytes += stride )
	{
		for ( U32 i = 0; i < rowSize; i++ )
		{
			if ( bytes[i] )
			{
				return false;
			}
		}
	}
	return true;
}

// Draws a mask, or RGBA pixels if there is a color
bool
AndroidTextBitmap::Draw( AndroidImageData& image, int color ) const
{
	// A redraw keeps the size of the first drawing, which the text object and its texture use
	const U32 width = Width();
	const U32 height = Height();
	const bool isRedraw = width > 0;
	bool wasRendered = fNativeToJavaBridge->RenderText(
			fText.GetString(), fFont.Name(), fFont.Size(), fFont.IsBold(),
			fWrapWidth, fClipWidth, fClipHeight, fAlignment.GetString(), color, image, fBaselineOffset, fBleedX, fBleedY );
	const U8 *bytes = image.GetImageByteBuffer();
	if ( wasRendered && bytes )
	{
		// The predicted bleed can hold no ink: that text must end at its box
		const U32 stride = image.GetWidth() * image.GetPixelSizeInBytes();
		const U32 sideSize = fBleedX * image.GetPixelSizeInBytes();
		const bool isEmptyX = ! isRedraw && IsEmpty( bytes, sideSize, image.GetHeight(), stride )
			&& IsEmpty( bytes + stride - sideSize, sideSize, image.GetHeight(), stride );
		const bool isEmptyY = ! isRedraw && IsEmpty( bytes, stride, fBleedY, stride )
			&& IsEmpty( bytes + ( image.GetHeight() - fBleedY ) * stride, stride, fBleedY, stride );
		// The ink can differ in a redraw: the user can switch high-contrast text, which draws further out than the letters
		const bool shouldCropX = isRedraw ? image.GetWidth() > width : isEmptyX;
		const bool shouldCropY = isRedraw ? image.GetHeight() > height : isEmptyY;
		image.Crop( shouldCropX ? fBleedX : 0, shouldCropY ? fBleedY : 0 );
		fBleedX = shouldCropX ? 0 : fBleedX;
		fBleedY = shouldCropY ? 0 : fBleedY;
	}
	else if ( isRedraw )
	{
		// A failed copy can already have changed the size
		image.SetWidth( width );
		image.SetHeight( height );
	}
	return NULL != image.GetImageByteBuffer();
}

// Draws the glyphs with colors of their own, and takes them out of this mask; returns false if there are none
bool
AndroidTextBitmap::DrawColorGlyphs( Rtt_Allocator * context, AndroidImageData& colors ) const
{
	const int kWhite = 0xFFFFFFFF;
	const int kBlack = 0xFF000000;
	const U32 width = Width();
	const U32 height = Height();
	AndroidImageData white( context );
	return Draw( white, kWhite ) && white.GetWidth() == width && white.GetHeight() == height
		&& Draw( colors, kBlack ) && colors.GetWidth() == width && colors.GetHeight() == height
		&& PartColorGlyphs( white.GetImageByteBuffer(), colors.GetImageByteBuffer(), fImageData.GetImageByteBuffer(), width * height );
}

// Draws the mask and its color glyphs together, so that both agree: the user can switch high-contrast text between two drawings
void
AndroidTextBitmap::DrawMask( Rtt_Allocator * context ) const
{
	if ( Draw( fImageData, 0 ) && fOther && ! DrawColorGlyphs( context, fOther->fImageData ) )
	{
		AndroidImageData& colors = fOther->fImageData;
		colors.SetWidth( Width() );
		colors.SetHeight( Height() );
		if ( colors.CreateImageByteBuffer() )
		{
			memset( colors.GetImageByteBuffer(), 0, fOther->NumBytes() );
		}
	}
}

PlatformBitmap*
AndroidTextBitmap::NewColorGlyphs( Rtt_Allocator* context )
{
	AndroidTextBitmap *result = Rtt_NEW( context, AndroidTextBitmap( * context, *this ) );
	if ( ! GetBits( context ) || ! DrawColorGlyphs( context, result->fImageData ) )
	{
		Rtt_DELETE( result );
		return NULL;
	}
	fOther = result;
	return result;
}

const void * 
AndroidTextBitmap::GetBits( Rtt_Allocator * context ) const
{
	const void * bits = Super::GetBits( context );
	if (NULL == bits)
	{
		if ( ! fIsColor )
		{
			DrawMask( context );
		}
		else if ( fOther )
		{
			fOther->DrawMask( context );
			fOther->FreeBits();
		}
		bits = Super::GetBits( context );
	}
	return bits;
}

PlatformBitmap::Format 
AndroidTextBitmap::GetFormat() const
{
	return fIsColor ? PlatformBitmap::kRGBA : PlatformBitmap::kMask;
}

// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

