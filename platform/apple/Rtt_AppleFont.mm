//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include "Core/Rtt_Build.h"
#include "Rtt_AppleFont.h"


#ifdef Rtt_MAC_ENV
	#import <AppKit/NSFont.h>
	#import <AppKit/NSFontManager.h>
#elif defined( Rtt_IPHONE_ENV ) || defined( Rtt_TVOS_ENV )
	#import <UIKit/UIFont.h>
	#import <CoreText/CoreText.h>
#else
	#error Unsupported platform
#endif


namespace Rtt
{

NSMutableDictionary<NSString*, NSString*>* AppleFontHelper::sFontCache = nil;
NSMutableDictionary<NSString*, id>* AppleFontHelper::sFileFontCache = nil;
NSMutableSet<NSURL*>* AppleFontHelper::sActivatedFonts = nil;

static bool ShouldSkipFontRegistration()
{
	static id sValue = [[[NSBundle mainBundle] objectForInfoDictionaryKey:@"CoronaSkipFontRegistration"] retain];
	return [sValue respondsToSelector:@selector(boolValue)] && [sValue boolValue];
}

static NSString* ResolvedPath( NSURL *url )
{
	return [[url path] stringByResolvingSymlinksInPath];
}

static bool IsRegisteredFromAnotherFile( AppleFont *font, NSString *filePath, NSSet<NSURL*> *activatedFonts )
{
	NSURL *url = [(NSURL *)CTFontCopyAttribute( (CTFontRef)font, kCTFontURLAttribute ) autorelease];
	NSString *path = ResolvedPath( url );
	if ( ! path || [path isEqualToString:[filePath stringByResolvingSymlinksInPath]] )
	{
		return false;
	}

	NSNumber *scope = [(NSNumber *)CTFontCopyAttribute( (CTFontRef)font, kCTFontRegistrationScopeAttribute ) autorelease];
	if ( [scope unsignedIntValue] == kCTFontManagerScopeProcess )
	{
		return true;
	}

	// iOS can report no scope for any font: look for the files registered here, and for those of the app, which iOS registers if UIAppFonts lists them
	for (NSURL *activatedFont in activatedFonts)
	{
		if ( [path isEqualToString:ResolvedPath( activatedFont )] )
		{
			return true;
		}
	}
	return [path hasPrefix:[ResolvedPath( [[NSBundle mainBundle] bundleURL] ) stringByAppendingString:@"/"]];
}

static id DescriptorFromFile( NSString *filePath, NSString *postScriptName )
{
	NSArray *descriptors = [(NSArray *)CTFontManagerCreateFontDescriptorsFromURL( (CFURLRef)[NSURL fileURLWithPath:filePath] ) autorelease];
	for (id descriptor in descriptors)
	{
		NSString *name = [(NSString *)CTFontDescriptorCopyAttribute( (CTFontDescriptorRef)descriptor, kCTFontNameAttribute ) autorelease];
		if ( [name isEqualToString:postScriptName] )
		{
			return descriptor;
		}
	}
	return nil;
}

static AppleFont* FontFromDescriptor( id descriptor, Rtt_Real size )
{
	return [(AppleFont *)CTFontCreateWithFontDescriptor( (CTFontDescriptorRef)descriptor, size, NULL ) autorelease];
}

AppleFont* AppleFontHelper::AllocNativeFont( const char *fontName, Rtt_Real size, NSString *directory )
{
	AppleFont *fFont = [AppleFont fontWithName:[NSString stringWithUTF8String:fontName] size:size];
	
	NSString* dirWithFont = nil;
	if ( ! fFont )
	{
		if ( ! directory )
		{
			// Default font location to main app bundle location
			directory = [[NSBundle mainBundle] resourcePath];
		}
		dirWithFont = [NSString pathWithComponents:@[directory, [NSString stringWithUTF8String:fontName]]];
		
		id descriptor = [sFileFontCache objectForKey:dirWithFont];
		NSString *postScriptName = [sFontCache objectForKey:dirWithFont];
		if ( descriptor )
		{
			fFont = FontFromDescriptor( descriptor, size );
		}
		else if ( postScriptName )
		{
			fFont = [AppleFont fontWithName:postScriptName size:size];
		}
	}
	
	if( ! fFont )
	{
		NSString *filePath = nil;
		NSString *postScriptName = nil;
		
		// iterate though possible files and attempt to register and load fonts from them. First past the post wins.
		for (NSString* extension in @[ @"", @".ttf", @".otf", @".ttc" ])
		{
			filePath = [dirWithFont stringByAppendingString:extension];
			BOOL isDirectory = NO;
			if ( ! [[NSFileManager defaultManager] fileExistsAtPath:filePath isDirectory:&isDirectory] )
			{
				filePath = nil;
			}
			if ( isDirectory )
			{
				filePath = nil;
			}
			postScriptName = nil;
			// file exists, attempt to obtain font face from it and load it if necessary
			if ( filePath )
			{
				NSData *inData = [NSData dataWithContentsOfFile:filePath];
				if (inData)
				{
					CGDataProviderRef provider = CGDataProviderCreateWithCFData((CFDataRef)inData);
					if ( provider )
					{
						CGFontRef cgFont = CGFontCreateWithDataProvider(provider);
						if ( cgFont )
						{
							postScriptName = (NSString *)CGFontCopyPostScriptName(cgFont);
							CFRelease(cgFont);
						}
						CFRelease(provider);
					}
				}
				
				// file has a face name. It is a font.
				if ( postScriptName )
				{
					// if font was already registered, attempt to access it by face name
					fFont = [AppleFont fontWithName:postScriptName size:size];
					
					// if the face name belongs to another file, or no file may be registered, use this file without registering it
					if ( fFont ? IsRegisteredFromAnotherFile( fFont, filePath, sActivatedFonts ) : ShouldSkipFontRegistration() )
					{
						id descriptor = DescriptorFromFile( filePath, postScriptName );
						if ( descriptor )
						{
							if ( ! sFileFontCache )
							{
								sFileFontCache = [[NSMutableDictionary alloc] init];
							}
							[sFileFontCache setObject:descriptor forKey:dirWithFont];
							fFont = FontFromDescriptor( descriptor, size );
						}
					}

					// font was not registered yet. Attempt to register it and try to get reference again.
					if ( ! fFont )
					{
						CFErrorRef error;
						NSURL * fontFileUrl = [NSURL fileURLWithPath:filePath];
						if ( CTFontManagerRegisterFontsForURL((__bridge CFURLRef)fontFileUrl, kCTFontManagerScopeProcess, &error) )
						{
							if( ! sActivatedFonts )
							{
								sActivatedFonts = [[NSMutableSet alloc] init];
							}
							[sActivatedFonts addObject:fontFileUrl];
						}
						else
						{
							CFStringRef errorDescription = CFErrorCopyDescription(error);
							Rtt_LogException("Failed to register font: %s (%s)", fontName, [(NSString*)errorDescription UTF8String]);
							CFRelease(errorDescription);
						}
						fFont = [AppleFont fontWithName:postScriptName size:size];
					}
				}
			}
			
			// Stop looking for a font file if we already found one
			if ( fFont )
			{
				if ( ! sFontCache )
				{
					sFontCache = [[NSMutableDictionary alloc] init];
				}
				[sFontCache setObject:postScriptName forKey:dirWithFont];
			}
			[postScriptName release];
			if ( fFont )
			{
				break;
			}
		}
	}
	
	if ( ! fFont )
	{
		Rtt_LogException( "WARNING: The font (%s) could not be found. Using system font instead.\n", (fontName ? fontName : "null") );
		fFont = [AppleFont systemFontOfSize:size];
	}
	
	[fFont retain];
	return fFont;
}

void AppleFontHelper::ClearCacheAndLoadedFonts()
{
	CFErrorRef error;
	for (NSURL *fontFileURL in sActivatedFonts)
	{
		if (CTFontManagerUnregisterFontsForURL((__bridge CFURLRef)fontFileURL,
											   kCTFontManagerScopeProcess,
											   &error))
		{
			Rtt_TRACE(("Deactivated fonts in '%s'", [[fontFileURL path] UTF8String]));
		}
		else
		{
			Rtt_TRACE_SIM(("Failed to deactivate fonts in file '%s'", [[fontFileURL path] UTF8String]));
		}
	}
	
	[sActivatedFonts release];
	[sFontCache release];
	[sFileFontCache release];
	
	sActivatedFonts = nil;
	sFontCache = nil;
	sFileFontCache = nil;
}
	
}
