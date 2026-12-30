#!/usr/bin/env python3
"""Extract only the URL catalog and committed media from a native MiniCC backup."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
import uuid

from decode_mcv2 import CONTAINER_LIMIT, decode_mcv2


def require(ok):
    if not ok:
        raise ValueError("Missing, damaged or unsupported backup member")


def read_member(src, entry, limit, dst=None):
    size = entry["bytes"]
    require(type(size) is int and 0 < size <= limit)
    checksum = hashlib.sha256()
    buf = bytearray()
    while size:
        chunk = src.read(min(size, 1024 * 1024))
        require(chunk)
        size -= len(chunk)
        checksum.update(chunk)
        if dst:
            dst.write(chunk)
        else:
            buf.extend(chunk)
    require(checksum.digest() == base64.b64decode(entry["sha256"], validate=True))
    return bytes(buf)


def extract(source, output):
    if output.exists() or output.is_symlink():
        raise FileExistsError("Choose a new directory")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp, source.open("rb") as src:
        work = Path(tmp) / "vault"
        work.mkdir(mode=0o700)
        require(src.read(8) == b"MINICCB1")
        end = src.seek(-40, 2)
        checksum = src.read(32)
        size = int.from_bytes(src.read(8), "big")
        require(0 < size <= 4194304 and end >= 8 + size)
        src.seek(end - size)
        raw = src.read(size)
        require(hashlib.sha256(raw).digest() == checksum)
        manifest = json.loads(raw)
        require(manifest["version"] == 1 and manifest["mcvVersion"] == 2)
        inventory = manifest["inventory"]
        require(0 < len(inventory) <= 20001 and inventory[0].get("asset") is None)
        src.seek(8)
        state = json.loads(read_member(src, inventory[0], 64 * 1024 * 1024))
        require(state["tabMetadataVersion"] == manifest["browserSchema"] in (1, 2, 3, 5, 6))
        catalog = {key: state.get(key, []) for key in ("savedResources", "tagCatalog", "vaultAssets", "media")}
        owners = {uuid.UUID(r["id"]["rawValue"]) for r in catalog["savedResources"]}
        require(len(owners) == len(catalog["savedResources"]))
        pending = {}
        for row in catalog["vaultAssets"] + catalog["media"]:
            require(uuid.UUID(row["resourceID"]["rawValue"]) in owners)
            key = uuid.UUID(row.get("capture", row)["id"])
            require(key not in pending)
            pending[key] = row
        for entry in inventory[1:]:
            key = uuid.UUID(entry["asset"])
            row = pending.pop(key)
            if "capture" in row:
                jpeg = decode_mcv2(read_member(src, entry, CONTAINER_LIMIT), key)
                require(hashlib.sha256(jpeg).digest() == base64.b64decode(row["capture"]["checksum"], validate=True))
                (work / f"{key}.jpg").write_bytes(jpeg)
            else:
                ext = row["format"]
                require(ext in ("jpg", "heic", "png", "mp4", "mov", "m4v"))
                require(entry["bytes"] == row["bytes"] and entry["sha256"] == row["checksum"])
                with (work / f"{key}.{ext}").open("xb") as dst:
                    read_member(src, entry, 32 * 1024**3, dst)
        require(not pending and src.tell() == end - size)
        (work / "catalog.json").write_text(json.dumps(catalog, indent=2, ensure_ascii=False), encoding="utf8")
        work.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("backup", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        extract(args.backup, args.output)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        parser.exit(1, "Cannot extract backup. Check integrity, free space and destination.\n")
