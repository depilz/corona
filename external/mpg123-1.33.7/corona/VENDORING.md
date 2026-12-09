# libmpg123 1.33.7

The MP3 decoder behind `audio.loadSound` and `audio.loadStream` on Android and Linux, through ALmixer's
adapter `external/ALmixer/Isolated/LGPL/mpg123.c`. Other platforms decode MP3 with the system (Core Audio,
DirectX) and do not build this library.

## Source

- `mpg123-1.33.7.tar.bz2` from the mpg123 project's download site, <https://mpg123.org/download/>
- sha256 `31d0e35a4ca567ec9b5ebda6c3062bb4435d6d3eacd6ef0d95cadd7854dc03ee`
- Licence: LGPL 2.1 (`COPYING`)

## What is kept

Byte-exact copies of these tarball files, 101 in all; nothing in them is edited:

- `COPYING`, `AUTHORS`, `NEWS.libmpg123`, `README`
- `src/version.h` (read by `libmpg123.c`)
- `src/libmpg123/*.c`, `src/libmpg123/*.h` and the 11 `src/libmpg123/*neon64*.S`
- `src/compat/`, `src/common/`, `src/include/`, whole

The player, libout123, libsyn123, the other assembly, the docs and the autotools and CMake build files are
left out, except `src/compat/Makemodule.am` and `src/common/Makemodule.am`, which come with those whole
directories; no build here reads them.

`corona/` is ours: `config.h` (in place of configure's), `mpg123.cmake` (sources, include directories and
definitions, shared by both platforms), `sources.txt` (the one list of C files every build compiles),
`CMakeLists.txt` (the Android shared library `mpg123`, `libmpg123.so`) and this file. Linux compiles the same
list into its executables through `mpg123.cmake`.

## Configuration

Decoded PCM was compared with the 1.13.1 copy this replaces, on 470 MPEG-2 Layer III files and on generated
MPEG-1, MPEG-2 and MPEG-2.5 files (stereo, joint stereo, VBR, ABR, free format, CRC, ID3 tags, Layer II).

- Float synth with `ACCURATE_ROUNDING` on every target: every decoded length is identical to 1.13.1's and
  every sample is within 1 LSB of it (about half the samples move by 1). Without accurate rounding the
  NEON64 synth strays up to 7 LSB.
- arm64 uses the NEON64 synth (`OPT_NEON64`), chosen at build time; armeabi-v7a, x86, x86_64 and Linux use
  the generic C synth (`OPT_GENERIC`). A run-time choice (`OPT_MULTI`) would install a process-wide SIGILL
  handler to probe the CPU.
- `GAPLESS` is off: with it, 4 of the 470 files decode shorter (encoder delay and padding removed).
- `USE_NEW_HUFFTABLE` is on: without it decoding takes 43-47% longer.
- `SIZEOF_OFF_T` follows `__LP64__`. Code that includes `mpg123.h` must not define `_FILE_OFFSET_BITS`: the
  32-bit libraries export only the plain function names.

## Updating

Replace the kept files from the new tarball and check that the list above still builds (`sources.txt`
names the C files; a file that moved or was added goes there). Compare the new `src/config.h.in` with
`corona/config.h`: a missing `SIZEOF_OFF_T` or `ASMALIGN_BALIGN` fails the build, a missing
`USE_NEW_HUFFTABLE` only slows decoding.

The adapter relies on how the library ends a file: after `MPG123_DONE` it looks for a frame header within
1024 bytes after the last decoded frame. A file cut inside a frame fails to load whole (`audio.loadSound`)
or compressed; as a stream (`audio.loadStream`) it plays up to the cut and ends there, its completion
callback reports `completed = false` and its channel is freed. Recheck both with truncated files after an
update.
