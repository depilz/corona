
"libogg" version:
	1.3.6

"libvorbis" version:
	1.3.7, plus these later fixes from the libvorbis main branch, each applied as its own commit:
	bb4047de4c05712bf1fd49b9584c360b8e4e0adf  sharedbook: cast to unsigned to avoid undefined shift
	28965ede851bb9c1ce5cc0ed733fdf4ebd3d4241  Replace alloca with _ogg_malloc in vorbis_book_init_decode
	a629068dc7fe8196cb21e351ebff8bf9fc215212  Check return values of _ogg_malloc/_ogg_calloc in vorbis_book_init_decode
	1b75110b5a2754ba1931d82dd83cb822b266a21d  [vorbisfile] Fix use-after-free in ov_pcm_page_seek

Downloaded From:
   https://github.com/xiph/ogg (tag v1.3.6)
   https://github.com/xiph/vorbis (tag v1.3.7)
   Each folder holds the tag's tree as "git archive" produces it; libvorbis also carries the four fixes above.

Summary:
The "libogg" library is used to decode the *.ogg container format.  The "libvorbis" library is used to decode the Ogg Vorbis audio data contained within the *.ogg file.  The "libvorbis" library depends on the "libogg" library and there folder must be side-by-side in order to compile them both.

This library is used by Corona on the Win32 platform.
