#ifdef ALMIXER_COMPILE_WITHOUT_SDL

/*
 * SDL_sound Core Audio backend
 * Copyright (C) 2010 Eric Wing <ewing . public @ playcontrol.net>
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#if HAVE_CONFIG_H
#  include <config.h>
#endif

#ifdef __APPLE__

#include <stddef.h> /* NULL */
#include <stdio.h> /* printf */
#include <al.h>
#include <arpa/inet.h> /* htonl */
#include <pthread.h>
#include <AudioToolbox/AudioToolbox.h>

#include "SoundDecoder.h"

#include "SoundDecoder_Internal.h"

#define CONVERTER_CACHE_SIZE 8
#define PACKET_CHUNK_BYTES (64 * 1024)
/* Larger converter fills decode slower: one fill for a whole-file buffer takes about twice as long. */
#define CONVERTER_FILL_FRAMES 8192

typedef struct CoreAudioPacketReader
{
	AudioFileID audioFileID;
	AudioStreamBasicDescription fileFormat;
	AudioConverterRef converter;
	unsigned int generation;
	int reused;
	int cacheable;
	int decodedAny;
	void* cookie;
	UInt32 cookieSize;
	char* chunk;
	UInt32 chunkBytes;
	AudioStreamPacketDescription* packetDescriptions;
	UInt32 packetsPerChunk;
	SInt64 nextPacket;
	UInt32 primingFrames;
	SInt64 validFrames;
	UInt32 primingFramesLeft;
	SInt64 validFramesLeft;
} CoreAudioPacketReader;

typedef struct CoreAudioIdleConverter
{
	AudioStreamBasicDescription inputFormat;
	AudioStreamBasicDescription outputFormat;
	AudioConverterRef converter;
} CoreAudioIdleConverter;

static pthread_mutex_t s_converterCacheMutex = PTHREAD_MUTEX_INITIALIZER;
static CoreAudioIdleConverter s_idleConverters[CONVERTER_CACHE_SIZE];
static unsigned int s_converterGeneration = 0;

typedef struct CoreAudioFileContainer
{
	AudioFileID* audioFileID;
	ExtAudioFileRef extAudioFileRef;
	AudioStreamBasicDescription* outputFormat;
	CoreAudioPacketReader* packetReader;
} CoreAudioFileContainer;

static int CoreAudio_init(void);
static void CoreAudio_quit(void);
static int CoreAudio_open(Sound_Sample *sample, const char *ext);
static void CoreAudio_close(Sound_Sample *sample);
static size_t CoreAudio_read(Sound_Sample *sample);
static int CoreAudio_rewind(Sound_Sample *sample);
static int CoreAudio_seek(Sound_Sample *sample, size_t ms);

static const char *extensions_coreaudio[] = 
{
	"aif",
	"aiff",
	"aifc",
	"wav",
	"wave",
	"mp3",
	"mp4",
	"m4a",
	"aac",
	"adts",
	"caf",
	"Sd2f",
	"Sd2",
	"au",
	"snd",
	"next",
	"mp2",
	"mp1",
	"ac3",
	"3gpp",
	"3gp",
	"3gp2",
	"3g2",
	"amrf",
	"amr",
	"ima4",
	"ima",
	NULL 
};
const Sound_DecoderFunctions __Sound_DecoderFunctions_CoreAudio =
{
    {
        extensions_coreaudio,
        "Decode audio through Core Audio through",
        "Eric Wing <ewing . public @ playcontrol.net>",
        "http://playcontrol.net"
    },
	
    CoreAudio_init,       /*   init() method */
    CoreAudio_quit,       /*   quit() method */
    CoreAudio_open,       /*   open() method */
    CoreAudio_close,      /*  close() method */
    CoreAudio_read,       /*   read() method */
    CoreAudio_rewind,     /* rewind() method */
    CoreAudio_seek        /*   seek() method */
};


static int CoreAudio_init(void)
{
    return(1);  /* always succeeds. */
} /* CoreAudio_init */


static void CoreAudio_quit(void)
{
	int i;
	pthread_mutex_lock(&s_converterCacheMutex);
	for(i = 0; i < CONVERTER_CACHE_SIZE; i++)
	{
		if(NULL != s_idleConverters[i].converter)
		{
			AudioConverterDispose(s_idleConverters[i].converter);
			s_idleConverters[i].converter = NULL;
		}
	}
	/* A converter checked out before this point is disposed at its check-in. */
	s_converterGeneration++;
	pthread_mutex_unlock(&s_converterCacheMutex);
} /* CoreAudio_quit */

/*
   http://developer.apple.com/library/ios/#documentation/MusicAudio/Reference/AudioFileConvertRef/Reference/reference.html
   kAudioFileAIFFType = 'AIFF',
   kAudioFileAIFCType            = 'AIFC',
   kAudioFileWAVEType            = 'WAVE',
   kAudioFileSoundDesigner2Type  = 'Sd2f',
   kAudioFileNextType            = 'NeXT',
   kAudioFileMP3Type             = 'MPG3',
   kAudioFileMP2Type             = 'MPG2',
   kAudioFileMP1Type             = 'MPG1',
   kAudioFileAC3Type             = 'ac-3',
   kAudioFileAAC_ADTSType        = 'adts',
   kAudioFileMPEG4Type           = 'mp4f',
   kAudioFileM4AType             = 'm4af',
   kAudioFileCAFType             = 'caff',
   kAudioFile3GPType             = '3gpp',
   kAudioFile3GP2Type            = '3gp2',
   kAudioFileAMRType             = 'amrf'
*/
static AudioFileTypeID CoreAudio_GetAudioTypeForExtension(const char* file_extension)
{
	if( (__Sound_strcasecmp(file_extension, "aif") == 0)
		|| (__Sound_strcasecmp(file_extension, "aiff") == 0)
		|| (__Sound_strcasecmp(file_extension, "aifc") == 0)
	)
	{
		return kAudioFileAIFCType;
	}
	else if( (__Sound_strcasecmp(file_extension, "wav") == 0)
		|| (__Sound_strcasecmp(file_extension, "wave") == 0)
	)
	{
		return kAudioFileWAVEType;
	}
	else if( (__Sound_strcasecmp(file_extension, "mp3") == 0)
	)
	{
		return kAudioFileMP3Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "mp4") == 0)
	)
	{
		return kAudioFileMPEG4Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "m4a") == 0)
	)
	{
		return kAudioFileM4AType;
	}
	else if( (__Sound_strcasecmp(file_extension, "aac") == 0)
	)
	{
		return kAudioFileAAC_ADTSType;
	}
	else if( (__Sound_strcasecmp(file_extension, "adts") == 0)
	)
	{
		return kAudioFileAAC_ADTSType;
	}
	else if( (__Sound_strcasecmp(file_extension, "caf") == 0)
		|| (__Sound_strcasecmp(file_extension, "caff") == 0)
	)
	{
		return kAudioFileCAFType;
	}
	else if( (__Sound_strcasecmp(file_extension, "Sd2f") == 0)
		|| (__Sound_strcasecmp(file_extension, "sd2") == 0)
	)
	{
		return kAudioFileSoundDesigner2Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "au") == 0)
		|| (__Sound_strcasecmp(file_extension, "snd") == 0)
		|| (__Sound_strcasecmp(file_extension, "next") == 0)
	)
	{
		return kAudioFileNextType;
	}
	else if( (__Sound_strcasecmp(file_extension, "mp2") == 0)
	)
	{
		return kAudioFileMP2Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "mp1") == 0)
	)
	{
		return kAudioFileMP1Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "ac3") == 0)
	)
	{
		return kAudioFileAC3Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "3gpp") == 0)
			|| (__Sound_strcasecmp(file_extension, "3gp") == 0)
	)
	{
		return kAudioFile3GPType;
	}
	else if( (__Sound_strcasecmp(file_extension, "3gp2") == 0)
			|| (__Sound_strcasecmp(file_extension, "3g2") == 0)
	)
	{
		return kAudioFile3GP2Type;
	}
	else if( (__Sound_strcasecmp(file_extension, "amrf") == 0)
		|| (__Sound_strcasecmp(file_extension, "amr") == 0)
	)
	{
		return kAudioFileAMRType;
	}
	else if( (__Sound_strcasecmp(file_extension, "ima4") == 0)
		|| (__Sound_strcasecmp(file_extension, "ima") == 0)
	)
	{
		/* not sure about this one */
		return kAudioFileCAFType;
	}
	else
	{
		return 0;
	}

}

static const char* CoreAudio_FourCCToString(int32_t error_code)
{
	static char return_string[16];
	uint32_t big_endian_code = htonl(error_code);
	char* big_endian_str = (char*)&big_endian_code;
	// see if it appears to be a 4-char-code
	if(isprint(big_endian_str[0])
	   && isprint(big_endian_str[1])
	   && isprint(big_endian_str[2])
	   && isprint (big_endian_str[3]))
	{
		return_string[0] = '\'';
		return_string[1] = big_endian_str[0];
		return_string[2] = big_endian_str[1];
		return_string[3] = big_endian_str[2];
		return_string[4] = big_endian_str[3];
		return_string[5] = '\'';
		return_string[6] = '\0';
	}
	else if(error_code > -200000 && error_code < 200000)
	{
		// no, format it as an integer
		snprintf(return_string, 16, "%d", error_code);
	}
	else
	{
		// no, format it as an integer but in hex
		snprintf(return_string, 16, "0x%x", error_code);
	}
	return return_string;
}



SInt64 CoreAudio_SizeCallback(void* inClientData)
{
	ALmixer_RWops* rw_ops = (ALmixer_RWops*)inClientData;
	SInt64 current_position = ALmixer_RWtell(rw_ops);
	SInt64 end_position = ALmixer_RWseek(rw_ops, 0, SEEK_END);
	ALmixer_RWseek(rw_ops, current_position, SEEK_SET);
//	fprintf(stderr, "CoreAudio_SizeCallback:%d\n", end_position);

	return end_position;
}

OSStatus CoreAudio_ReadCallback(
	void* inClientData,
	SInt64 inPosition,
	UInt32 requestCount,
	void* data_buffer,
	UInt32* actualCount
)
{
	ALmixer_RWops* rw_ops = (ALmixer_RWops*)inClientData;
	ALmixer_RWseek(rw_ops, inPosition, SEEK_SET);
	size_t bytes_actually_read = ALmixer_RWread(rw_ops, data_buffer, 1, requestCount);
	// Not sure how to test for a read error with ALmixer_RWops
//	fprintf(stderr, "CoreAudio_ReadCallback:%d, %d\n", requestCount, bytes_actually_read);

	*actualCount = (UInt32) bytes_actually_read;
	return noErr;
}


static int CoreAudio_SameFormat(const AudioStreamBasicDescription* a, const AudioStreamBasicDescription* b)
{
	return (a->mSampleRate == b->mSampleRate)
		&& (a->mFormatID == b->mFormatID)
		&& (a->mFormatFlags == b->mFormatFlags)
		&& (a->mBytesPerPacket == b->mBytesPerPacket)
		&& (a->mFramesPerPacket == b->mFramesPerPacket)
		&& (a->mBytesPerFrame == b->mBytesPerFrame)
		&& (a->mChannelsPerFrame == b->mChannelsPerFrame)
		&& (a->mBitsPerChannel == b->mBitsPerChannel);
}

static AudioConverterRef CoreAudio_CheckOutConverter(const AudioStreamBasicDescription* input_format, const AudioStreamBasicDescription* output_format, unsigned int* generation)
{
	AudioConverterRef converter = NULL;
	int i;
	pthread_mutex_lock(&s_converterCacheMutex);
	*generation = s_converterGeneration;
	for(i = 0; (i < CONVERTER_CACHE_SIZE) && (NULL == converter); i++)
	{
		if((NULL != s_idleConverters[i].converter)
			&& CoreAudio_SameFormat(&s_idleConverters[i].inputFormat, input_format)
			&& CoreAudio_SameFormat(&s_idleConverters[i].outputFormat, output_format)
		)
		{
			/* Taken out of the table: a converter serves one sample at a time. */
			converter = s_idleConverters[i].converter;
			s_idleConverters[i].converter = NULL;
		}
	}
	pthread_mutex_unlock(&s_converterCacheMutex);
	return converter;
}

static int CoreAudio_FindFreeCacheSlot(void)
{
	int i;
	for(i = 0; i < CONVERTER_CACHE_SIZE; i++)
	{
		if(NULL == s_idleConverters[i].converter)
		{
			return i;
		}
	}
	return -1;
}

static void CoreAudio_CheckInConverter(CoreAudioPacketReader* reader, const AudioStreamBasicDescription* output_format)
{
	AudioConverterRef converter = reader->converter;
	int slot = -1;
	reader->converter = NULL;
	pthread_mutex_lock(&s_converterCacheMutex);
	if(reader->cacheable && (reader->generation == s_converterGeneration))
	{
		slot = CoreAudio_FindFreeCacheSlot();
	}
	if(slot >= 0)
	{
		s_idleConverters[slot].inputFormat = reader->fileFormat;
		s_idleConverters[slot].outputFormat = *output_format;
		s_idleConverters[slot].converter = converter;
	}
	pthread_mutex_unlock(&s_converterCacheMutex);
	if(slot < 0)
	{
		AudioConverterDispose(converter);
	}
}

static int CoreAudio_IsSoftwareConverter(AudioConverterRef converter)
{
#if TARGET_OS_IPHONE
	UInt32 can_resume = 0;
	UInt32 property_size = sizeof(can_resume);
	if(noErr != AudioConverterGetProperty(converter, kAudioConverterPropertyCanResumeFromInterruption, &property_size, &can_resume))
	{
		return 1;
	}
	return (1 == can_resume);
#else
	(void)converter;
	return 1;
#endif
}

static void CoreAudio_DisposeConverter(CoreAudioPacketReader* reader)
{
	if(NULL != reader->converter)
	{
		AudioConverterDispose(reader->converter);
		reader->converter = NULL;
	}
}

static OSStatus CoreAudio_SetCookie(CoreAudioPacketReader* reader)
{
	if(0 == reader->cookieSize)
	{
		return noErr;
	}
	return AudioConverterSetProperty(reader->converter, kAudioConverterDecompressionMagicCookie, reader->cookieSize, reader->cookie);
}

static int CoreAudio_NewConverter(CoreAudioPacketReader* reader, const AudioStreamBasicDescription* output_format)
{
	if(noErr != AudioConverterNew(&reader->fileFormat, output_format, &reader->converter))
	{
		reader->converter = NULL;
		return 0;
	}
	reader->reused = 0;
	reader->cacheable = CoreAudio_IsSoftwareConverter(reader->converter);
	if(noErr != CoreAudio_SetCookie(reader))
	{
		CoreAudio_DisposeConverter(reader);
		return 0;
	}
	return 1;
}

static int CoreAudio_PrepareConverter(CoreAudioPacketReader* reader, const AudioStreamBasicDescription* output_format)
{
	reader->converter = CoreAudio_CheckOutConverter(&reader->fileFormat, output_format, &reader->generation);
	if(NULL != reader->converter)
	{
		reader->reused = 1;
		reader->cacheable = 1;
		if((noErr == AudioConverterReset(reader->converter)) && (noErr == CoreAudio_SetCookie(reader)))
		{
			return 1;
		}
		CoreAudio_DisposeConverter(reader);
	}
	return CoreAudio_NewConverter(reader, output_format);
}

static void CoreAudio_RestartPackets(CoreAudioPacketReader* reader)
{
	reader->nextPacket = 0;
	reader->decodedAny = 0;
	reader->primingFramesLeft = reader->primingFrames;
	reader->validFramesLeft = reader->validFrames;
}

static void CoreAudio_FreePacketReader(CoreAudioPacketReader* reader)
{
	if(NULL == reader)
	{
		return;
	}
	CoreAudio_DisposeConverter(reader);
	free(reader->cookie);
	free(reader->chunk);
	free(reader->packetDescriptions);
	free(reader);
}

static int CoreAudio_GetFileProperty(AudioFileID audio_file_id, AudioFilePropertyID property_id, UInt32 property_size, void* property_data)
{
	UInt32 io_size = property_size;
	return (noErr == AudioFileGetProperty(audio_file_id, property_id, &io_size, property_data)) && (io_size == property_size);
}

static int CoreAudio_WantsPacketPath(const Sound_SampleInternal* internal, const AudioStreamBasicDescription* file_format, UInt32 output_channels)
{
	return (0 != (internal->open_hints & SOUND_DECODER_HINT_WHOLE_FILE))
		&& (kAudioFormatMPEG4AAC == file_format->mFormatID)
		&& (file_format->mChannelsPerFrame == output_channels)
		&& (output_channels >= 1) && (output_channels <= 2);
}

static int CoreAudio_ReadCookie(CoreAudioPacketReader* reader)
{
	if(noErr != AudioFileGetPropertyInfo(reader->audioFileID, kAudioFilePropertyMagicCookieData, &reader->cookieSize, NULL))
	{
		return 0;
	}
	if(0 == reader->cookieSize)
	{
		return 1;
	}
	reader->cookie = malloc(reader->cookieSize);
	return (NULL != reader->cookie)
		&& CoreAudio_GetFileProperty(reader->audioFileID, kAudioFilePropertyMagicCookieData, reader->cookieSize, reader->cookie);
}

static CoreAudioPacketReader* CoreAudio_OpenPacketReader(AudioFileID audio_file_id, const AudioStreamBasicDescription* file_format, const AudioStreamBasicDescription* output_format)
{
	CoreAudioPacketReader* reader;
	AudioFormatListItem best_format;
	AudioFilePacketTableInfo packet_table;
	UInt32 packet_size_upper_bound = 0;

	/* An HE-AAC file reports its AAC-LC core as the data format; its format list leads with the HE layer. */
	if(!CoreAudio_GetFileProperty(audio_file_id, kAudioFilePropertyFormatList, sizeof(best_format), &best_format)
		|| (kAudioFormatMPEG4AAC != best_format.mASBD.mFormatID)
		|| !CoreAudio_GetFileProperty(audio_file_id, kAudioFilePropertyPacketTableInfo, sizeof(packet_table), &packet_table)
		|| (packet_table.mNumberValidFrames <= 0) || (packet_table.mPrimingFrames < 0)
		|| !CoreAudio_GetFileProperty(audio_file_id, kAudioFilePropertyPacketSizeUpperBound, sizeof(packet_size_upper_bound), &packet_size_upper_bound)
		|| (0 == packet_size_upper_bound)
	)
	{
		return NULL;
	}

	reader = (CoreAudioPacketReader*)calloc(1, sizeof(CoreAudioPacketReader));
	if(NULL == reader)
	{
		return NULL;
	}
	reader->audioFileID = audio_file_id;
	reader->fileFormat = *file_format;
	reader->primingFrames = (UInt32)packet_table.mPrimingFrames;
	reader->validFrames = packet_table.mNumberValidFrames;
	reader->chunkBytes = (packet_size_upper_bound > PACKET_CHUNK_BYTES) ? packet_size_upper_bound : PACKET_CHUNK_BYTES;
	reader->packetsPerChunk = reader->chunkBytes / packet_size_upper_bound;
	reader->chunk = (char*)malloc(reader->chunkBytes);
	reader->packetDescriptions = (AudioStreamPacketDescription*)malloc(reader->packetsPerChunk * sizeof(AudioStreamPacketDescription));
	if((NULL == reader->chunk) || (NULL == reader->packetDescriptions)
		|| !CoreAudio_ReadCookie(reader)
		|| !CoreAudio_PrepareConverter(reader, output_format)
	)
	{
		CoreAudio_FreePacketReader(reader);
		return NULL;
	}
	CoreAudio_RestartPackets(reader);
	return reader;
}

static OSStatus CoreAudio_FeedPackets(AudioConverterRef converter, UInt32* io_number_packets, AudioBufferList* io_data, AudioStreamPacketDescription** out_packet_descriptions, void* user_data)
{
	CoreAudioPacketReader* reader = (CoreAudioPacketReader*)user_data;
	UInt32 bytes_read = reader->chunkBytes;
	UInt32 packets_read = reader->packetsPerChunk;
	OSStatus error_result;
	(void)converter;

	/* The converter keeps reading the previous chunk until it calls back here, so the chunk is refilled only now. */
	error_result = AudioFileReadPacketData(reader->audioFileID, false, &bytes_read, reader->packetDescriptions, reader->nextPacket, &packets_read, reader->chunk);
	if((noErr != error_result) && (kAudioFileEndOfFileError != error_result))
	{
		*io_number_packets = 0;
		return error_result;
	}
	reader->nextPacket += packets_read;
	io_data->mBuffers[0].mData = reader->chunk;
	io_data->mBuffers[0].mDataByteSize = bytes_read;
	io_data->mBuffers[0].mNumberChannels = reader->fileFormat.mChannelsPerFrame;
	if(NULL != out_packet_descriptions)
	{
		*out_packet_descriptions = reader->packetDescriptions;
	}
	*io_number_packets = packets_read;
	return noErr;
}

static UInt32 CoreAudio_TrimFrames(CoreAudioPacketReader* reader, char* frames, UInt32 frame_count, UInt32 bytes_per_frame)
{
	UInt32 skipped_frames = (reader->primingFramesLeft < frame_count) ? reader->primingFramesLeft : frame_count;
	UInt32 kept_frames = frame_count - skipped_frames;
	if(skipped_frames > 0)
	{
		memmove(frames, frames + (size_t)skipped_frames * bytes_per_frame, (size_t)kept_frames * bytes_per_frame);
		reader->primingFramesLeft -= skipped_frames;
	}
	if((SInt64)kept_frames > reader->validFramesLeft)
	{
		kept_frames = (UInt32)reader->validFramesLeft;
	}
	reader->validFramesLeft -= kept_frames;
	return kept_frames;
}


static int CoreAudio_open(Sound_Sample *sample, const char *ext)
{
	CoreAudioFileContainer* core_audio_file_container;
	AudioFileID* audio_file_id;
	OSStatus error_result;
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	AudioStreamBasicDescription	actual_format;
	AudioStreamBasicDescription	file_format;
	AudioStreamBasicDescription	output_format;
	Float64 estimated_duration;
	UInt32 format_size;
	

	core_audio_file_container = (CoreAudioFileContainer*)malloc(sizeof(CoreAudioFileContainer));
	BAIL_IF_MACRO(core_audio_file_container == NULL, ERR_OUT_OF_MEMORY, 0);
	core_audio_file_container->extAudioFileRef = NULL;
	core_audio_file_container->packetReader = NULL;


	audio_file_id = (AudioFileID*)malloc(sizeof(AudioFileID));
	BAIL_IF_MACRO(audio_file_id == NULL, ERR_OUT_OF_MEMORY, 0);

	error_result = AudioFileOpenWithCallbacks(
		internal->rw,
		CoreAudio_ReadCallback,
		NULL,
		CoreAudio_SizeCallback,
		NULL,
		CoreAudio_GetAudioTypeForExtension(ext),
		audio_file_id
	);
	if (error_result != noErr)
	{
		AudioFileClose(*audio_file_id);
		free(audio_file_id);
		free(core_audio_file_container);
		SNDDBG(("Core Audio: can't grok data. reason: [%s].\n", CoreAudio_FourCCToString(error_result)));
		BAIL_MACRO("Core Audio: Not valid audio data.", 0);
	} /* if */
	
    format_size = sizeof(actual_format);
    error_result = AudioFileGetProperty(
		*audio_file_id,
		kAudioFilePropertyDataFormat,
		&format_size,
		&actual_format
	);
    if (error_result != noErr)
	{
		AudioFileClose(*audio_file_id);
		free(audio_file_id);
		free(core_audio_file_container);
		SNDDBG(("Core Audio: AudioFileGetProperty failed. reason: [%s]", CoreAudio_FourCCToString(error_result)));
		BAIL_MACRO("Core Audio: Not valid audio data.", 0);
	} /* if */
	file_format = actual_format;

    format_size = sizeof(estimated_duration);
    error_result = AudioFileGetProperty(
		*audio_file_id,
		kAudioFilePropertyEstimatedDuration,
		&format_size,
		&estimated_duration
	);
    if (error_result != noErr)
	{
		AudioFileClose(*audio_file_id);
		free(audio_file_id);
		free(core_audio_file_container);
		SNDDBG(("Core Audio: AudioFileGetProperty failed. reason: [%s].\n", CoreAudio_FourCCToString(error_result)));
		BAIL_MACRO("Core Audio: Not valid audio data.", 0);
	} /* if */


	core_audio_file_container->audioFileID = audio_file_id;
	
	internal->decoder_private = core_audio_file_container;
	
	/* If the audio file contains more audio channels than OpenAL supports, then reduce the number of channels
	 * to be decoded by CoreAudio to something that is supported. CoreAudio will downmix it for us in this case.
	 * Note: OpenAL always supports mono (1 channel) and stereo (2 channel) sound.
	 *       This is only an issue for audio files encoded for surround sound, such as 5.1 audio which is 6 channels.
	 */
	for (; actual_format.mChannelsPerFrame > 2; actual_format.mChannelsPerFrame--)
	{
		const char* alFormatName;
		switch (actual_format.mChannelsPerFrame)
		{
			case 8:
				alFormatName = (actual_format.mBitsPerChannel >= 16) ? "AL_FORMAT_71CHN16" : "AL_FORMAT_71CHN8";
				break;
			case 7:
				alFormatName = (actual_format.mBitsPerChannel >= 16) ? "AL_FORMAT_61CHN16" : "AL_FORMAT_61CHN8";
				break;
			case 6:
				alFormatName = (actual_format.mBitsPerChannel >= 16) ? "AL_FORMAT_51CHN16" : "AL_FORMAT_51CHN8";
				break;
			case 4:
				alFormatName = (actual_format.mBitsPerChannel >= 16) ? "AL_FORMAT_QUAD16" : "AL_FORMAT_QUAD8";
				break;
			default:
				alFormatName = NULL;
				break;
		}
		if (alFormatName)
		{
			ALenum alFormatType = alGetEnumValue(alFormatName);
			if ((alFormatType != 0) && (alFormatType != (ALenum)-1))
			{
				break;
			}
		}
	}

    /* Fix for Apple Silicon macOS 26 (Tahoe) regression where mono audio playback fails.
     * Apple's built-in OpenAL implementation on macOS 26+ has a bug where mono audio buffers
     */
#if TARGET_OS_OSX && (defined(__arm64__) || defined(__aarch64__))
    if (actual_format.mChannelsPerFrame == 1){
        actual_format.mChannelsPerFrame = 2;
    }
#endif
    
	sample->flags = SOUND_SAMPLEFLAG_CANSEEK;
	sample->actual.rate = (UInt32) actual_format.mSampleRate;
	sample->actual.channels = (UInt8)actual_format.mChannelsPerFrame;
	internal->total_time = (SInt32)(estimated_duration * 1000.0 + 0.5);

#if 0
	/* FIXME: Both Core Audio and SDL 1.3 support float and 32-bit formats */
	if(actual_format.mFormatFlags & kAudioFormatFlagIsBigEndian)
	{
		if(16 == actual_format.mBitsPerChannel)
		{
			if(kAudioFormatFlagIsSignedInteger & actual_format.mFormatFlags)
			{
				sample->actual.format = AUDIO_S16MSB;
			}
			else
			{
				sample->actual.format = AUDIO_U16MSB;				
			}
		}
		else if(8 == actual_format.mBitsPerChannel)
		{
			if(kAudioFormatFlagIsSignedInteger & actual_format.mFormatFlags)
			{
				sample->actual.format = AUDIO_S8;
			}
			else
			{
				sample->actual.format = AUDIO_U8;				
			}
		}
		else // might be 0 for undefined? 
		{
			// This case seems to come up a lot for me. Maybe for file types like .m4a?
			sample->actual.format = AUDIO_S16SYS;
			SNDDBG(("Core Audio: Unsupported actual_format.mBitsPerChannel: [%d].\n", actual_format.mBitsPerChannel));
			
		}
	}
	else // little endian
	{
		if(16 == actual_format.mBitsPerChannel)
		{
			if(kAudioFormatFlagIsSignedInteger & actual_format.mFormatFlags)
			{
				sample->actual.format = AUDIO_S16LSB;
			}
			else
			{
				sample->actual.format = AUDIO_U16LSB;				
			}
		}
		else if(8 == actual_format.mBitsPerChannel)
		{
			if(kAudioFormatFlagIsSignedInteger & actual_format.mFormatFlags)
			{
				sample->actual.format = AUDIO_S8;
			}
			else
			{
				sample->actual.format = AUDIO_U8;				
			}
		}
		else // might be 0 for undefined? 
		{
			sample->actual.format = AUDIO_S16SYS;
			
			SNDDBG(("Core Audio: Unsupported actual_format.mBitsPerChannel: [%d].\n", actual_format.mBitsPerChannel));
		}

	}
#else
	
	
	
    /*
     * I want to use Core Audio to do conversion and decoding for performance reasons.
	 * This is particularly important on mobile devices like iOS.
	 * Taking from the Ogg Vorbis decode, I pretend the "actual" format is the same 
	 * as the desired format. 
     */
    sample->actual.format = (sample->desired.format == 0) ?
	AUDIO_S16SYS : sample->desired.format;
#endif	


	SNDDBG(("CoreAudio: channels == (%d).\n", sample->actual.channels));
	SNDDBG(("CoreAudio: sampling rate == (%d).\n",sample->actual.rate));
	SNDDBG(("CoreAudio: total seconds of sample == (%d).\n", internal->total_time));
	SNDDBG(("CoreAudio: sample->actual.format == (%d).\n", sample->actual.format));


	/* The output format must be linear PCM because that's the only type OpenAL knows how to deal with.
	 * Set the client format to 16 bit signed integer (native-endian) data because that is the most
	 * optimal format on iPhone/iPod Touch hardware.
	 * Maintain the channel count and sample rate of the original source format.
	 */
	output_format.mSampleRate = actual_format.mSampleRate; // preserve the original sample rate
	output_format.mChannelsPerFrame = actual_format.mChannelsPerFrame; // preserve the number of channels
	output_format.mFormatID = kAudioFormatLinearPCM; // We want linear PCM data
	output_format.mFramesPerPacket = 1; // We know for linear PCM, the definition is 1 frame per packet

	if(sample->desired.format == 0)
	{
		// do AUDIO_S16SYS
		output_format.mFormatFlags = kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked; // I seem to read failures problems without kAudioFormatFlagIsPacked. From a mailing list post, this seems to be a Core Audio bug.
		output_format.mBitsPerChannel = 16; // We know we want 16-bit
	}
	else
	{
		output_format.mFormatFlags = 0; // clear flags
		output_format.mFormatFlags |= kAudioFormatFlagIsPacked; // I seem to read failures problems without kAudioFormatFlagIsPacked. From a mailing list post, this seems to be a Core Audio bug.
		// Mask against bitsize
		if(0xFF & sample->desired.format)
		{
			output_format.mBitsPerChannel = 16; /* 16-bit */
		}
		else
		{
			output_format.mBitsPerChannel = 8; /* 8-bit */
		}

		// Mask for signed/unsigned
		if((1<<15) & sample->desired.format)
		{
			output_format.mFormatFlags = output_format.mFormatFlags | kAudioFormatFlagIsSignedInteger;

		}
		else
		{
			// no flag set for unsigned
		}
		// Mask for big/little endian
		if((1<<12) & sample->desired.format)
		{
			output_format.mFormatFlags = output_format.mFormatFlags | kAudioFormatFlagIsBigEndian;
		}
		else
		{
			// no flag set for little endian 
		}
	}

	output_format.mBytesPerPacket = output_format.mBitsPerChannel/8 * output_format.mChannelsPerFrame; // e.g. 16-bits/8 * channels => so 2-bytes per channel per frame
	output_format.mBytesPerFrame = output_format.mBitsPerChannel/8 * output_format.mChannelsPerFrame; // For PCM, since 1 frame is 1 packet, it is the same as mBytesPerPacket

	
/*
	output_format.mSampleRate = actual_format.mSampleRate; // preserve the original sample rate
	output_format.mChannelsPerFrame = actual_format.mChannelsPerFrame; // preserve the number of channels
	output_format.mFormatID = kAudioFormatLinearPCM; // We want linear PCM data
//	output_format.mFormatFlags = kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked | kAudioFormatFlagIsSignedInteger;
	output_format.mFormatFlags = kAudioFormatFlagsNativeEndian |  kAudioFormatFlagIsSignedInteger;
	output_format.mFramesPerPacket = 1; // We know for linear PCM, the definition is 1 frame per packet
	output_format.mBitsPerChannel = 16; // We know we want 16-bit
	output_format.mBytesPerPacket = 2 * output_format.mChannelsPerFrame; // We know we are using 16-bit, so 2-bytes per channel per frame
	output_format.mBytesPerFrame = 2 * output_format.mChannelsPerFrame; // For PCM, since 1 frame is 1 packet, it is the same as mBytesPerPacket
*/
	SNDDBG(("output_format: mSampleRate: %lf\n", output_format.mSampleRate)); 
	SNDDBG(("output_format: mChannelsPerFrame: %d\n", output_format.mChannelsPerFrame)); 
	SNDDBG(("output_format: mFormatID: %d\n", output_format.mFormatID)); 
	SNDDBG(("output_format: mFormatFlags: %d\n", output_format.mFormatFlags)); 
	SNDDBG(("output_format: mFramesPerPacket: %d\n", output_format.mFramesPerPacket)); 
	SNDDBG(("output_format: mBitsPerChannel: %d\n", output_format.mBitsPerChannel)); 
	SNDDBG(("output_format: mBytesPerPacket: %d\n", output_format.mBytesPerPacket)); 
	SNDDBG(("output_format: mBytesPerFrame: %d\n", output_format.mBytesPerFrame)); 
	
	
	if(CoreAudio_WantsPacketPath(internal, &file_format, actual_format.mChannelsPerFrame))
	{
		core_audio_file_container->packetReader = CoreAudio_OpenPacketReader(*audio_file_id, &file_format, &output_format);
	}
	if(NULL == core_audio_file_container->packetReader)
	{
		error_result = ExtAudioFileWrapAudioFileID(*audio_file_id,
			false, // set to false for read-only
			&core_audio_file_container->extAudioFileRef
		);
		if(error_result != noErr)
		{
			AudioFileClose(*audio_file_id);
			free(audio_file_id);
			free(core_audio_file_container);
			SNDDBG(("Core Audio: can't wrap data. reason: [%s].\n", CoreAudio_FourCCToString(error_result)));
			BAIL_MACRO("Core Audio: Failed to wrap data.", 0);
		} /* if */

		/* Set the desired client (output) data format */
		error_result = ExtAudioFileSetProperty(core_audio_file_container->extAudioFileRef, kExtAudioFileProperty_ClientDataFormat, sizeof(output_format), &output_format);
		if(noErr != error_result)
		{
			ExtAudioFileDispose(core_audio_file_container->extAudioFileRef);
			AudioFileClose(*audio_file_id);
			free(audio_file_id);
			free(core_audio_file_container);
			SNDDBG(("Core Audio: ExtAudioFileSetProperty(kExtAudioFileProperty_ClientDataFormat) failed, reason: [%s].\n", CoreAudio_FourCCToString(error_result)));
			BAIL_MACRO("Core Audio: Not valid audio data.", 0);
		}
	}


	core_audio_file_container->outputFormat = (AudioStreamBasicDescription*)malloc(sizeof(AudioStreamBasicDescription));
	BAIL_IF_MACRO(core_audio_file_container->outputFormat == NULL, ERR_OUT_OF_MEMORY, 0);


	
	/* Copy the output format to the audio_description that was passed in so the 
	 * info will be returned to the user.
	 */
	memcpy(core_audio_file_container->outputFormat, &output_format, sizeof(AudioStreamBasicDescription));

	

	return(1);
} /* CoreAudio_open */


static void CoreAudio_close(Sound_Sample *sample)
{
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	
	free(core_audio_file_container->outputFormat);
	CoreAudio_FreePacketReader(core_audio_file_container->packetReader);
	if(NULL != core_audio_file_container->extAudioFileRef)
	{
		ExtAudioFileDispose(core_audio_file_container->extAudioFileRef);
	}
	AudioFileClose(*core_audio_file_container->audioFileID);
	free(core_audio_file_container->audioFileID);
	free(core_audio_file_container);
		
} /* CoreAudio_close */


static int CoreAudio_UseExtAudioFile(CoreAudioFileContainer* core_audio_file_container)
{
	CoreAudio_FreePacketReader(core_audio_file_container->packetReader);
	core_audio_file_container->packetReader = NULL;
	if(noErr != ExtAudioFileWrapAudioFileID(*core_audio_file_container->audioFileID, false, &core_audio_file_container->extAudioFileRef))
	{
		core_audio_file_container->extAudioFileRef = NULL;
		return 0;
	}
	if(noErr != ExtAudioFileSetProperty(core_audio_file_container->extAudioFileRef, kExtAudioFileProperty_ClientDataFormat, sizeof(AudioStreamBasicDescription), core_audio_file_container->outputFormat))
	{
		ExtAudioFileDispose(core_audio_file_container->extAudioFileRef);
		core_audio_file_container->extAudioFileRef = NULL;
		return 0;
	}
	return 1;
}


static size_t CoreAudio_ReadExtAudioFile(Sound_Sample *sample)
{
	OSStatus error_result = noErr;	
	/* Documentation/example shows SInt64, but is problematic for big endian
	 * on 32-bit cast for ExtAudioFileRead() because it takes the upper
	 * bits which turn to 0.
	 */
	UInt32 buffer_size_in_frames = 0;
	UInt32 buffer_size_in_frames_remaining = 0;
	UInt32 total_frames_read = 0;
	UInt32 data_buffer_size = 0;
	UInt32 bytes_remaining = 0;
	size_t total_bytes_read = 0;
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	UInt32 max_buffer_size = (UInt32) internal->buffer_size;

//	printf("internal->buffer_size=%d, internal->buffer=0x%x, sample->buffer_size=%d\n", internal->buffer_size, internal->buffer, sample->buffer_size); 
//	printf("internal->max_buffer_size=%d\n", max_buffer_size); 

	/* Compute how many frames will fit into our max buffer size */
	/* Warning: If this is not evenly divisible, the buffer will not be completely filled which violates the SDL_sound assumption. */
	buffer_size_in_frames = max_buffer_size / core_audio_file_container->outputFormat->mBytesPerFrame;
//	printf("buffer_size_in_frames=%ld, internal->buffer_size=%d, internal->buffer=0x%x outputFormat->mBytesPerFrame=%d, sample->buffer_size=%d\n", buffer_size_in_frames, internal->buffer_size, internal->buffer, core_audio_file_container->outputFormat->mBytesPerFrame, sample->buffer_size); 


//	void* temp_buffer = malloc(max_buffer_size);
	
	AudioBufferList audio_buffer_list;
	audio_buffer_list.mNumberBuffers = 1;
	audio_buffer_list.mBuffers[0].mDataByteSize = max_buffer_size;
	audio_buffer_list.mBuffers[0].mNumberChannels = core_audio_file_container->outputFormat->mChannelsPerFrame;
	audio_buffer_list.mBuffers[0].mData = internal->buffer;


	bytes_remaining = max_buffer_size;
	buffer_size_in_frames_remaining = buffer_size_in_frames;
	
	// oops. Due to the kAudioFormatFlagIsPacked bug, 
	// I was misled to believe that Core Audio
	// was not always filling my entire requested buffer. 
	// So this while-loop might be unnecessary.
	// However, I have not exhaustively tested all formats, 
	// so maybe it is possible this loop is useful.
	// It might also handle the not-evenly disvisible case above.
	while(buffer_size_in_frames_remaining > 0 && !(sample->flags & SOUND_SAMPLEFLAG_EOF))
	{
		
		data_buffer_size = (UInt32)(buffer_size_in_frames * core_audio_file_container->outputFormat->mBytesPerFrame);
//		printf("data_buffer_size=%d\n", data_buffer_size); 

		buffer_size_in_frames = buffer_size_in_frames_remaining;
		
//		printf("reading buffer_size_in_frames=%"PRId64"\n", buffer_size_in_frames); 


		audio_buffer_list.mBuffers[0].mDataByteSize = bytes_remaining;
		audio_buffer_list.mBuffers[0].mData = &(((UInt8*)internal->buffer)[total_bytes_read]);

		
		/* Read the data into an AudioBufferList */
		error_result = ExtAudioFileRead(core_audio_file_container->extAudioFileRef, &buffer_size_in_frames, &audio_buffer_list);
		if(error_result == noErr)
		{
		
		
			/* Success */
			
			total_frames_read += buffer_size_in_frames;
			buffer_size_in_frames_remaining = buffer_size_in_frames_remaining - buffer_size_in_frames;
			
//			printf("read buffer_size_in_frames=%"PRId64", buffer_size_in_frames_remaining=%"PRId64"\n", buffer_size_in_frames, buffer_size_in_frames_remaining); 

			/* ExtAudioFileRead returns the number of frames actually read. Need to convert back to bytes. */
			data_buffer_size = (UInt32)(buffer_size_in_frames * core_audio_file_container->outputFormat->mBytesPerFrame);
//			printf("data_buffer_size=%d\n", data_buffer_size); 

			total_bytes_read += data_buffer_size;
			bytes_remaining = bytes_remaining - data_buffer_size;

			/* Note: 0 == buffer_size_in_frames is a legitimate value meaning we are EOF. */
			if(0 == buffer_size_in_frames)
			{
				sample->flags |= SOUND_SAMPLEFLAG_EOF;			
			}

		}
		else 
		{
			SNDDBG(("Core Audio: ExtAudioFileReadfailed, reason: [%s].\n", CoreAudio_FourCCToString(error_result)));

			sample->flags |= SOUND_SAMPLEFLAG_ERROR;
			break;
			
		}
	}
	
	if( (!(sample->flags & SOUND_SAMPLEFLAG_EOF)) && (total_bytes_read < max_buffer_size))
	{
		SNDDBG(("Core Audio: ExtAudioFileReadfailed SOUND_SAMPLEFLAG_EAGAIN, reason: [total_bytes_read < max_buffer_size], %d, %d.\n", total_bytes_read , max_buffer_size));
		
		/* Don't know what to do here. */
		sample->flags |= SOUND_SAMPLEFLAG_EAGAIN;
	}
	return total_bytes_read;
} /* CoreAudio_ReadExtAudioFile */


static size_t CoreAudio_ReadPackets(Sound_Sample *sample);

static size_t CoreAudio_RetryRead(Sound_Sample *sample)
{
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	CoreAudioPacketReader* reader = core_audio_file_container->packetReader;
	int was_reused = reader->reused;

	CoreAudio_DisposeConverter(reader);
	if(was_reused && CoreAudio_NewConverter(reader, core_audio_file_container->outputFormat))
	{
		CoreAudio_RestartPackets(reader);
		return CoreAudio_ReadPackets(sample);
	}
	if(!CoreAudio_UseExtAudioFile(core_audio_file_container))
	{
		sample->flags |= SOUND_SAMPLEFLAG_ERROR;
		return 0;
	}
	return CoreAudio_ReadExtAudioFile(sample);
}

static size_t CoreAudio_ReadPackets(Sound_Sample *sample)
{
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	CoreAudioPacketReader* reader = core_audio_file_container->packetReader;
	const AudioStreamBasicDescription* output_format = core_audio_file_container->outputFormat;
	UInt32 max_buffer_size = (UInt32) internal->buffer_size;
	UInt32 buffer_size_in_frames = max_buffer_size / output_format->mBytesPerFrame;
	UInt32 total_frames_read = 0;
	size_t total_bytes_read = 0;

	while((total_frames_read < buffer_size_in_frames) && !(sample->flags & SOUND_SAMPLEFLAG_EOF))
	{
		char* frames = &(((char*)internal->buffer)[(size_t)total_frames_read * output_format->mBytesPerFrame]);
		UInt32 frame_count = buffer_size_in_frames - total_frames_read;
		AudioBufferList audio_buffer_list;
		OSStatus error_result;

		if(frame_count > CONVERTER_FILL_FRAMES)
		{
			frame_count = CONVERTER_FILL_FRAMES;
		}
		audio_buffer_list.mNumberBuffers = 1;
		audio_buffer_list.mBuffers[0].mNumberChannels = output_format->mChannelsPerFrame;
		audio_buffer_list.mBuffers[0].mDataByteSize = frame_count * output_format->mBytesPerFrame;
		audio_buffer_list.mBuffers[0].mData = frames;
		error_result = AudioConverterFillComplexBuffer(reader->converter, CoreAudio_FeedPackets, reader, &frame_count, &audio_buffer_list, NULL);
		if(((noErr != error_result) || (0 == frame_count)) && !reader->decodedAny)
		{
			return CoreAudio_RetryRead(sample);
		}
		if(noErr != error_result)
		{
			SNDDBG(("Core Audio: AudioConverterFillComplexBuffer failed, reason: [%s].\n", CoreAudio_FourCCToString(error_result)));
			sample->flags |= SOUND_SAMPLEFLAG_ERROR;
			/* Like a failed ExtAudioFileRead for the whole buffer, the failing read reports none of its frames. */
			total_frames_read = 0;
			break;
		}
		if(0 == frame_count)
		{
			sample->flags |= SOUND_SAMPLEFLAG_EOF;
			break;
		}
		reader->decodedAny = 1;
		total_frames_read += CoreAudio_TrimFrames(reader, frames, frame_count, output_format->mBytesPerFrame);
		if(0 == reader->validFramesLeft)
		{
			sample->flags |= SOUND_SAMPLEFLAG_EOF;
		}
	}

	if(sample->flags & SOUND_SAMPLEFLAG_EOF)
	{
		CoreAudio_CheckInConverter(reader, output_format);
		CoreAudio_FreePacketReader(reader);
		core_audio_file_container->packetReader = NULL;
	}
	total_bytes_read = (size_t)total_frames_read * output_format->mBytesPerFrame;
	if( (!(sample->flags & SOUND_SAMPLEFLAG_EOF)) && (total_bytes_read < max_buffer_size))
	{
		sample->flags |= SOUND_SAMPLEFLAG_EAGAIN;
	}
	return total_bytes_read;
} /* CoreAudio_ReadPackets */


static size_t CoreAudio_read(Sound_Sample *sample)
{
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	if(NULL != core_audio_file_container->packetReader)
	{
		return CoreAudio_ReadPackets(sample);
	}
	return CoreAudio_ReadExtAudioFile(sample);
} /* CoreAudio_read */


static int CoreAudio_rewind(Sound_Sample *sample)
{
	OSStatus error_result = noErr;	
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	
	if((NULL == core_audio_file_container->extAudioFileRef) && !CoreAudio_UseExtAudioFile(core_audio_file_container))
	{
		sample->flags |= SOUND_SAMPLEFLAG_ERROR;
		return(1);
	}
	error_result = ExtAudioFileSeek(core_audio_file_container->extAudioFileRef, 0);
	if(error_result != noErr)
	{
		sample->flags |= SOUND_SAMPLEFLAG_ERROR;
	}
	return(1);
} /* CoreAudio_rewind */

/* Note: I found this tech note:
 http://developer.apple.com/library/mac/#qa/qa2009/qa1678.html
 I don't know if this applies to us. So far, I haven't noticed the problem,
 so I haven't applied any of the techniques.
 */
static int CoreAudio_seek(Sound_Sample *sample, size_t ms)
{
	OSStatus error_result = noErr;	
	Sound_SampleInternal *internal = (Sound_SampleInternal *) sample->opaque;
	CoreAudioFileContainer* core_audio_file_container = (CoreAudioFileContainer *) internal->decoder_private;
	SInt64 frame_offset = 0;

	if((NULL == core_audio_file_container->extAudioFileRef) && !CoreAudio_UseExtAudioFile(core_audio_file_container))
	{
		sample->flags |= SOUND_SAMPLEFLAG_ERROR;
		return(1);
	}

	/* I'm confused. The Apple documentation says this:
	 "Seek position is specified in the sample rate and frame count of the file’s audio data format
	 — not your application’s audio data format."
	 My interpretation is that I want to get the "actual format of the file and compute the frame offset.
	 But when I try that, seeking goes to the wrong place.
	 When I use outputFormat, things seem to work correctly.
	 I must be misinterpreting the documentation or doing something wrong.
	 */
#if 0 /* not working */
	AudioStreamBasicDescription	actual_format;
	UInt32 format_size;
    format_size = sizeof(AudioStreamBasicDescription);
    error_result = AudioFileGetProperty(
		*core_audio_file_container->audioFileID,
		kAudioFilePropertyDataFormat,
		&format_size,
		&actual_format
	);
    if(error_result != noErr)
	{
		sample->flags |= SOUND_SAMPLEFLAG_ERROR;
		BAIL_MACRO("Core Audio: Could not GetProperty for kAudioFilePropertyDataFormat.", 0);
	} /* if */

	// packetIndex = (pos * sampleRate) / framesPerPacket
	frame_offset = (SInt64)((ms/1000.0 * actual_format.mSampleRate) / actual_format.mFramesPerPacket);
	// computed against actual format and not the client format

	// packetIndex = (pos * sampleRate) / framesPerPacket
	//	frame_offset = (SInt64)((ms/1000.0 * actual_format.mSampleRate) / actual_format.mFramesPerPacket);
#else /* seems to work, but I'm confused */
	// packetIndex = (pos * sampleRate) / framesPerPacket
	frame_offset = (SInt64)((ms/1000.0 * core_audio_file_container->outputFormat->mSampleRate) / core_audio_file_container->outputFormat->mFramesPerPacket);	
#endif
	
	// computed against actual format and not the client format
	error_result = ExtAudioFileSeek(core_audio_file_container->extAudioFileRef, frame_offset);
	if(error_result != noErr)
	{
		sample->flags |= SOUND_SAMPLEFLAG_ERROR;
	}
	return(1);
} /* CoreAudio_seek */

#endif /* __APPLE__ */


#endif /* ALMIXER_COMPILE_WITHOUT_SDL */

