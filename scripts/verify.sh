#!/bin/bash
# 比较新 Image 与 stock boot.img 的 vermagic；一致只是模块兼容的必要条件之一。
set -euo pipefail
GKI_ROOT=${GKI_ROOT:-${HOME}/gki-kernel}
NEW=${1:-$GKI_ROOT/common/out/arch/arm64/boot/Image}
STOCK=${2:-/path/to/stock_boot.img}
[ -r "$NEW" ] || { echo "新 Image 不可读: $NEW" >&2; exit 1; }
[ -r "$STOCK" ] || { echo "stock boot.img 不可读: $STOCK" >&2; exit 1; }

pick_version() { strings -a "$1" | grep -m1 "Linux version" || true; }
pick_vermagic() { strings -a "$1" | grep -m1 -E '^6\.6\.[0-9]+.*modversions aarch64' || true; }

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
PYTHON=${PYTHON:-python3}
"$PYTHON" - "$STOCK" "$TMP" <<'PY'
from pathlib import Path
import struct
import sys

source = Path(sys.argv[1]).read_bytes()
if len(source) < 4096 or source[:8] != b"ANDROID!":
    raise SystemExit("stock 不是有效 Android boot image")
version, = struct.unpack_from("<I", source, 40)
if version != 4:
    raise SystemExit(f"只支持 header v4，实际 {version}")
kernel_size, = struct.unpack_from("<I", source, 8)
if kernel_size == 0 or 4096 + kernel_size > len(source):
    raise SystemExit("stock kernel_size 无效或越界")
Path(sys.argv[2]).write_bytes(source[4096:4096 + kernel_size])
PY

echo "== 新 Image: $NEW"
pick_version "$NEW"
NEW_VM=$(pick_vermagic "$NEW")
echo "vermagic: ${NEW_VM:-未提取到}"
echo "== stock: $STOCK"
pick_version "$TMP"
STOCK_VM=$(pick_vermagic "$TMP")
echo "vermagic: ${STOCK_VM:-未提取到}"

if [ -z "$NEW_VM" ] || [ -z "$STOCK_VM" ]; then
  echo "❌ 两侧都必须提取到非空 vermagic，禁止空值相等假阳性" >&2
  exit 1
fi
if [ "$NEW_VM" != "$STOCK_VM" ]; then
  echo "❌ vermagic 不一致：" >&2
  diff <(printf '%s\n' "$STOCK_VM") <(printf '%s\n' "$NEW_VM") || true
  exit 1
fi
echo "✅ vermagic 一致——通过必要兼容性检查；仍需验证符号 CRC 和厂商模块实际加载。"
