#!/usr/bin/env python3
"""strip_loadcmd.py <macho> <dylib-basename> [more names...]

Remove LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB commands whose dylib basename
matches one of the given names from a thin 64-bit Mach-O. Shrinks the load
command area into the header padding (load commands always sit before the
first section content, so no content relocation is needed).

Used to turn a YouMod-injected base IPA into a clean injection base so that
re-injecting YouMod does not create duplicate load commands (iOS dyld aborts
on those: "duplicate linked dylib").

Parser logic mirrors tools/machohdr.py (same project, GPLv3).
"""

import os
import struct
import sys
from pathlib import Path

HDR = 32
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
DYLIB_CMDS = (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB)


def command_type(command):
    return struct.unpack_from("<I", command, 0)[0]


def parse(data):
    if len(data) < HDR:
        sys.exit("Invalid Mach-O header")

    magic, _, _, _, ncmds, sizeofcmds, _, _ = \
        struct.unpack_from("<IiiIIIII", data, 0)

    if magic != 0xFEEDFACF:
        sys.exit("Thin 64-bit Mach-O expected")

    end = HDR + sizeofcmds

    if end > len(data):
        sys.exit("Invalid Mach-O load command size")

    commands = []
    offset = HDR

    for _ in range(ncmds):
        if offset + 8 > end:
            sys.exit("Invalid Mach-O load command")

        _, size = struct.unpack_from("<II", data, offset)

        if size < 8 or size % 8 or offset + size > end:
            sys.exit("Invalid load command size")

        commands.append(bytes(data[offset:offset + size]))
        offset += size

    if offset != end:
        sys.exit("Mach-O load command size mismatch")

    return sizeofcmds, commands


def first_content(commands):
    offsets = []

    for command in commands:
        if command_type(command) != LC_SEGMENT_64:
            continue

        nsects = struct.unpack_from("<I", command, 64)[0]

        for i in range(nsects):
            offset = struct.unpack_from("<I", command, 72 + i * 80 + 48)[0]
            if offset:
                offsets.append(offset)

    if not offsets:
        sys.exit("Unable to locate Mach-O content")

    return min(offsets)


def dylib_name(command):
    if len(command) < 24:
        sys.exit("Invalid dylib load command")

    offset = struct.unpack_from("<I", command, 8)[0]

    if offset < 24 or offset >= len(command):
        sys.exit("Invalid dylib name offset")

    return command[offset:].split(b"\0", 1)[0].decode()


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)

    binary = Path(sys.argv[1])
    targets = {os.path.basename(t) for t in sys.argv[2:]}

    data = bytearray(binary.read_bytes())
    _, commands = parse(bytes(data))
    first = first_content(commands)

    kept, removed = [], []
    for command in commands:
        if command_type(command) in DYLIB_CMDS \
                and os.path.basename(dylib_name(command)) in targets:
            removed.append(dylib_name(command))
            continue
        kept.append(command)

    if not removed:
        print("strip_loadcmd: nothing to remove")
        return

    body = b"".join(kept)
    if HDR + len(body) > first:
        sys.exit("Compacted load commands overflow into content")

    data[HDR:first] = body + bytes(first - HDR - len(body))
    struct.pack_into("<II", data, 16, len(kept), len(body))
    binary.write_bytes(data)

    print(f"strip_loadcmd: removed {len(removed)} load command(s): "
          + ", ".join(removed))


if __name__ == "__main__":
    main()
