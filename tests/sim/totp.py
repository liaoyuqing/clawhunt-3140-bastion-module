#!/usr/bin/env python3
"""Compute the 6-digit TOTP code for a base32 secret (RFC 6238, SHA-1, 30 s)."""
import base64
import hashlib
import hmac
import struct
import sys
import time


def main():
    secret = sys.argv[1].strip().upper()
    secret += "=" * ((8 - len(secret) % 8) % 8)
    key = base64.b32decode(secret)
    counter = int(time.time()) // 30
    digest = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    code = (struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF) % 1000000
    print("%06d" % code)


if __name__ == "__main__":
    main()