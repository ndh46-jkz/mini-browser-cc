#!/usr/bin/env python3
"""Verify an MCV2 file and explicitly extract its original JPEG."""
import argparse
import base64
import binascii
import hashlib
import json
import math
from pathlib import Path
import struct
from urllib.parse import urlsplit
import uuid

HEADER_LIMIT = 65_536
JPEG_LIMIT = 1_500_000
DIGEST_SIZE = 32
CONTAINER_LIMIT = 8 + HEADER_LIMIT + JPEG_LIMIT + DIGEST_SIZE
UNMASK = bytes(index ^ 0xA7 for index in range(256))


def decode_mcv2(container, expected_id=None):
    if not 8 + DIGEST_SIZE < len(container) <= CONTAINER_LIMIT:
        raise ValueError("Invalid container size")
    if container[:4] != b"MCV\x02":
        raise ValueError("Expected MCV version 2")
    body, digest = container[:-DIGEST_SIZE], container[-DIGEST_SIZE:]
    if hashlib.sha256(body).digest() != digest:
        raise ValueError("Container checksum mismatch")
    (header_size,) = struct.unpack(">I", body[4:8])
    if not 1 <= header_size <= HEADER_LIMIT or len(body) <= 8 + header_size:
        raise ValueError("Invalid header length")
    capture = json.loads(body[8:8 + header_size])
    if not isinstance(capture, dict):
        raise ValueError("Invalid capture header")
    capture_id = uuid.UUID(capture["id"])
    if expected_id is not None and capture_id != expected_id:
        raise ValueError("Asset identity mismatch")
    source = capture["source"]["rawValue"]
    if not isinstance(source, str) or len(source.encode("utf-8")) > 8192:
        raise ValueError("Invalid source URL")
    parsed_url = urlsplit(source)
    if parsed_url.scheme.lower() not in ("http", "https") or not parsed_url.hostname:
        raise ValueError("Invalid source URL")
    limits = {"preset": (12, 16), "validFrames": (1, 16),
              "width": (1, 4096), "height": (1, 4096), "bytes": (4, JPEG_LIMIT)}
    for key, (low, high) in limits.items():
        if type(capture[key]) is not int or not low <= capture[key] <= high:
            raise ValueError("Invalid capture metadata")
    if (capture["preset"] not in (12, 16) or capture["validFrames"] > capture["preset"]
            or capture["width"] * capture["height"] > 3_500_000
            or type(capture["created"]) not in (int, float)
            or not math.isfinite(capture["created"])):
        raise ValueError("Invalid capture metadata")
    jpeg = body[8 + header_size:].translate(UNMASK)
    original_digest = base64.b64decode(capture["checksum"], validate=True)
    if (len(jpeg) != capture["bytes"] or not jpeg.startswith(b"\xff\xd8")
            or not jpeg.endswith(b"\xff\xd9") or hashlib.sha256(jpeg).digest() != original_digest):
        raise ValueError("JPEG integrity check failed")
    return jpeg


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path, help="New JPEG output file")
    parser.add_argument("--asset-id", type=uuid.UUID, help="Expected ID from catalog")
    args = parser.parse_args()
    try:
        with args.source.open("rb") as source:
            jpeg = decode_mcv2(source.read(CONTAINER_LIMIT + 1), args.asset_id)
        with args.output.open("xb") as output:
            output.write(jpeg)
    except (OSError, ValueError, TypeError, KeyError, OverflowError, binascii.Error) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
