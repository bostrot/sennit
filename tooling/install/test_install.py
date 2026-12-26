"""Tests for the desktop installer and the self-hosting image pins.

    python3 -m unittest discover -s tooling/install -v

install.sh runs against stand-ins for curl and uname, so no network is used:
curl answers the release API with a fixture and serves a local archive.
"""

import hashlib
import io
import json
import os
import re
import stat
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
INSTALL_SH = ROOT / "tooling" / "install" / "install.sh"
INSTALL_PS1 = ROOT / "tooling" / "install" / "install.ps1"
SELFHOST_COMPOSE = ROOT / "tooling" / "selfhost" / "compose.yaml"

ASSET = "Sennit-9.9.9-linux-x64.tar.gz"
URL = f"https://github.com/bostrot/sennit/releases/download/v9.9.9/{ASSET}"

FAKE_CURL = """#!/bin/sh
out=
url=
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift ;;
    http*) url=$1 ;;
  esac
  shift
done
case "$url" in
  https://api.github.com/*) cat "$FAKE_API" ;;
  *.tar.gz) cp "$FAKE_ASSET" "$out" ;;
  *) exit 22 ;;
esac
"""

FAKE_UNAME = """#!/bin/sh
case "$1" in
  -s) echo Linux ;;
  -m) echo x86_64 ;;
esac
"""


# Prints what the file named after the library or program says, if there is one.
FAKE_LDD = """#!/bin/sh
cat "$FAKE_LDD_DIR/$(basename "$1")" 2>/dev/null
"""

FAKE_LDCONFIG = """#!/bin/sh
echo "$FAKE_LDCONFIG"
"""


def _archive() -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        body = b"#!/bin/sh\necho sennit\n"
        info = tarfile.TarInfo("sennit")
        info.size = len(body)
        info.mode = 0o755
        tar.addfile(info, io.BytesIO(body))
        plugin = tarfile.TarInfo("lib/libfc_native_video_thumbnail_plugin.so")
        tar.addfile(plugin, io.BytesIO())
    return buf.getvalue()


class InstallShTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        for name, body in (
            ("curl", FAKE_CURL),
            ("uname", FAKE_UNAME),
            ("ldd", FAKE_LDD),
            ("ldconfig", FAKE_LDCONFIG),
        ):
            path = self.bin / name
            path.write_text(body)
            path.chmod(path.stat().st_mode | stat.S_IEXEC)
        self.asset = self.tmp / "asset.tar.gz"
        self.asset.write_bytes(_archive())
        self.sha = hashlib.sha256(self.asset.read_bytes()).hexdigest()
        self.prefix = self.tmp / "prefix"
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.ldd = self.tmp / "ldd"
        self.ldd.mkdir()
        self.gles = "libGLESv2.so.2 (libc6,x86-64) => /usr/lib/libGLESv2.so.2"
        self.ldconfig = f"{self.gles}\nlibmpv.so.2 (libc6,x86-64) => /usr/lib/libmpv.so.2"

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)], check=False)

    def run_install(self, assets):
        api = self.tmp / "release.json"
        # The API pretty-prints and lists other fields between these; the
        # installer only relies on the digest coming before the URL.
        api.write_text(json.dumps({"tag_name": "v9.9.9", "assets": assets}, indent=2))
        env = {
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "HOME": str(self.home),
            "PREFIX": str(self.prefix),
            "FAKE_API": str(api),
            "FAKE_ASSET": str(self.asset),
            "FAKE_LDD_DIR": str(self.ldd),
            "FAKE_LDCONFIG": self.ldconfig,
        }
        return subprocess.run(
            ["sh", str(INSTALL_SH)], env=env, capture_output=True, text=True
        )

    def asset_entry(self, name=ASSET, url=URL, digest=None):
        entry = {"name": name, "uploader": {"login": "github-actions[bot]"}}
        if digest is not None:
            entry["digest"] = digest
        entry["browser_download_url"] = url
        return entry

    def installed(self):
        return (self.prefix / "share" / "sennit" / "sennit").exists()

    def test_installs_when_the_digest_matches(self):
        other = self.asset_entry(
            name="Sennit-9.9.9-macos.zip",
            url=URL.replace("linux-x64.tar.gz", "macos.zip"),
            digest="sha256:" + "0" * 64,
        )
        result = self.run_install([other, self.asset_entry(digest=f"sha256:{self.sha}")])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.installed())

    def test_refuses_a_download_that_does_not_match(self):
        result = self.run_install([self.asset_entry(digest="sha256:" + "a" * 64)])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not match", result.stderr)
        self.assertFalse(self.installed())

    def test_refuses_an_asset_without_a_digest(self):
        result = self.run_install([self.asset_entry()])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no SHA-256", result.stderr)
        self.assertFalse(self.installed())

    def test_does_not_borrow_the_previous_assets_digest(self):
        earlier = self.asset_entry(
            name="Sennit-9.9.9-android.apk",
            url=URL.replace("linux-x64.tar.gz", "android.apk"),
            digest=f"sha256:{self.sha}",
        )
        result = self.run_install([earlier, self.asset_entry()])
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.installed())

    def test_refuses_a_malformed_digest(self):
        result = self.run_install([self.asset_entry(digest=f"sha256:{self.sha[:-1]}")])
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.installed())


    def install_ok(self):
        result = self.run_install([self.asset_entry(digest=f"sha256:{self.sha}")])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.installed())
        return result.stdout

    def test_says_nothing_when_every_library_is_there(self):
        (self.ldd / "sennit").write_text("\tlibgtk-3.so.0 => /usr/lib/libgtk-3.so.0\n")
        out = self.install_ok()
        for word in ("missing", "will not start", "Optional"):
            self.assertNotIn(word, out)

    def test_names_the_missing_libraries(self):
        (self.ldd / "sennit").write_text(
            "\tlibgtk-3.so.0 => not found\n\tlibc.so.6 => /usr/lib/libc.so.6\n"
        )
        out = self.install_ok()
        self.assertIn("Sennit will not start yet", out)
        self.assertIn("  libgtk-3.so.0\n", out)
        self.assertNotIn("libc.so.6", out)
        self.assertIn("Install", out)

    def test_names_a_missing_library_ldd_does_not_list(self):
        self.ldconfig = "libmpv.so.2 (libc6,x86-64) => /usr/lib/libmpv.so.2"
        out = self.install_ok()
        self.assertIn("Sennit will not start yet", out)
        self.assertIn("  libGLESv2.so.2\n", out)

    def test_says_when_the_system_is_too_old(self):
        (self.ldd / "sennit").write_text(
            "./sennit: /lib/libc.so.6: version `GLIBC_2.38' not found (required by x)\n"
        )
        out = self.install_ok()
        self.assertIn("older than the build allows (missing GLIBC_2.38)", out)

    def test_says_what_is_lost_without_libmpv(self):
        self.ldconfig = self.gles
        out = self.install_ok()
        self.assertIn("cannot play voice messages", out)
        self.assertNotIn("will not start", out)

    def test_ffmpeg_is_optional(self):
        (self.ldd / "libfc_native_video_thumbnail_plugin.so").write_text(
            "\tlibavcodec.so.62 => not found\n"
        )
        out = self.install_ok()
        self.assertIn("Optional: FFmpeg 8", out)
        self.assertNotIn("will not start", out)


class InstallPs1Test(unittest.TestCase):
    """No PowerShell on the CI runner; check the script keeps its hash check."""

    def test_checks_the_listed_sha256_before_extracting(self):
        script = INSTALL_PS1.read_text()
        check = script.index("Get-FileHash -Algorithm SHA256")
        self.assertIn("$asset.digest", script)
        self.assertLess(script.index("Invoke-WebRequest"), check)
        self.assertLess(check, script.index("Expand-Archive"))


class SelfhostImagesTest(unittest.TestCase):
    def test_every_pulled_image_is_pinned_by_digest(self):
        images = re.findall(r"^\s*image:\s*(\S+)", SELFHOST_COMPOSE.read_text(), re.M)
        self.assertTrue(images)
        # Images built locally from this repository end in :local.
        pulled = [i for i in images if not i.endswith(":local")]
        unpinned = [i for i in pulled if not re.search(r"@sha256:[0-9a-f]{64}$", i)]
        self.assertEqual(unpinned, [])


if __name__ == "__main__":
    unittest.main()
