#!/usr/bin/env python3
"""Writes crypto.txt: digest and HMAC cases with the expected values, computed here and not by the engine.

    make-crypto-cases.py            print the cases, one per line: <name>|digest or hmac|<alg>|<key>|<data>|<hex>
    make-crypto-cases.py --check    compute every value a second way and compare; also the published vectors

First way: hashlib and hmac, with an MD4 written here (hashlib has none on most machines). Second way: HMAC built by
hand from RFC 2104, and `openssl dgst` for the plain digests where the command has the algorithm.
"""

import hashlib
import hmac
import struct
import subprocess
import sys

ALGORITHMS = ("md4", "md5", "sha1", "sha224", "sha256", "sha384", "sha512")
BLOCK = {"sha384": 128, "sha512": 128}


def md4(data):
    def rotate(x, n):
        x &= 0xFFFFFFFF
        return ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF
    state = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476]
    padded = data + b"\x80" + b"\0" * ((55 - len(data)) % 64) + struct.pack("<Q", len(data) * 8)
    rounds = (
        (lambda x, y, z: (x & y) | (~x & z), 0, range(16), (3, 7, 11, 19)),
        (lambda x, y, z: (x & y) | (x & z) | (y & z), 0x5A827999,
         [i + 4 * j for i in range(4) for j in range(4)], (3, 5, 9, 13)),
        (lambda x, y, z: x ^ y ^ z, 0x6ED9EBA1, [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15], (3, 9, 11, 15)),
    )
    for at in range(0, len(padded), 64):
        words = struct.unpack("<16I", padded[at:at + 64])
        a, b, c, d = state
        for mix, constant, order, shifts in rounds:
            for step, index in enumerate(order):
                a, b, c, d = d, rotate(a + (mix(b, c, d) & 0xFFFFFFFF) + words[index] + constant, shifts[step % 4]), b, c
        state = [(x + y) & 0xFFFFFFFF for x, y in zip(state, (a, b, c, d))]
    return struct.pack("<4I", *state)


def digest(name, data):
    return md4(data) if name == "md4" else hashlib.new(name, data).digest()


def hmac_by_hand(name, key, data):
    size = BLOCK.get(name, 64)
    key = (digest(name, key) if len(key) > size else key).ljust(size, b"\0")
    inner = digest(name, bytes(k ^ 0x36 for k in key) + data)
    return digest(name, bytes(k ^ 0x5C for k in key) + inner)


def hmac_first_way(name, key, data):
    return hmac_by_hand(name, key, data) if name == "md4" else hmac.new(key, data, name).digest()


EVERY_BYTE = bytes(range(256)).hex()
# Lengths around the places where the padding or the block count changes, for blocks of 64 and of 128 bytes.
LENGTHS = (0, 1, 3, 55, 56, 57, 63, 64, 65, 111, 112, 113, 119, 120, 127, 128, 129, 1000)
DATA = [(f"len{n}", f"61*{n}") for n in LENGTHS] + [
    ("text", b"The quick brown fox jumps over the lazy dog".hex()),
    ("utf8", "Ñandú 日本語 😀".encode("utf-8").hex()),
    ("nul", "00"),
    ("nulInside", b"before\0after".hex()),
    ("everyByte", EVERY_BYTE),
    ("highBytes", "ff*200"),
    ("million", "61*1000000"),
]
KEYS = [
    ("empty", ""), ("short", b"key".hex()), ("nulInside", b"k\0y".hex()), ("highBytes", "ff80"),
    ("len63", "6b*63"), ("len64", "6b*64"), ("len65", "6b*65"), ("len127", "6b*127"), ("len128", "6b*128"),
    ("len129", "6b*129"), ("len200", "aa*200"), ("everyByte", EVERY_BYTE), ("len5000", "6b*5000"),
]
HMAC_DATA = [("empty", ""), ("text", dict(DATA)["text"]), ("nulInside", dict(DATA)["nulInside"]), ("len1000", "61*1000")]


def expand(spec):
    unit, _, count = spec.partition("*")
    return bytes.fromhex(unit) * int(count or 1)


def cases():
    for algorithm in ALGORITHMS:
        for name, data in DATA:
            yield f"{algorithm}.{name}", "digest", algorithm, "", data
        for key_name, key in KEYS:
            for data_name, data in HMAC_DATA:
                yield f"hmac.{algorithm}.key.{key_name}.{data_name}", "hmac", algorithm, key, data


def expected(kind, algorithm, key, data):
    if kind == "digest":
        return digest(algorithm, expand(data)).hex()
    return hmac_first_way(algorithm, expand(key), expand(data)).hex()


# RFC 1320 (MD4), RFC 1321 (MD5), RFC 3174 and FIPS 180 (SHA), RFC 2202 and RFC 4231 (HMAC).
PUBLISHED = [
    ("digest", "md4", "", b"", "31d6cfe0d16ae931b73c59d7e0c089c0"),
    ("digest", "md4", "", b"abc", "a448017aaf21d8525fc10ae87aa6729d"),
    ("digest", "md4", "", b"12345678901234567890123456789012345678901234567890123456789012345678901234567890",
     "e33b4ddc9c38f2199c3e7b164fcc0536"),
    ("digest", "md5", "", b"abc", "900150983cd24fb0d6963f7d28e17f72"),
    ("digest", "sha1", "", b"abc", "a9993e364706816aba3e25717850c26c9cd0d89d"),
    ("digest", "sha224", "", b"abc", "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7"),
    ("digest", "sha256", "", b"abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
    ("hmac", "md5", b"Jefe", b"what do ya want for nothing?", "750c783e6ab0b503eaa86e310a5db738"),
    ("hmac", "sha1", b"Jefe", b"what do ya want for nothing?", "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79"),
    ("hmac", "sha224", b"Jefe", b"what do ya want for nothing?",
     "a30e01098bc6dbbf45690f3a7e9e6d0f8bbea2a39e6148008fd05e44"),
    ("hmac", "sha256", b"Jefe", b"what do ya want for nothing?",
     "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"),
]


def openssl(algorithm, data):
    command = ["openssl", "dgst", "-provider", "legacy", "-provider", "default", f"-{algorithm}"]
    done = subprocess.run(command, input=data, capture_output=True)
    return done.stdout.decode().split()[-1] if done.returncode == 0 and done.stdout else None


def check():
    wrong, asked, skipped = 0, 0, set()
    for kind, algorithm, key, data, value in PUBLISHED:
        got = digest(algorithm, data) if kind == "digest" else hmac_first_way(algorithm, key, data)
        wrong += got.hex() != value
    for name, kind, algorithm, key, data in cases():
        value = expected(kind, algorithm, key, data)
        if kind == "hmac":
            second = hmac_by_hand(algorithm, expand(key), expand(data)).hex()
        else:
            second = openssl(algorithm, expand(data))
            if second is None:
                skipped.add(algorithm)
                continue
        asked += 1
        if second != value:
            wrong += 1
            print(f"differs: {name}")
    print(f"{len(PUBLISHED)} published values, {asked} values computed twice, openssl has no: "
          f"{', '.join(sorted(skipped)) or 'nothing missing'}; {wrong} wrong")
    return 1 if wrong else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        sys.exit(check())
    for case in cases():
        print("|".join(case) + "|" + expected(*case[1:]))
