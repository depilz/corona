//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#define _FILE_OFFSET_BITS 64 /* 64-bit pread offsets on 32-bit Android */

#include "AndroidFileWindowReader.h"

#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define FILE_WINDOW_BUFFER_BYTES 16384

typedef struct
{
	ALmixer_RWops rw_ops; /* first, so an ALmixer_RWops* is also a FileWindow* */
	int fd;
	int64_t offset;
	int64_t length;
	int64_t position;
	int64_t bufferStart; /* window position of buffer[0] */
	size_t bufferFill; /* bytes of buffer that hold the window's bytes */
	unsigned char buffer[FILE_WINDOW_BUFFER_BYTES];
} FileWindow;

/* Matches stdio's seek as ALmixer uses it: returns the new position, may pass the end, -1 below 0. Only moves the
 * position: the buffer holds the same bytes wherever it is read from. */
static long FileWindow_Seek(ALmixer_RWops* rw_ops, long offset, int whence)
{
	FileWindow* window = (FileWindow*)rw_ops;
	int64_t origin;
	switch (whence)
	{
		case SEEK_SET:
			origin = 0;
			break;
		case SEEK_CUR:
			origin = window->position;
			break;
		case SEEK_END:
			origin = window->length;
			break;
		default:
			return -1;
	}
	if (origin + offset < 0)
	{
		return -1;
	}
	window->position = origin + offset;
	return (long)window->position;
}

/* Reads wanted bytes from window position at, fewer only at the file's end or an error. pread keeps readers of one
 * file independent. */
static size_t FileWindow_ReadAt(FileWindow* window, int64_t at, char* ptr, size_t wanted)
{
	size_t done = 0;
	while (done < wanted)
	{
		ssize_t count = pread(window->fd, ptr + done, wanted - done, window->offset + at + done);
		if ((count < 0) && (EINTR == errno))
		{
			continue;
		}
		if (count <= 0)
		{
			break;
		}
		done += (size_t)count;
	}
	return done;
}

/* Matches fread: advances by every byte read, returns whole items. Small reads come from a read-ahead buffer, so a
 * decoder reading a few bytes at a time costs one pread per buffer; reads of a buffer or more go straight to pread. */
static size_t FileWindow_Read(ALmixer_RWops* rw_ops, void* ptr, size_t size, size_t nitems)
{
	FileWindow* window = (FileWindow*)rw_ops;
	int64_t remaining = window->length - window->position;
	size_t wanted = size * nitems;
	size_t done = 0;
	if ((0 == size) || (remaining <= 0))
	{
		return 0;
	}
	if ((int64_t)wanted > remaining)
	{
		wanted = (size_t)remaining;
	}
	while (done < wanted)
	{
		int64_t at = window->position + done;
		size_t chunk = wanted - done;
		size_t inBuffer;
		if ((at < window->bufferStart) || (at >= window->bufferStart + (int64_t)window->bufferFill))
		{
			if (chunk >= FILE_WINDOW_BUFFER_BYTES)
			{
				done += FileWindow_ReadAt(window, at, (char*)ptr + done, chunk);
				break;
			}
			window->bufferStart = at;
			window->bufferFill = FileWindow_ReadAt(window, at, (char*)window->buffer,
				(window->length - at < FILE_WINDOW_BUFFER_BYTES) ? (size_t)(window->length - at) : FILE_WINDOW_BUFFER_BYTES);
			if (0 == window->bufferFill)
			{
				break;
			}
		}
		inBuffer = (size_t)(at - window->bufferStart);
		if (chunk > window->bufferFill - inBuffer)
		{
			chunk = window->bufferFill - inBuffer;
		}
		memcpy((char*)ptr + done, window->buffer + inBuffer, chunk);
		done += chunk;
	}
	window->position += done;
	return done / size;
}

static size_t FileWindow_Write(ALmixer_RWops* rw_ops, const void* ptr, size_t size, size_t nitems)
{
	return 0;
}

/* Closes the fd and frees the reader; ALmixer may call it itself (SoundDecoder_NewSample on an unsupported file). */
static int FileWindow_Close(ALmixer_RWops* rw_ops)
{
	int status;
	if (NULL == rw_ops)
	{
		return 0;
	}
	status = close(((FileWindow*)rw_ops)->fd);
	free(rw_ops);
	return status;
}

ALmixer_RWops* AndroidFileWindowReader_Create(int fd, int64_t offset, int64_t length)
{
	FileWindow* window = (FileWindow*)calloc(1, sizeof(FileWindow));
	if (NULL == window)
	{
		return NULL;
	}
	window->rw_ops.seek = FileWindow_Seek;
	window->rw_ops.read = FileWindow_Read;
	window->rw_ops.write = FileWindow_Write;
	window->rw_ops.close = FileWindow_Close;
	window->fd = fd;
	window->offset = offset;
	window->length = length;
	return &window->rw_ops;
}
