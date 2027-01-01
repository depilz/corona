//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#pragma once

#include "Rtt_MCrypto.h"


namespace Rtt
{

class WinCrypto : public MCrypto
{
	public:
		enum
		{
			kMD5DigestSize = 16
		};

		virtual size_t GetDigestLength(Algorithm algorithm) const;
		virtual void CalculateDigest(Algorithm algorithm, const Rtt::Data<const char> & data, U8 *md) const;
		virtual void CalculateHMAC(
						Algorithm algorithm, const Rtt::Data<const char> & key,
						const Rtt::Data<const char> & data, U8 *outMac) const;

		/// Calculates the MD5 hash of the given bytes.
		/// @return Returns false if Windows failed to do so, in which case the digest is filled with zeros.
		static bool CalculateMD5(const char *data, size_t length, U8 (&digest)[kMD5DigestSize]);
};

}	// namespace Rtt
