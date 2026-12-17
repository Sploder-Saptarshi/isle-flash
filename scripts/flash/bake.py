#!/usr/bin/env python3
"""Bake the game files into the SWF.

mxmlc runs out of memory embedding half a gigabyte, so it compiles a small
placeholder for each file and the placeholders are swapped for the files here.

  bake.py stubs OUT GEN        write Release.as and the placeholders into GEN
  bake.py fill OUT STUB SWF    swap the files into the compiled STUB
"""
import struct
import sys
import zlib
from pathlib import Path

MARK = b"@@ISLE-FILE:"
END_TAG = 0
BINARY_TAG = 87


def listing(out):
    lines = (out / "gamedata.txt").read_text().splitlines()
    return [line.split("\t", 1) for line in lines if "\t" in line]


def stubs(out, gen):
    gen.mkdir(parents=True)
    embeds = []
    entries = []
    for i, (size, path) in enumerate(listing(out)):
        (gen / f"file{i}.bin").write_bytes(MARK + str(i).encode())
        embeds.append(
            f'\t\t[Embed(source="file{i}.bin", mimeType="application/octet-stream")]\n'
            f"\t\tprivate static const F{i}:Class;\n"
        )
        entries.append(f'\t\t\t\t{{path: "{path}", size: {size}, data: F{i}}}')
    (gen / "Release.as").write_text(
        "package {\n"
        '\t[SWF(width="640", height="480", frameRate="60", backgroundColor="#000000")]\n'
        "\tpublic class Release extends Main {\n"
        + "".join(embeds)
        + "\n\t\toverride protected function bakedFiles():Array {\n"
        "\t\t\treturn [\n" + ",\n".join(entries) + "\n\t\t\t];\n"
        "\t\t}\n\t}\n}\n"
    )


def tags(body):
    # The movie header is a RECT (5 bits of field width, then four fields),
    # the frame rate and the frame count.
    at = (5 + 4 * (body[0] >> 3) + 7) // 8 + 4
    yield None, body[:at]
    while at < len(body):
        start = at
        head = struct.unpack_from("<H", body, at)[0]
        code, size = head >> 6, head & 63
        at += 2
        if size == 63:
            size = struct.unpack_from("<I", body, at)[0]
            at += 4
        yield code, body[start : at + size] if code != BINARY_TAG else body[at : at + size]
        at += size
        if code == END_TAG:
            return


def fill(out, stub, swf):
    files = listing(out)
    raw = stub.read_bytes()
    assert raw[:3] == b"CWS", "expected a zlib compressed SWF"
    body = zlib.decompress(raw[8:])
    packer = zlib.compressobj(6)
    length = 8
    filled = set()
    swf.parent.mkdir(parents=True, exist_ok=True)
    with swf.open("wb") as f:
        f.write(raw[:8])

        def put(data):
            nonlocal length
            length += len(data)
            f.write(packer.compress(data))

        for code, data in tags(body):
            if code != BINARY_TAG:
                put(data)
                continue
            # Character id and a reserved word come before the data.
            if data[6:].startswith(MARK):
                i = int(data[6 + len(MARK) :])
                content = (out / "gamedata" / files[i][1]).read_bytes()
                assert len(content) == int(files[i][0]), f"{files[i][1]} changed size"
                data = data[:6] + content
                filled.add(i)
            put(struct.pack("<HI", BINARY_TAG << 6 | 63, len(data)))
            put(data)
        f.write(packer.flush())
        f.seek(4)
        f.write(struct.pack("<I", length))
    assert len(filled) == len(files), f"only {len(filled)} of {len(files)} files baked"
    print(f"baked {len(files)} files into {swf} ({swf.stat().st_size >> 20} MB)")


if __name__ == "__main__":
    command, *paths = sys.argv[1:]
    {"stubs": stubs, "fill": fill}[command](*map(Path, paths))
