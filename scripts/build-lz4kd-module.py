#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build the LZ4KD Built-in Zram Switch KernelSU/Magisk module zip."""
from __future__ import annotations

import hashlib
import pathlib
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "third_party" / "lz4kd" / "ksu-module"
DEFAULT_NAME = "lz4kd-builtin-zram-switch.zip"


def module_version() -> str:
    for line in (SRC / "module.prop").read_text(encoding="utf-8").splitlines():
        if line.startswith("version="):
            return line.split("=", 1)[1].strip()
    return "unknown"


def main() -> int:
    out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "dist" / DEFAULT_NAME
    if not out.is_absolute():
        out = ROOT / out
    out.parent.mkdir(parents=True, exist_ok=True)
    prop = (SRC / "module.prop").read_text(encoding="utf-8")
    for key in ("id=", "name=", "version=", "versionCode=", "author=", "description="):
        assert any(line.startswith(key) for line in prop.splitlines()), f"module.prop missing {key}"
    files = ["module.prop", "customize.sh", "service.sh", "action.sh", "uninstall.sh"]
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for rel in files:
            path = SRC / rel
            assert path.is_file(), f"missing module file: {path}"
            data = path.read_bytes()
            if rel.endswith(".sh"):
                assert b"\r\n" not in data, f"CRLF in shell script: {rel}"
                mode = 0o100755
            else:
                mode = 0o100644
            info = zipfile.ZipInfo(rel, date_time=(2026, 1, 1, 0, 0, 0))
            info.create_system = 3  # Unix: preserve the permission bits
            info.external_attr = mode << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            info.flag_bits |= 0x800  # UTF-8 names if ever needed
            zf.writestr(info, data)
    digest = hashlib.sha256(out.read_bytes()).hexdigest()
    print(f"built {out} ({out.stat().st_size} bytes) module version {module_version()}")
    print(f"sha256 {digest}")
    with zipfile.ZipFile(out) as zf:
        bad = zf.testzip()
        assert bad is None, f"corrupt entry: {bad}"
        for info in zf.infolist():
            mode = (info.external_attr >> 16) & 0o7777
            print(f"  {mode:04o} {info.file_size:5d} {info.filename}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
