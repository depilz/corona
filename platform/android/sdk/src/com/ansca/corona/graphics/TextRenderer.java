//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona.graphics;


/** Class used to easily render text to a bitmap. */
public class TextRenderer {
	/** Context needed to access the font and its typeface. */
	private android.content.Context fContext;

	/** Stores font settings such as font name, font size, bold style, etc. */
	private FontSettings fFontSettings;

	/** The text alignment such as LEFT, CENTER, or RIGHT. */
	private HorizontalAlignment fHorizontalAlignment;

	/** Set true if LEFT and RIGHT are the sides of the bitmap instead of the start and end of each paragraph. */
	private boolean fIsHorizontalAlignmentPhysical;

	/** Number of pixels wide where text wrapping will occur. Set to zero for no wrapping. */
	private int fWrapWidth;

	/** Number of pixels wide until text is clipped. Set to zero for no clipping. */
	private int fClipWidth;

	/** Number of pixels high until text is clipped. Set to zero for no clipping. */
	private int fClipHeight;

	/** The text to be rendered. */
	private String fText;

	/** The ARGB color to draw with in a bitmap of colors, or 0 to draw a mask. */
	private int fColor;

	private float fBaselineOffset;

	/** Number of pixels added to the left and to the right of the bitmap for glyphs that reach over its sides. */
	private int fBleedX;

	/** Number of pixels added above and below the bitmap for glyphs that reach over its top or bottom. */
	private int fBleedY;

	/** Static collection of reusable TextPaint objects to be used by all instances of this text renderer. */
	private static java.util.HashMap<android.graphics.Typeface, android.text.TextPaint> sTextPaintCollection =
						new java.util.HashMap<android.graphics.Typeface, android.text.TextPaint>();

	private static Boolean _isHighContrastTextRet = null;
	private boolean isHighContrastTextEnabled() {
		if(_isHighContrastTextRet == null) {
			try {
				android.view.accessibility.AccessibilityManager accessibilityManager = (android.view.accessibility.AccessibilityManager) fContext.getSystemService(android.content.Context.ACCESSIBILITY_SERVICE);
				java.lang.reflect.Method isHighContrast = accessibilityManager.getClass().getMethod("isHighTextContrastEnabled");
				Object result = isHighContrast.invoke(accessibilityManager);
				if (result instanceof Boolean) {
					_isHighContrastTextRet = (boolean) result;
				}
			}
			catch (Throwable e) {
				android.util.Log.e("Corona", "Error while determining high contrast text accessibility setting", e);
			}
			if(_isHighContrastTextRet == null) {
				_isHighContrastTextRet = false;
			}
		}

		return _isHighContrastTextRet;
	}

	/**
	 * Creates a new text renderer.
	 * @param context Context needed to access the system's fonts. Cannot be null.
	 */
	public TextRenderer(android.content.Context context) {
		// Validate.
		if (context == null) {
			throw new NullPointerException();
		}

		// Initialize member variables.
		fContext = context;
		fFontSettings = new FontSettings();
		fHorizontalAlignment = HorizontalAlignment.LEFT;
		fIsHorizontalAlignmentPhysical = false;
		fWrapWidth = 0;
		fClipWidth = 0;
		fClipHeight = 0;
		fText = "";
	}

	/**
	 * Gets the context used to access the system's fonts.
	 * @return Returns a reference to the Android context.
	 */
	public android.content.Context getContext() {
		return fContext;
	}

	/**
	 * Gets the modifiable font settings that this text renderer will use.
	 * <p>
	 * The caller is expected to set the font name, font size, and font style via the returned settings object.
	 * @return Returns this text renderer's font settings.
	 */
	public FontSettings getFontSettings() {
		return fFontSettings;
	}

	/**
	 * Gets the horizontal alignment that this renderer will use.
	 * @return Returns the alignment such as LEFT, CENTER, or RIGHT.
	 */
	public HorizontalAlignment getHorizontalAlignment() {
		return fHorizontalAlignment;
	}

	/**
	 * Sets the horizontal alignment that this renderer will use.
	 * @param value The alignment such as LEFT, CENTER, or RIGHT.
	 *              <p>
	 *              Cannot be null or else an exception will be thrown.
	 */
	public void setHorizontalAlignment(HorizontalAlignment value) {
		if (value == null) {
			throw new NullPointerException();
		}
		fHorizontalAlignment = value;
	}

	/**
	 * Sets if LEFT and RIGHT are the sides of the bitmap instead of the start and end of each paragraph.
	 * @param value Set true to keep right-to-left paragraphs on the side that the alignment names.
	 */
	public void setHorizontalAlignmentPhysical(boolean value) {
		fIsHorizontalAlignmentPhysical = value;
	}

	/**
	 * Gets the width in pixels that text wrapping will occur on.
	 * @return Returns the number of pixels wide that text wrapping will occur on.
	 *         <p>
	 *         Returns 0 if text wrapping is not enabled.
	 */
	public int getWrapWidth() {
		return fWrapWidth;
	}

	/**
	 * Sets the number of pixels wide until the text wraps to the next line.
	 * @param value The number of pixels until text should wrap to the next line.
	 *              <p>
	 *              Set to 0 to disable text wrapping.
	 */
	public void setWrapWidth(int value) {
		if (value < 0) {
			value = 0;
		}
		fWrapWidth = value;
	}

	/**
	 * Gets the number of pixels until the render clips text.
	 * <p>
	 * Note that the bitmap returned by createBitmap() will never be larger than this width.
	 * @return Returns the number of pixels wide until this renderer clips text.
	 *         <p>
	 *         Returns 0 if clipping is not enabled, meaning that this renderer will draw
	 *         text as wide as the given text requires.
	 */
	public int getClipWidth() {
		return fClipWidth;
	}

	/**
	 * Sets the number of pixels until this renderer clips text.
	 * <p>
	 * Note that the bitmap returned by createBitmap() will never be larger than this width.
	 * @param value The number of pixels wide until this renderer clips text.
	 *              <p>
	 *              Set to 0 disable clipping. This means that this renderer will draw text
	 *              as wide as the text requires.
	 *              <p>
	 *              If you are rendering text for OpenGL, then this width should be set to
	 *              the maximum texture size.
	 */
	public void setClipWidth(int value) {
		if (value < 0) {
			value = 0;
		}
		fClipWidth = value;
	}

	/**
	 * Gets the number of pixels until the render clips text.
	 * <p>
	 * Note that the bitmap returned by createBitmap() will never be larger than this height, not counting getBleedY().
	 * @return Returns the number of pixels high until this renderer clips text.
	 *         <p>
	 *         Returns 0 if clipping is not enabled, meaning that this renderer will draw
	 *         text as wide as the given text requires.
	 */
	public int getClipHeight() {
		return fClipHeight;
	}

	/**
	 * Sets the number of pixels until this renderer clips text.
	 * <p>
	 * Note that the bitmap returned by createBitmap() will never be larger than this height, not counting getBleedY().
	 * @param value The number of pixels high until this renderer clips text.
	 *              <p>
	 *              Set to 0 disable clipping. This means that this renderer will draw text
	 *              as high as the text requires.
	 *              <p>
	 *              If you are rendering text for OpenGL, then this height should be set to
	 *              the maximum texture size.
	 */
	public void setClipHeight(int value) {
		if (value < 0) {
			value = 0;
		}
		fClipHeight = value;
	}

	/**
	 * Gets the text to be rendered.
	 * @return Returns the text to be rendered.
	 */
	public String getText() {
		return fText;
	}

	/**
	 * Sets the text to be rendered.
	 * @param value Reference to the text to be rendered. Can be null or empty string.
	 */
	public void setText(String value) {
		if (value == null) {
			value = "";
		}
		fText = value;
	}

	/** Sets the ARGB color to draw with, or 0 for a mask. With a color, createBitmap() returns null while high-contrast text is on. */
	public void setColor(int value) {
		fColor = value;
	}

	public float getBaselineOffset(){
		return fBaselineOffset;
	}

	public int getBleedX() {
		return fBleedX;
	}

	public int getBleedY() {
		return fBleedY;
	}

	/** Finds how far the glyphs reach over a bitmap of the given size, which has the text's top-left corner at its own. */
	private void updateBleed(
		android.text.Layout layout, android.text.TextPaint textPaint, int width, int height, boolean isCutAtHeight)
	{
		float overX = 0;
		int overY = 0;
		android.graphics.Rect bounds = new android.graphics.Rect();
		for (int line = 0; (line < layout.getLineCount()) && (layout.getLineTop(line) < height); line++) {
			int start = layout.getLineStart(line);
			int end = layout.getLineVisibleEnd(line);
			String text = fText.substring(start, end);
			if (java.text.Bidi.requiresBidi(text.toCharArray(), 0, text.length())) {
				// On its own, a line would take its direction from its first letter
				text = ((layout.getParagraphDirection(line) == android.text.Layout.DIR_LEFT_TO_RIGHT) ? '\u200E' : '\u200F') + text;
			}
			textPaint.getTextBounds(text, 0, text.length(), bounds);
			if (bounds.isEmpty()) {
				continue;
			}
			// The bounds can be a pixel short at the sides, and leave out the room a tab takes
			float left = layout.getLineLeft(line);
			float right = left + bounds.right + Math.max(0, layout.getLineMax(line) - textPaint.measureText(text));
			overX = Math.max(overX, 1 + Math.max(-(left + bounds.left), right - width));
			int baseline = layout.getLineBaseline(line);
			overY = Math.max(overY, -(baseline + bounds.top));
			if (!isCutAtHeight) {
				overY = Math.max(overY, baseline + bounds.bottom - height);
			}
		}

		// Even numbers keep the width a multiple of 4
		int limit = (int)Math.ceil(textPaint.getTextSize());
		fBleedX = (Math.min((int)Math.ceil(overX), limit) + 1) & ~1;
		fBleedY = Math.min(overY, limit);
		if (fClipWidth > 0) {
			fBleedX = Math.min(fBleedX, ((fClipWidth - width) / 2) & ~1);
			fBleedY = Math.min(fBleedY, Math.max(0, (fClipWidth - height) / 2));
		}
	}

	/**
	 * Gets the text with the opposite alignment set on each right-to-left paragraph if the alignment is physical.
	 * @param layout The layout of the text without these alignments, which tells the direction of each paragraph.
	 * @return Returns the text itself if none of its paragraphs needs the opposite alignment.
	 */
	private CharSequence getAlignedText(android.text.Layout layout) {
		if (!fIsHorizontalAlignmentPhysical || (fHorizontalAlignment == HorizontalAlignment.CENTER)) {
			return fText;
		}

		android.text.Layout.Alignment oppositeAlignment = (fHorizontalAlignment == HorizontalAlignment.LEFT) ?
					android.text.Layout.Alignment.ALIGN_OPPOSITE : android.text.Layout.Alignment.ALIGN_NORMAL;
		android.text.SpannableString alignedText = null;
		for (int line = 0; line < layout.getLineCount(); line++) {
			int start = layout.getLineStart(line);
			boolean isParagraphStart = (start == 0) || (fText.charAt(start - 1) == '\n');
			if (!isParagraphStart || (layout.getParagraphDirection(line) != android.text.Layout.DIR_RIGHT_TO_LEFT)) {
				continue;
			}
			if (alignedText == null) {
				alignedText = new android.text.SpannableString(fText);
			}
			int newlineIndex = fText.indexOf('\n', start);
			alignedText.setSpan(
						new android.text.style.AlignmentSpan.Standard(oppositeAlignment), start,
						(newlineIndex < 0) ? fText.length() : newlineIndex + 1, android.text.Spanned.SPAN_PARAGRAPH);
		}
		return (alignedText != null) ? alignedText : fText;
	}

	/**
	 * Creates a new bitmap with text drawn to it according to the settings applied to this renderer.
	 * @return Returns a bitmap with text drawn to it.
	 *         <p>
	 *         Returns null if setText() was given a null or empty string.
	 */
	public android.graphics.Bitmap createBitmap() {
		fBleedX = 0;
		fBleedY = 0;

		// Do not continue if this renderer has no text to render or invalid configuration.
		if ((fText == null) || (fText.length() <= 0) || (fFontSettings.getPointSize() <= 0)) {
			return null;
		}
		if ((fColor != 0) && isHighContrastTextEnabled()) {
			return null;
		}

		// Fetch the typeface for the given font settings.
		FontServices fontServices = new FontServices(fContext);
		if (fontServices == null) {
			return null;
		}
		android.graphics.Typeface typeface = fontServices.fetchTypefaceFor(fFontSettings);
		if (typeface == null) {
			return null;
		}

		// Fetch a text painter for the current font settings.
		android.text.TextPaint textPaint;
		synchronized (sTextPaintCollection) {
			// Attempt to fetch a cached text painter.
			textPaint = sTextPaintCollection.get(typeface);
		}
		if (textPaint == null) {
			// Cached text painter not found. Create a new one and cache it to the collection.
			textPaint = new android.text.TextPaint();
			textPaint.setARGB(255, 255, 255, 255);
			textPaint.setAntiAlias(true);
			textPaint.setTextAlign(android.graphics.Paint.Align.LEFT);
			textPaint.setTypeface(typeface);
			synchronized (sTextPaintCollection) {
				sTextPaintCollection.put(typeface, textPaint);
			}
		}

		// Apply this renderer's font size to the text painter.
		textPaint.setTextSize(fFontSettings.getPointSize());

		// Determine how wide the bitmap needs to be to fit all of the rendered text.
		int width = fWrapWidth;
		if (width <= 0) {
			// A text wrapping width has not been provided. Calculate a width that will fit all of the text.
			// Note: The below method can return a fractional width, so we need to round up to the next pixel.
			width = (int)(android.text.StaticLayout.getDesiredWidth(fText, textPaint) + 1.0f);
			if (width < 1) {
				width = 1;
			}
		}
		
		// Create a text layout. This does text wrapping for us and determines the pixel height required.
		android.text.StaticLayout layout = new android.text.StaticLayout(
					fText, textPaint, width, fHorizontalAlignment.toAndroidTextLayoutAlignment(), 1, 1, true);
		CharSequence alignedText = getAlignedText(layout);
		if (alignedText != fText) {
			layout = new android.text.StaticLayout(
						alignedText, textPaint, width, fHorizontalAlignment.toAndroidTextLayoutAlignment(), 1, 1, true);
		}
		
		// Calculate a pixel width and height for the bitmap that the above text layout will be drawn to.
		// This will constrain the width and height to the given clipping width and height.
		int height = fClipHeight;
		if (height <= 0) {
			height = layout.getHeight();
			if (height < 1) {
				height = 1;
			}
		}
		if ((fClipWidth > 0) && (width > fClipWidth)) {
			width = fClipWidth;
		}
		if ((fClipHeight > 0) && (height > fClipHeight)) {
			height = fClipHeight;
		}

		// Round the pixel width up/down if it does not fit within the byte packing alignment.
		// This must be done for 8-bit grayscale images or else rendering issues will occur.
		int bytePackingAlignmentDelta = width % 4;
		if (bytePackingAlignmentDelta > 0) {
			width += 4 - bytePackingAlignmentDelta;
			if (width > fClipWidth) {
				width -= 4;
			}
		}
		
		// A text that does not fit the height that it was given stays cut there.
		boolean isCutAtHeight = (fClipHeight > 0) && (layout.getHeight() > height);
		updateBleed(layout, textPaint, width, height, isCutAtHeight);

		// Draw the text to a bitmap.
		android.graphics.Bitmap bitmap = null;
		try {
			if((fColor == 0) && !isHighContrastTextEnabled()) {
				bitmap = android.graphics.Bitmap.createBitmap(width + 2 * fBleedX, height + 2 * fBleedY, android.graphics.Bitmap.Config.ALPHA_8);
			} else {
				bitmap = android.graphics.Bitmap.createBitmap(width + 2 * fBleedX, height + 2 * fBleedY, android.graphics.Bitmap.Config.ARGB_8888);
			}
			android.graphics.Canvas canvas = new android.graphics.Canvas(bitmap);
			canvas.translate(fBleedX, fBleedY);
			if (isCutAtHeight) {
				canvas.clipRect(-fBleedX, -fBleedY, width + fBleedX, height);
			}
			textPaint.setColor((fColor != 0) ? fColor : android.graphics.Color.WHITE);
			layout.draw(canvas);
			fBaselineOffset = height*0.5f + textPaint.getFontMetrics().top;
		}
		catch (Exception ex) {
			ex.printStackTrace();
		}
		catch (OutOfMemoryError ex) {
			// The colors take four times the memory of the mask, and the text can be drawn without them
			if (fColor == 0) {
				throw ex;
			}
			return null;
		}

		// Return a bitmap with the rendered text.
		return bitmap;
	}
}
