#!/usr/bin/env bash
# Compile the unmodified scalar LZ4KD codec against tiny host shims and run
# deterministic ordinary/delta round-trips (including repeat offsets 2..31).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/third_party/lz4kds/crystal_hybridswap/sddc/lz4kd"
CC="${CC:-gcc}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# MinGW's long is 32-bit while the target is LP64 ARM64; use the 64-bit ctz
# spelling on every host so the harness tests the intended scalar semantics.
CFLAGS=(-std=gnu11 -O2 -Wall -Wextra)
if [ "${SANITIZE:-0}" = 1 ]; then
  CFLAGS=(-std=gnu11 -O1 -g -Wall -Wextra -fsanitize=address,undefined -fno-omit-frame-pointer)
fi
"$CC" "${CFLAGS[@]}" \
  -D__builtin_ctzl=__builtin_ctzll \
  -include "$ROOT/tests/host/include/host_compat.h" \
  -I "$ROOT/tests/host/include" -I "$SRC" \
  "$ROOT/tests/host/test_lz4kd.c" \
  "$SRC/lz4kd_encode.c" "$SRC/lz4kd_encode_delta.c" "$SRC/lz4kd_decode.c" \
  -o "$TMP/test_lz4kd"
"$TMP/test_lz4kd"
