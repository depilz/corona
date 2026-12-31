/* Renders markdown files the way the Simulator's message window does (Corona.Simulator/HtmlMessageDlg.cpp,
   SetHtmlFromMarkdown): the same line break rewriting, the same renderer flags, and the closing NUL given to the
   renderer as part of the text, so the window shows the HTML only up to that NUL.

       check-markdown.exe <file.md>...

   Prints, per file, "== <index>", the HTML the window shows, and "-- <bytes in the whole output> <NUL bytes>". */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "sundown/markdown.h"
#include "sundown/html.h"
#include "sundown/buffer.h"
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

static char *readFile(const char *path)
{
	FILE *file = fopen(path, "rb");
	char *text;
	long size;
	if (!file) return NULL;
	fseek(file, 0, SEEK_END);
	size = ftell(file);
	fseek(file, 0, SEEK_SET);
	text = (char *)calloc((size_t)size + 1, 1);
	if (fread(text, 1, (size_t)size, file) != (size_t)size) size = 0;
	fclose(file);
	return text;
}

static char *replaceAll(char *text, const char *from, const char *to)
{
	size_t fromLength = strlen(from), toLength = strlen(to);
	char *result = (char *)calloc(strlen(text) * (toLength + 1) + 1, 1);
	char *out = result, *in = text;
	while (*in)
	{
		if (strncmp(in, from, fromLength) == 0)
		{
			memcpy(out, to, toLength);
			out += toLength;
			in += fromLength;
		}
		else
		{
			*out++ = *in++;
		}
	}
	free(text);
	return result;
}

int main(int argc, char **argv)
{
	int i;
#ifdef _WIN32
	_setmode(_fileno(stdout), _O_BINARY);
#endif
	for (i = 1; i < argc; i++)
	{
		struct sd_callbacks callbacks;
		struct html_renderopt options;
		struct sd_markdown *markdown;
		struct buf *output = bufnew(64);
		size_t nuls = 0, j;
		char *text = readFile(argv[i]);
		if (!text)
		{
			fprintf(stderr, "cannot read %s\n", argv[i]);
			return 2;
		}
		text = replaceAll(text, "\r\n", "\n");
		text = replaceAll(text, "\n", "  \n");
		text = replaceAll(text, "  \n  \n", "\n\n");
		memset(&callbacks, 0, sizeof(callbacks));
		memset(&options, 0, sizeof(options));
		sdhtml_renderer(&callbacks, &options, 0);
		markdown = sd_markdown_new(0, 16, &callbacks, &options);
		sd_markdown_render(output, (const uint8_t *)text, strlen(text) + 1, markdown);
		sd_markdown_free(markdown);
		for (j = 0; j < output->size; j++) nuls += output->data[j] == 0;
		printf("== %d\n%s\n-- %lu %lu\n", i, bufcstr(output), (unsigned long)output->size, (unsigned long)nuls);
		bufrelease(output);
		free(text);
	}
	return 0;
}
