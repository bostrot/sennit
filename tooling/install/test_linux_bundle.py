"""Tests for the check of the finished Linux tarball."""

import io
import struct
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import linux_bundle  # noqa: E402


def elf(needed=(), runpath="$ORIGIN"):
    """The least of an ELF file the check reads: one segment, one dynamic."""
    strings = b"\0"
    tags = []
    for tag, text in [(1, n) for n in needed] + ([(29, runpath)] if runpath else []):
        tags.append((tag, len(strings)))
        strings += text.encode() + b"\0"
    start = 64 + 2 * 56
    dynamic_size = (len(tags) + 2) * 16
    tags = [(5, 0x1000 + start + dynamic_size), *tags, (0, 0)]
    dynamic = b"".join(struct.pack("<qQ", *t) for t in tags)
    size = start + len(dynamic) + len(strings)
    header = b"\x7fELF\x02\x01".ljust(16, b"\0") + struct.pack(
        "<HHIQQQIHHHHHH", 3, 62, 1, 0, 64, 0, 0, 64, 56, 2, 0, 0, 0
    )
    load = struct.pack("<IIQQQQQQ", 1, 5, 0, 0x1000, 0, size, size, 4096)
    dyn = struct.pack(
        "<IIQQQQQQ", 2, 6, start, 0x1000 + start, 0, len(dynamic), len(dynamic), 8
    )
    return header + load + dyn + dynamic + strings


def good():
    """A bundle laid out as the release's is."""
    return {
        "weft": elf(["libonnx_plugin.so", "libgtk-3.so.0"], "$ORIGIN/lib"),
        "lib/libonnx_plugin.so": elf(["libonnxruntime.so.1", "libc.so.6"]),
        "lib/libonnxruntime.so.1": elf(["libc.so.6"], None),
        "lib/libonnxruntime.so": "libonnxruntime.so.1",
        "lib/libfc_native_video_thumbnail_plugin.so": elf(["libavcodec.so.62"]),
        "data/icudtl.dat": b"data",
    }


class LinuxBundleTest(unittest.TestCase):
    def problems(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "bundle.tar.gz"
            with tarfile.open(path, "w:gz") as tar:
                for name, body in files.items():
                    info = tarfile.TarInfo(f"./{name}")
                    if isinstance(body, str):
                        info.type, info.linkname = tarfile.SYMTYPE, body
                        tar.addfile(info)
                        continue
                    info.mode = 0o755 if name == "weft" else 0o644
                    info.size = len(body)
                    tar.addfile(info, io.BytesIO(body))
            return linux_bundle.problems(path)

    def test_a_complete_bundle_passes(self):
        self.assertEqual(self.problems(good()), [])

    def test_a_symlink_to_nothing_and_a_missing_library(self):
        files = good()
        del files["lib/libonnxruntime.so.1"]
        found = "\n".join(self.problems(files))
        self.assertIn("lib/libonnxruntime.so is a symlink to libonnxruntime.so.1", found)
        self.assertIn("lib/libonnx_plugin.so needs libonnxruntime.so.1", found)

    def test_a_runpath_of_the_build_machine(self):
        files = good()
        files["lib/libonnx_plugin.so"] = elf(["libonnxruntime.so.1"], "/home/ci/lib")
        found = "\n".join(self.problems(files))
        self.assertIn("looks for libraries in /home/ci/lib", found)
        self.assertIn("does not look in lib/", found)

    def test_a_system_library_nobody_was_told_about(self):
        files = good()
        files["weft"] = elf(["libavcodec.so.62"], "$ORIGIN/lib")
        found = self.problems(files)
        self.assertEqual(len(found), 1)
        self.assertIn("weft needs libavcodec.so.62", found[0])

    def test_the_app_must_not_need_an_optional_library(self):
        files = good()
        files["weft"] = elf(["libfc_native_video_thumbnail_plugin.so"], "$ORIGIN/lib")
        self.assertIn("should be optional", "\n".join(self.problems(files)))

    def test_an_archive_without_the_app(self):
        files = good()
        del files["weft"]
        self.assertIn("expected one program", "\n".join(self.problems(files)))


if __name__ == "__main__":
    unittest.main()
