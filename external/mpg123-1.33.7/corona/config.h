/* libmpg123 build configuration for Android and Linux, written by hand in place of configure's.
 * GAPLESS stays undefined: gapless trimming would drop encoder delay and padding samples and so
 * shorten decoded sounds. The decoder choice (OPT_*, REAL_IS_FLOAT, NO_REAL) is set per ABI in
 * mpg123.cmake. */
#ifndef CORONA_MPG123_CONFIG_H
#define CORONA_MPG123_CONFIG_H

/* Keeps the NEON64 and generic synths within 1 LSB of each other; NEON64 strays up to 7 without. */
#define ACCURATE_ROUNDING 1
#define IEEE_FLOAT 1
/* Without it decoding takes about 45% longer. */
#define USE_NEW_HUFFTABLE 1
#define FRAME_INDEX 1
#define INDEX_SIZE 1000
#define ASMALIGN_BALIGN 1

#ifdef __LP64__
#define SIZEOF_OFF_T 8
#else
#define SIZEOF_OFF_T 4
#endif

#define HAVE_STRERROR 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_DIRENT_H 1

#endif
