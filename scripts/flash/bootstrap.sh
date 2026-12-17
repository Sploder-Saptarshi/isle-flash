#!/usr/bin/env bash
# Fetch the pinned toolchain into .tools/ (gitignored). Safe to run again.
#
# SEED=dir copies CrossBridge, Flex and the Flash projector from an existing
# .tools directory instead of downloading them (default: ../sm64-flash/.tools).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS="$ROOT/.tools"
SEED="${SEED:-$ROOT/../sm64-flash/.tools}"
DL="$TOOLS/dl"
die() { echo "bootstrap: $*" >&2; exit 1; }

# url sha256 file
fetch() {
	[[ -f $DL/$3 ]] || { echo "downloading $3"; curl -fL --retry 3 -o "$DL/$3.part" "$1" && mv "$DL/$3.part" "$DL/$3"; }
	echo "$2  $DL/$3" | sha256sum -c --quiet - || die "bad checksum for $3, delete it and retry"
}

seed() { [[ -e $SEED/$1 ]] && echo "copying $1 from $SEED" && mkdir -p "$(dirname "$TOOLS/$1")" && cp -a "$SEED/$1" "$TOOLS/$1"; }

for cmd in curl git cmake unzip wine; do
	command -v "$cmd" >/dev/null || die "please install $cmd"
done
[[ -x ${JAVA8_HOME:-/usr/lib/jvm/java-8-openjdk}/bin/java ]] || die "please install OpenJDK 8 (or set JAVA8_HOME)"
mkdir -p "$DL"

if [[ ! -d $TOOLS/wasi-sdk ]]; then
	fetch https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-35/wasi-sdk-35.0-x86_64-linux.tar.gz \
		92848e3c1e3ba924d88489232ab916af7e7ff143ae9dd5f0e437ee0ba4e88d72 wasi-sdk.tar.gz
	mkdir "$TOOLS/wasi-sdk"
	tar -xzf "$DL/wasi-sdk.tar.gz" -C "$TOOLS/wasi-sdk" --strip-components=1
fi

if [[ ! -d $TOOLS/wabt ]]; then
	fetch https://github.com/WebAssembly/wabt/releases/download/1.0.42/wabt-1.0.42-linux-x64.tar.gz \
		84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131 wabt.tar.gz
	mkdir "$TOOLS/wabt"
	tar -xzf "$DL/wabt.tar.gz" -C "$TOOLS/wabt" --strip-components=1
fi

if [[ ! -x $TOOLS/crossbridge-linux/sdk/usr/bin/gcc ]] && ! seed crossbridge-linux; then
	command -v docker >/dev/null || die "docker is needed to fetch CrossBridge"
	image=ghcr.io/33tu/crossbridge:15.0.0.3-light@sha256:486ae832869e84cc25be62d3332ffffde64a8d42cd415f0a3346dddc5c98d84c
	id=$(docker create "$image" true)
	mkdir -p "$TOOLS/crossbridge-linux"
	docker cp "$id:/opt/crossbridge/sdk" "$TOOLS/crossbridge-linux/sdk"
	docker rm "$id" >/dev/null
fi

if [[ ! -x $TOOLS/flex-sdk/bin/mxmlc ]] && ! seed flex-sdk; then
	fetch https://download.macromedia.com/pub/flex/sdk/flex_sdk_4.6.zip \
		622b63f29de44600ff8d4231174a70fcb3085812c0e146a42e91877ca8b46798 flex.zip
	unzip -q "$DL/flex.zip" -d "$TOOLS/flex-sdk"
	chmod +x "$TOOLS"/flex-sdk/bin/*
fi

# name sha256
player() {
	if [[ ! -f $TOOLS/flash-win/$1 ]] && ! seed "flash-win/$1"; then
		fetch "https://fpdownload.macromedia.com/pub/flashplayer/updaters/32/$1" "$2" "$1"
		mkdir -p "$TOOLS/flash-win"
		cp "$DL/$1" "$TOOLS/flash-win/$1"
	fi
}
player flashplayer_32_sa.exe a4b333ac1da12026989549015303d82231982838bccfb544ba5fd188746066f0
player flashplayer_32_sa_debug.exe 9d51df0c26e9ec4717a3da2e184cde831ca139d49e4a7c2f9e26028f8c4dfa52

# Only the headless tests need Xvfb.
if [[ ! -x $TOOLS/xvfb/usr/bin/Xvfb ]] && ! seed xvfb; then
	echo "note: no Xvfb found; headless tests will use a system Xvfb if you install one"
fi

if [[ ! -d $TOOLS/sdl3 ]]; then
	git clone -q --depth 1 --branch release-3.4.22 https://github.com/libsdl-org/SDL.git "$TOOLS/sdl3.part"
	git -C "$TOOLS/sdl3.part" apply "$ROOT/flash/patches/sdl3.patch"
	mv "$TOOLS/sdl3.part" "$TOOLS/sdl3"
fi

echo "toolchain ready"
