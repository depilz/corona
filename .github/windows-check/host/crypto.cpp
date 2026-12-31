// Runs the engine's Windows digest class (Rtt_WinCrypto.cpp) on the cases read from stdin and prints the results.
//
//     check-crypto.exe < cases
//
// One case per line: <name>|digest or hmac|<algorithm>|<key>|<data>. A key or data is hex, or <hex>*<count> for the
// bytes repeated. One result per line: <name>=<lower case hex>. Exit 0 when every line was run, 2 on a bad line.
//
// A digest must also leave the bytes after it alone and give the same answer twice: a case that does not prints
// "overrun" or "unstable" in place of its hex.

#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <iostream>
#include <string>
// First, as in the projects' precompiled header: Rtt_Data.h and Rtt_FileSystem.h include each other through it.
#include "Core/Rtt_Config.h"
#include "Rtt_WinCrypto.h"

// The two engine functions the class needs from outside its file.
extern "C" int Rtt_LogException(const char *format, ...)
{
	va_list arguments;
	va_start(arguments, format);
	int count = vfprintf(stderr, format, arguments);
	va_end(arguments);
	return count;
}

#if !defined( Rtt_ALLOCATOR_SYSTEM )
extern "C" void Rtt_AllocatorFree(void *) {}
#endif

static const size_t kGuardSize = 32;
static const unsigned char kGuard = 0xCC;

static bool parseHex(const std::string &text, std::string &bytes)
{
	if (text.size() % 2 != 0)
	{
		return false;
	}
	for (size_t i = 0; i < text.size(); i += 2)
	{
		unsigned int value;
		if (sscanf(text.substr(i, 2).c_str(), "%2x", &value) != 1)
		{
			return false;
		}
		bytes += (char)value;
	}
	return true;
}

static bool parseBytes(const std::string &text, std::string &bytes)
{
	size_t star = text.find('*');
	std::string unit;
	if (!parseHex(text.substr(0, star), unit))
	{
		return false;
	}
	int count = star == std::string::npos ? 1 : atoi(text.c_str() + star + 1);
	for (int i = 0; i < count; i++)
	{
		bytes += unit;
	}
	return true;
}

static std::string run(const Rtt::WinCrypto &crypto, Rtt::MCrypto::Algorithm algorithm, bool isHmac,
	const std::string &key, const std::string &data)
{
	unsigned char digest[Rtt::MCrypto::kMaxDigestSize + kGuardSize];
	memset(digest, kGuard, sizeof(digest));
	Rtt::Data<const char> dataView(data.data(), (int)data.size());
	if (isHmac)
	{
		Rtt::Data<const char> keyView(key.data(), (int)key.size());
		crypto.CalculateHMAC(algorithm, keyView, dataView, digest);
	}
	else
	{
		crypto.CalculateDigest(algorithm, dataView, digest);
	}
	size_t length = crypto.GetDigestLength(algorithm);
	for (size_t i = length; i < sizeof(digest); i++)
	{
		if (digest[i] != kGuard)
		{
			return "overrun";
		}
	}
	std::string text;
	for (size_t i = 0; i < length; i++)
	{
		char pair[3];
		snprintf(pair, sizeof(pair), "%02x", digest[i]);
		text += pair;
	}
	return text;
}

int main()
{
	static const char *kNames[] = { "md4", "md5", "sha1", "sha224", "sha256", "sha384", "sha512" };
	Rtt::WinCrypto crypto;
	std::string line;
	while (std::getline(std::cin, line))
	{
		if (!line.empty() && line[line.size() - 1] == '\r')
		{
			line.erase(line.size() - 1);
		}
		if (line.empty())
		{
			continue;
		}
		std::string fields[5];
		size_t from = 0;
		for (int i = 0; i < 5; i++)
		{
			size_t to = i < 4 ? line.find('|', from) : line.size();
			if (to == std::string::npos)
			{
				fprintf(stderr, "bad case: %s\n", line.c_str());
				return 2;
			}
			fields[i] = line.substr(from, to - from);
			from = to + 1;
		}
		int algorithm = -1;
		for (int i = 0; i < Rtt::MCrypto::kNumAlgorithms; i++)
		{
			if (fields[2] == kNames[i])
			{
				algorithm = i;
			}
		}
		std::string key, data;
		if (algorithm < 0 || !parseBytes(fields[3], key) || !parseBytes(fields[4], data))
		{
			fprintf(stderr, "bad case: %s\n", line.c_str());
			return 2;
		}
		bool isHmac = fields[1] == "hmac";
		std::string first = run(crypto, (Rtt::MCrypto::Algorithm)algorithm, isHmac, key, data);
		std::string second = run(crypto, (Rtt::MCrypto::Algorithm)algorithm, isHmac, key, data);
		printf("%s=%s\n", fields[0].c_str(), first == second ? first.c_str() : "unstable");
	}
	return 0;
}
