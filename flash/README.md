# LEGO Island for Flash Player

An experimental build of this port as a SWF for Flash Player 32.

## Quick start

You need your own copy of the game (CD, disc image or install folder), and
`cmake`, `git`, `curl`, `unzip`, `wine` and OpenJDK 8 on an x86-64 Linux host.

```sh
make bootstrap                              # fetch the pinned toolchain into .tools/
make flash GAMEDATA=/path/to/disc-or-folder # build and import your game files
make flash-run                              # play (release projector under Wine)
```

The result is in `build/flash/out/`: `isle.swf`, `gamedata.txt` and `gamedata/`.
Keep the three together. Saved games are stored in a Flash shared object.

`make flash-test` runs the same SWF on a private X server and writes a
screenshot; it needs `Xvfb`.

## Single-file build

`make flash-release` writes `build/flash/release/isle.swf` with your imported
game files inside (about 420 MB). It runs from any folder with no other files.
It contains your copy of the game, so do not share or commit it.

## How it works

The game is C++17 and the only C++ compiler that targets the Flash VM
(CrossBridge) is GCC 4.2, so the game is translated on the way:

1. `wasi-sdk` clang compiles the game, SDL3 and miniaudio to WebAssembly.
2. `wasm2c` turns the WebAssembly back into plain C.
3. CrossBridge compiles that C to an SWC.
4. `mxmlc` links the SWC with the AS3 host.

| Path | Contents |
| --- | --- |
| `flash/src/` | Entry points added to the game (WebAssembly side) |
| `flash/runtime/` | wasm2c runtime, WASI calls and SWC exports (C side) |
| `flash/host/` | AS3 host: loading, video, audio, input, saves |
| `flash/patches/` | SDL3 changes for WASI |
| `scripts/flash/` | Build, import and run scripts |

Build one step at a time with `scripts/flash/build.sh wasm|c|swc|swf`.
`CHECKS=1` keeps the memory bounds checks, which makes crashes easier to read
but the game slower (delete `build/flash/obj` when changing it).

## Limitations

- Software rendering only. An empty scene runs at about 51 fps in the release
  projector; performance in the 3D world has not been measured yet.
- No multiplayer, extensions or the configuration app.
