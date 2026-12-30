#!/usr/bin/env python3
"""Checks that a finished Linux tarball brings every library it should.

    python3 tooling/install/linux_bundle.py dist/Sennit-1.2.3-linux-x64.tar.gz

Reads the archive itself, not the build directory, so it sees what a user
downloads. It fails when

- a symlink points at something the archive does not have,
- a library is needed that is neither in lib/ nor in SYSTEM below,
- the app or a plugin would not find a bundled library, because its RUNPATH
  does not name lib/, or
- a RUNPATH names a directory of the build machine.

start_linux_bundle.sh then starts the same archive on a clean system.
"""

import posixpath
import struct
import sys
import tarfile

# What the system has to bring. README.md ("Linux") and install.sh tell people
# to install these, so a name added here needs a look at both.
SYSTEM = {
    # glibc and the compiler runtimes
    "libc.so.6", "libm.so.6", "libdl.so.2", "libpthread.so.0", "librt.so.1",
    "ld-linux-x86-64.so.2", "ld-linux-aarch64.so.1",
    "libstdc++.so.6", "libgcc_s.so.1", "libgomp.so.1", "libz.so.1",
    # GTK 3 and what it is made of
    "libgtk-3.so.0", "libgdk-3.so.0", "libglib-2.0.so.0", "libgobject-2.0.so.0",
    "libgio-2.0.so.0", "libpango-1.0.so.0", "libpangocairo-1.0.so.0",
    "libcairo.so.2", "libcairo-gobject.so.2", "libgdk_pixbuf-2.0.so.0",
    "libatk-1.0.so.0", "libharfbuzz.so.0", "libepoxy.so.0", "libfontconfig.so.1",
    # libsecret
    "libsecret-1.so.0",
    # screen sharing in calls
    "libX11.so.6", "libXcomposite.so.1", "libXdamage.so.1", "libXext.so.6",
    "libXfixes.so.3", "libXrandr.so.2", "libgbm.so.1", "libdrm.so.2",
}  # fmt: skip

# Libraries the app starts without, and what they may need on top.
OPTIONAL = {
    # Video thumbnails, with FFmpeg 8: see linux/runner/video_thumbnails.cc.
    "libfc_native_video_thumbnail_plugin.so": {
        "libavformat.so.62", "libavcodec.so.62", "libavutil.so.60",
        "libswscale.so.9",
    },
    # Only Android calls into Java; nothing loads this on Linux.
    "libdartjni.so": {"libjvm.so"},
}  # fmt: skip

LIB = "lib"


class Elf:
    """The dynamic section of a 64-bit little-endian ELF file."""

    def __init__(self, data):
        self.needed = []
        self.runpath = []
        (phoff,) = struct.unpack_from("<Q", data, 32)
        phentsize, phnum = struct.unpack_from("<HH", data, 54)
        loads, dynamic = [], None
        for i in range(phnum):
            kind, _, offset, vaddr, _, size = struct.unpack_from(
                "<IIQQQQ", data, phoff + i * phentsize
            )
            if kind == 1:
                loads.append((vaddr, offset, size))
            elif kind == 2:
                dynamic = (offset, size)
        if dynamic is None:
            return
        tags = []
        for at in range(dynamic[0], dynamic[0] + dynamic[1], 16):
            tag, value = struct.unpack_from("<qQ", data, at)
            if tag == 0:
                break
            tags.append((tag, value))
        table = next((value for tag, value in tags if tag == 5), None)
        if table is None:
            return
        strings = next(
            table - vaddr + offset
            for vaddr, offset, size in loads
            if vaddr <= table < vaddr + size
        )

        def text(value):
            start = strings + value
            return data[start : data.index(b"\0", start)].decode()

        self.needed = [text(v) for tag, v in tags if tag == 1]
        # DT_RPATH (15) and DT_RUNPATH (29).
        self.runpath = [
            part for tag, v in tags if tag in (15, 29) for part in text(v).split(":")
        ]


def is_elf(data):
    return data[:6] == b"\x7fELF\x02\x01"


def problems(path):
    """What is wrong with the tarball at [path], one line each."""
    found = []
    names, links, elves = set(), {}, {}
    with tarfile.open(path) as tar:
        for member in tar:
            name = posixpath.normpath(member.name)
            names.add(name)
            if member.issym():
                links[name] = member.linkname
            elif member.isfile():
                file = tar.extractfile(member)
                head = file.read(6)
                if is_elf(head):
                    elves[name] = (Elf(head + file.read()), member.mode)

    def resolve(name):
        for _ in range(10):
            if name not in links:
                return name if name in names else None
            name = posixpath.normpath(
                posixpath.join(posixpath.dirname(name), links[name])
            )
        return None

    for name, target in sorted(links.items()):
        if resolve(name) is None:
            found.append(f"{name} is a symlink to {target}, which is not in the archive")

    programs = [n for n, (_, mode) in elves.items() if "/" not in n and mode & 0o100]
    if len(programs) != 1:
        found.append(f"expected one program at the top level, found {sorted(programs)}")

    for name, (elf, _) in sorted(elves.items()):
        folder = posixpath.dirname(name)
        searched = set()
        for entry in elf.runpath:
            if entry.startswith("$ORIGIN"):
                rest = entry[len("$ORIGIN") :].lstrip("/")
                searched.add(posixpath.normpath(posixpath.join(folder, rest)))
            elif posixpath.basename(name) != "libdartjni.so":
                found.append(f"{name} looks for libraries in {entry or 'an empty path'}")
        allowed = SYSTEM | OPTIONAL.get(posixpath.basename(name), set())
        for library in elf.needed:
            bundled = f"{LIB}/{library}"
            if resolve(bundled) is not None:
                if LIB not in searched:
                    found.append(f"{name} needs {library} and does not look in {LIB}/")
                if library in OPTIONAL:
                    found.append(f"{name} needs {library}, which should be optional")
            elif library not in allowed:
                found.append(
                    f"{name} needs {library}, which is neither in {LIB}/ "
                    "nor a listed system library"
                )
    return found


def main(argv):
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    found = problems(argv[1])
    for line in found:
        print(f"linux_bundle: {line}", file=sys.stderr)
    if found:
        return 1
    print(f"linux_bundle: {posixpath.basename(argv[1])} brings what it needs")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
