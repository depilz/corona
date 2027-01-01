//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include "stdafx.h"
#include "Rtt_WinCrypto.h"
#include "Core\Rtt_Build.h"
#include "hmac_sha2.h"
#include <bcrypt.h>


namespace Rtt
{

#pragma region Private Functions
/// Fetches the Windows CNG name of the given algorithm.
/// @return Returns null for SHA-224, which Windows does not provide, and for an unknown algorithm.
static LPCWSTR GetCngNameFor(MCrypto::Algorithm algorithm)
{
	switch (algorithm)
	{
		case MCrypto::kMD4Algorithm:		return BCRYPT_MD4_ALGORITHM;
		case MCrypto::kMD5Algorithm:		return BCRYPT_MD5_ALGORITHM;
		case MCrypto::kSHA1Algorithm:		return BCRYPT_SHA1_ALGORITHM;
		case MCrypto::kSHA256Algorithm:		return BCRYPT_SHA256_ALGORITHM;
		case MCrypto::kSHA384Algorithm:		return BCRYPT_SHA384_ALGORITHM;
		case MCrypto::kSHA512Algorithm:		return BCRYPT_SHA512_ALGORITHM;
		default:							return nullptr;
	}
}

/// Fetches the Windows CNG provider of the given algorithm, opening it the first time it is asked for.
///
/// Opening a provider is slow, so it stays open until the process ends. Its handle can be shared by all threads.
/// A failure is not remembered. The next call will try again.
static NTSTATUS GetProviderFor(MCrypto::Algorithm algorithm, bool isHmac, BCRYPT_ALG_HANDLE &provider)
{
	static PVOID volatile sProviders[MCrypto::kNumAlgorithms][2];

	PVOID volatile *cachedPointer = &sProviders[algorithm][isHmac ? 1 : 0];
	provider = ::InterlockedCompareExchangePointer(cachedPointer, nullptr, nullptr);
	if (provider)
	{
		return 0;
	}

	BCRYPT_ALG_HANDLE newProvider = nullptr;
	NTSTATUS status = ::BCryptOpenAlgorithmProvider(
			&newProvider, GetCngNameFor(algorithm), nullptr, isHmac ? BCRYPT_ALG_HANDLE_HMAC_FLAG : 0);
	if (!BCRYPT_SUCCESS(status))
	{
		return status;
	}

	provider = ::InterlockedCompareExchangePointer(cachedPointer, newProvider, nullptr);
	if (provider)
	{
		// Another thread was faster. Use its provider.
		::BCryptCloseAlgorithmProvider(newProvider, 0);
	}
	else
	{
		provider = newProvider;
	}
	return 0;
}

/// Hashes the given data with Windows CNG. The hash is an HMAC if given a key, which is allowed to be empty.
/// @return Returns false if Windows failed to do so. This is logged and the digest will be filled with zeros.
static bool HashWithCng(
	MCrypto::Algorithm algorithm, const Rtt::Data<const char> *key,
	const char *data, size_t dataLength, U8 *digest, size_t digestLength)
{
	static UCHAR sEmpty[1] = { 0 };

	BCRYPT_ALG_HANDLE provider = nullptr;
	BCRYPT_HASH_HANDLE hash = nullptr;
	NTSTATUS status = GetProviderFor(algorithm, (key != nullptr), provider);
	if (BCRYPT_SUCCESS(status))
	{
		PUCHAR keyBytes = nullptr;
		ULONG keyLength = 0;
		if (key)
		{
			keyLength = (ULONG)key->GetLength();
			keyBytes = (keyLength > 0) ? (PUCHAR)key->GetData() : sEmpty;
		}
		status = ::BCryptCreateHash(provider, &hash, nullptr, 0, keyBytes, keyLength, 0);
	}
	if (BCRYPT_SUCCESS(status) && (dataLength > 0))
	{
		status = ::BCryptHashData(hash, (PUCHAR)data, (ULONG)dataLength, 0);
	}
	if (BCRYPT_SUCCESS(status))
	{
		status = ::BCryptFinishHash(hash, digest, (ULONG)digestLength, 0);
	}
	if (hash)
	{
		::BCryptDestroyHash(hash);
	}
	if (!BCRYPT_SUCCESS(status))
	{
		memset(digest, 0, digestLength);
		Rtt_LogException("Windows failed to calculate a hash. (Algorithm: %d, Status: 0x%08X)\r\n", algorithm, status);
		return false;
	}
	return true;
}

#pragma endregion


#pragma region Public Methods
size_t WinCrypto::GetDigestLength(Algorithm algorithm) const
{
	// Return the byte length of the hash for the given algorithm.
	switch (algorithm)
	{
		case kMD4Algorithm:			return 16;
		case kMD5Algorithm:			return kMD5DigestSize;
		case kSHA1Algorithm:		return 20;
		case kSHA224Algorithm:		return SHA224_DIGEST_SIZE;
		case kSHA256Algorithm:		return 32;
		case kSHA384Algorithm:		return 48;
		case kSHA512Algorithm:		return 64;
	}

	// The given algorithm is not supported or unknown.
	Rtt_LogException("The given crypto algorithm is not supported on this platform.\r\n");
	return 0;
}

void WinCrypto::CalculateDigest(Algorithm algorithm, const Rtt::Data<const char> &data, U8 *digest) const
{
	if (kSHA224Algorithm == algorithm)
	{
		sha224((const unsigned char*)data.GetData(), (unsigned int)data.GetLength(), digest);
	}
	else if (GetCngNameFor(algorithm))
	{
		HashWithCng(algorithm, nullptr, data.GetData(), data.GetLength(), digest, GetDigestLength(algorithm));
	}
}

void WinCrypto::CalculateHMAC(
	Algorithm algorithm, const Rtt::Data<const char> &key, const Rtt::Data<const char> &data, U8 *digest) const
{
	if (kSHA224Algorithm == algorithm)
	{
		hmac_sha224(
				(unsigned char*)key.GetData(), (unsigned int)key.GetLength(),
				(unsigned char*)data.GetData(), (unsigned int)data.GetLength(), digest, SHA224_DIGEST_SIZE);
	}
	else if (GetCngNameFor(algorithm))
	{
		HashWithCng(algorithm, &key, data.GetData(), data.GetLength(), digest, GetDigestLength(algorithm));
	}
}

bool WinCrypto::CalculateMD5(const char *data, size_t length, U8 (&digest)[kMD5DigestSize])
{
	return HashWithCng(kMD5Algorithm, nullptr, data, length, digest, sizeof(digest));
}

#pragma endregion

} // namespace Rtt
