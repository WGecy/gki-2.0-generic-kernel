#!/usr/bin/env python3
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PACK = ROOT / "scripts" / "pack-boot.sh"
VERIFY = ROOT / "scripts" / "verify.sh"
KERNEL_SIZE = 1024
VB_OFFSET = 6144
VB_SIZE = 256
IMAGE_SIZE = 8192
FOOTER = IMAGE_SIZE - 64
VERMAGIC = b"6.6.165-android15-8-4k SMP preempt mod_unload modversions aarch64\0"


def run_bash(script, *args):
    env = os.environ.copy()
    env["PYTHON"] = sys.executable
    return subprocess.run(["bash", str(script), *map(str, args)], cwd=ROOT, env=env,
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def make_stock(with_footer=True):
    data = bytearray((i * 17 + 3) & 0xff for i in range(IMAGE_SIZE))
    data[:4096] = bytes(4096)
    data[:8] = b"ANDROID!"
    struct.pack_into("<II", data, 8, KERNEL_SIZE, 0)
    struct.pack_into("<I", data, 40, 4)
    data[4096:4096 + len(VERMAGIC)] = VERMAGIC
    if with_footer:
        data[VB_OFFSET:VB_OFFSET + 4] = b"AVB0"
        data[FOOTER:] = bytes(64)
        data[FOOTER:FOOTER + 4] = b"AVBf"
        struct.pack_into(">QQ", data, FOOTER + 20, VB_OFFSET, VB_SIZE)
    return bytes(data)


class BootScriptsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.dir = Path(self.temp.name)
        self.stock = self.dir / "stock.img"
        self.stock.write_bytes(make_stock())
        self.image = self.dir / "Image"
        payload = bytearray((i * 7) & 0xff for i in range(768))
        payload[:len(VERMAGIC)] = VERMAGIC
        self.image.write_bytes(payload)
        self.output = self.dir / "out.img"

    def tearDown(self):
        self.temp.cleanup()

    def test_pack_success_preserves_everything_else(self):
        result = run_bash(PACK, self.stock, self.image, self.output)
        self.assertEqual(result.returncode, 0, result.stderr)
        original = self.stock.read_bytes()
        output = self.output.read_bytes()
        image = self.image.read_bytes()
        self.assertEqual(len(output), len(original))
        self.assertEqual(struct.unpack_from("<I", output, 8)[0], len(image))
        self.assertEqual(output[4096:4096 + len(image)], image)
        self.assertEqual(output[4096 + len(image):4096 + KERNEL_SIZE], bytes(KERNEL_SIZE - len(image)))
        self.assertEqual(output[VB_OFFSET:VB_OFFSET + VB_SIZE], bytes(VB_SIZE))
        self.assertEqual(output[FOOTER:], bytes(64))
        allowed = [(8, 12), (4096, 4096 + KERNEL_SIZE),
                   (VB_OFFSET, VB_OFFSET + VB_SIZE), (FOOTER, IMAGE_SIZE)]
        position = 0
        for start, end in allowed:
            self.assertEqual(output[position:start], original[position:start])
            position = end
        self.assertEqual(output[position:], original[position:])

    def test_pack_rejects_oversize_without_output(self):
        self.image.write_bytes(bytes(KERNEL_SIZE + 1))
        result = run_bash(PACK, self.stock, self.image, self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())

    def test_pack_rejects_bad_magic(self):
        data = bytearray(self.stock.read_bytes())
        data[:8] = b"NOTBOOT!"
        self.stock.write_bytes(data)
        result = run_bash(PACK, self.stock, self.image, self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())

    def test_pack_rejects_missing_footer(self):
        self.stock.write_bytes(make_stock(with_footer=False))
        result = run_bash(PACK, self.stock, self.image, self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())

    def test_verify_accepts_matching_nonempty_vermagic(self):
        result = run_bash(VERIFY, self.image, self.stock)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_verify_rejects_empty_vermagic_on_both_sides(self):
        image = self.image.read_bytes()
        self.image.write_bytes(bytes(len(image)))
        stock = bytearray(self.stock.read_bytes())
        stock[4096:4096 + KERNEL_SIZE] = bytes(KERNEL_SIZE)
        self.stock.write_bytes(stock)
        result = run_bash(VERIFY, self.image, self.stock)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("完全一致", result.stdout)


if __name__ == "__main__":
    unittest.main()
