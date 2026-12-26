#!/bin/bash
# 保守原槽替换：只支持 header v4、空 boot ramdisk，且新内核不得超过原 kernel_size。
# 用法: ./pack-boot.sh <stock-boot.img> <Image> <输出.img>
set -euo pipefail
STOCK=${1:?用法: pack-boot.sh <stock-boot.img> <Image> <out.img>}
IMAGE=${2:?}
OUT=${3:?}
PYTHON=${PYTHON:-python3}

"$PYTHON" - "$STOCK" "$IMAGE" "$OUT" <<'PY'
import hashlib
import os
from pathlib import Path
import struct
import sys
import tempfile

stock_path, image_path, out_path = map(Path, sys.argv[1:4])
tmp_path = None

def require(condition, message):
    if not condition:
        raise ValueError(message)

def unchanged_ranges(before, after, allowed):
    position = 0
    for start, end in sorted(allowed):
        require(0 <= position <= start <= end <= len(before), "修改区间重叠或越界")
        require(before[position:start] == after[position:start],
                f"保留区域被修改: [{position}:{start}]")
        position = end
    require(before[position:] == after[position:],
            f"尾部保留区域被修改: [{position}:]")

try:
    require(stock_path.resolve() != out_path.resolve(), "输出不能覆盖 stock boot.img")
    original = stock_path.read_bytes()
    image = image_path.read_bytes()
    require(len(original) >= 4096, "stock boot.img 小于 4096 字节")
    require(original[:8] == b"ANDROID!", "不是 Android boot image")
    header_version, = struct.unpack_from("<I", original, 40)
    require(header_version == 4, f"只支持 header v4，实际 {header_version}")
    kernel_size, ramdisk_size = struct.unpack_from("<II", original, 8)
    require(ramdisk_size == 0, "header v4 的 boot ramdisk 必须为空，ramdisk 应位于 vendor_boot")
    require(kernel_size > 0 and 4096 + kernel_size <= len(original), "原 kernel_size 越界")
    require(len(image) > 0, "新 Image 为空")
    require(len(image) <= kernel_size,
            f"新 Image ({len(image)}) 超过原内核槽 ({kernel_size})；拒绝覆盖后续区域")

    footer = len(original) - 64
    require(footer >= 4096 + kernel_size and original[footer:footer + 4] == b"AVBf",
            "缺少位于镜像末尾的有效 AVB footer；无法安全确认 vbmeta 清理范围")
    vb_offset, vb_size = struct.unpack_from(">QQ", original, footer + 20)
    require(vb_offset >= 4096 + kernel_size, "vbmeta 与内核槽重叠")
    require(vb_offset + vb_size <= footer, "vbmeta 范围越界或与 footer 重叠")

    output = bytearray(original)
    struct.pack_into("<I", output, 8, len(image))
    output[4096:4096 + len(image)] = image
    output[4096 + len(image):4096 + kernel_size] = bytes(kernel_size - len(image))
    output[vb_offset:vb_offset + vb_size] = bytes(vb_size)
    output[footer:footer + 64] = bytes(64)

    allowed = [(8, 12), (4096, 4096 + kernel_size),
               (vb_offset, vb_offset + vb_size), (footer, footer + 64)]
    require(len(output) == len(original), "输出长度发生变化")
    unchanged_ranges(original, output, allowed)
    require(hashlib.sha256(output[4096:4096 + len(image)]).digest() ==
            hashlib.sha256(image).digest(), "内核区哈希不匹配")
    header_diff = [i for i in range(4096) if original[i] != output[i]]
    require(all(8 <= i < 12 for i in header_diff), "头部出现 kernel_size 之外的修改")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(prefix=out_path.name + ".", dir=out_path.parent, delete=False) as tmp:
        tmp_path = Path(tmp.name)
        tmp.write(output)
        tmp.flush()
        os.fsync(tmp.fileno())
    with tmp_path.open("rb") as check:
        check.seek(4096)
        require(hashlib.sha256(check.read(len(image))).digest() == hashlib.sha256(image).digest(),
                "临时输出内核校验失败")
        check.seek(0, os.SEEK_END)
        require(check.tell() == len(original), "临时输出长度校验失败")
    os.replace(tmp_path, out_path)
    tmp_path = None
    print(f"输出        : {out_path}")
    print(f"大小        : {len(output)}（与 stock 一致）")
    print(f"kernel_size : {len(image)}（原槽 {kernel_size}）")
    print(f"头部改动    : {header_diff}")
    print(f"AVB         : 已精确清零 vbmeta[{vb_offset}:{vb_offset + vb_size}] 和 footer[{footer}:{footer + 64}]")
    print("保留区域    : 逐段校验一致")
except (OSError, ValueError, struct.error) as error:
    if tmp_path is not None:
        try:
            tmp_path.unlink()
        except FileNotFoundError:
            pass
    print(f"错误: {error}", file=sys.stderr)
    sys.exit(1)
PY
