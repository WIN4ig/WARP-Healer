#!/usr/bin/env python3
"""Compile OpenWrt LuCI .po catalog to binary .lmo and validate JS i18n keys."""
import argparse
import re
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
JS_FILE = ROOT / "rootfs/www/luci-static/resources/view/warp-healer/warp-healer.js"
PO_FILE = ROOT / "po/ru/warp-healer.po"
LMO_FILE = ROOT / "rootfs/usr/lib/lua/luci/i18n/warp-healer.ru.lmo"


def sfh(s: str) -> int:
    b = s.encode("utf-8")
    n = len(b)
    if n == 0:
        return 0
    h = n
    rem = n & 3
    n >>= 2
    i = 0
    while n > 0:
        h = (h + struct.unpack_from("<H", b, i)[0]) & 0xFFFFFFFF
        tmp = ((struct.unpack_from("<H", b, i + 2)[0] << 11) ^ h) & 0xFFFFFFFF
        h = ((h << 16) ^ tmp) & 0xFFFFFFFF
        h = (h + (h >> 11)) & 0xFFFFFFFF
        i += 4
        n -= 1
    if rem == 3:
        h = (h + struct.unpack_from("<H", b, i)[0]) & 0xFFFFFFFF
        h = (h ^ ((h << 16) & 0xFFFFFFFF)) & 0xFFFFFFFF
        v = b[i + 2] if b[i + 2] < 128 else b[i + 2] - 256
        h = (h ^ ((v << 18) & 0xFFFFFFFF)) & 0xFFFFFFFF
        h = (h + (h >> 11)) & 0xFFFFFFFF
    elif rem == 2:
        h = (h + struct.unpack_from("<H", b, i)[0]) & 0xFFFFFFFF
        h = (h ^ ((h << 11) & 0xFFFFFFFF)) & 0xFFFFFFFF
        h = (h + (h >> 17)) & 0xFFFFFFFF
    elif rem == 1:
        v = b[i] if b[i] < 128 else b[i] - 256
        h = (h + v) & 0xFFFFFFFF
        h = (h ^ ((h << 10) & 0xFFFFFFFF)) & 0xFFFFFFFF
        h = (h + (h >> 1)) & 0xFFFFFFFF
    h = (h ^ ((h << 3) & 0xFFFFFFFF)) & 0xFFFFFFFF
    h = (h + (h >> 5)) & 0xFFFFFFFF
    h = (h ^ ((h << 4) & 0xFFFFFFFF)) & 0xFFFFFFFF
    h = (h + (h >> 17)) & 0xFFFFFFFF
    h = (h ^ ((h << 25) & 0xFFFFFFFF)) & 0xFFFFFFFF
    h = (h + (h >> 6)) & 0xFFFFFFFF
    return h


_PO_UNESC_MAP = {
    "n": "\n",
    "t": "\t",
    "r": "\r",
    "\\": "\\",
    '"': '"',
}


def unesc_po(s: str) -> str:
    return re.sub(r'\\([ntr\\"])', lambda m: _PO_UNESC_MAP[m.group(1)], s)


def parse_po(path: Path) -> dict[str, str]:
    entries = {}
    cur_type = None
    cur_id = []
    cur_str = []
    is_fuzzy = False

    def flush():
        if cur_id and not is_fuzzy:
            k = "".join(cur_id)
            v = "".join(cur_str)
            if k:
                entries[k] = v

    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            flush()
            cur_type = None
            cur_id = []
            cur_str = []
            is_fuzzy = False
        elif line.startswith("#"):
            if line.startswith("#,") and "fuzzy" in line:
                is_fuzzy = True
        elif line.startswith("msgid "):
            flush()
            cur_id = [unesc_po(line[6:].strip()[1:-1])]
            cur_str = []
            cur_type = "id"
        elif line.startswith("msgstr "):
            cur_str = [unesc_po(line[7:].strip()[1:-1])]
            cur_type = "str"
        elif line.startswith('"') and line.endswith('"'):
            part = unesc_po(line[1:-1])
            if cur_type == "id":
                cur_id.append(part)
            elif cur_type == "str":
                cur_str.append(part)
    flush()
    return entries


def extract_js_keys(path: Path) -> list[str]:
    src = path.read_text(encoding="utf-8")
    keys = []
    for m in re.finditer(r"_\(\s*'((?:[^'\\]|\\.)*)'\s*\)", src):
        raw = m.group(1).replace("\\'", "'").replace('\\"', '"')
        if raw not in keys:
            keys.append(raw)
    return keys


def compile_lmo(entries: dict[str, str]) -> bytes:
    blob = bytearray()
    index = []
    seen_hashes = {}
    for k, v in entries.items():
        kh = sfh(k)
        if kh in seen_hashes:
            raise SystemExit(f"Hash collision: {k!r} vs {seen_hashes[kh]!r}")
        seen_hashes[kh] = k
        vb = v.encode("utf-8")
        off = len(blob)
        blob.extend(vb)
        pad = (4 - (len(blob) & 3)) & 3
        blob.extend(b"\x00" * pad)
        index.append((kh, 1, off, len(vb)))

    index.sort(key=lambda x: x[0])
    idx_off = len(blob)
    for kh, vh, off, length in index:
        blob.extend(struct.pack(">IIII", kh, vh, off, length))
    blob.extend(struct.pack(">I", idx_off))
    return bytes(blob)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="Verify keys and LMO match without writing")
    args = ap.parse_args()

    js_keys = extract_js_keys(JS_FILE)
    po_entries = parse_po(PO_FILE)
    missing = [k for k in js_keys if k not in po_entries or not po_entries[k]]
    if missing:
        raise SystemExit(f"Missing PO translations: {missing}")

    lmo_bytes = compile_lmo(po_entries)
    if args.check:
        if not LMO_FILE.exists() or LMO_FILE.read_bytes() != lmo_bytes:
            raise SystemExit("LMO out of date; run tools/build_lmo.py")
        print(f"CHECK OK: {len(js_keys)} JS keys, {len(po_entries)} PO/LMO entries, {len(lmo_bytes)} bytes")
    else:
        LMO_FILE.parent.mkdir(parents=True, exist_ok=True)
        LMO_FILE.write_bytes(lmo_bytes)
        print(f"BUILT OK: {len(js_keys)} JS keys, {len(po_entries)} PO/LMO entries -> {LMO_FILE}")


if __name__ == "__main__":
    main()
