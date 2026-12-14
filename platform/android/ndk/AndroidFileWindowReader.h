//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#ifndef _AndroidFileWindowReader_H__
#define _AndroidFileWindowReader_H__

#include "ALmixer_RWops.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Reads [offset, offset + length) of fd as a whole file; owns fd (close() closes it) unless it returns NULL. */
ALmixer_RWops* AndroidFileWindowReader_Create(int fd, int64_t offset, int64_t length);

#ifdef __cplusplus
}
#endif

#endif // _AndroidFileWindowReader_H__
