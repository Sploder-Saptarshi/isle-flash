#!/usr/bin/env bash
# Import your own copy of the game next to the SWF.
#
# Usage: scripts/flash/gamedata.sh <disc image .iso | CD or install folder>
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/flash/out"
die() { echo "gamedata: $*" >&2; exit 1; }

[[ $# == 1 ]] || die "usage: $0 <iso or folder>"
src="$1"
if [[ -f $src ]]; then
	command -v bsdtar >/dev/null || die "bsdtar (libarchive) is needed to read disc images"
	tmp="$ROOT/build/flash/iso"
	rm -rf "$tmp"
	mkdir -p "$tmp"
	bsdtar -xf "$src" -C "$tmp"
	chmod -R u+w "$tmp"
	src="$tmp"
fi
[[ -d $src ]] || die "$src: no such file or folder"

rm -rf "$OUT/gamedata"
mkdir -p "$OUT/gamedata"

# A disc splits the files between /LEGO and /DATA/DISK/LEGO; both are merged
# into one lowercase lego/ tree.
while IFS= read -r -d '' file; do
	lower="/${file,,}"
	[[ $lower == */lego/scripts/*.si || $lower == */lego/data/* ]] || continue
	rel="lego/${lower##*/lego/}"
	mkdir -p "$OUT/gamedata/$(dirname "$rel")"
	cp -f "$src/$file" "$OUT/gamedata/$rel"
done < <(cd "$src" && find . -type f -printf '%P\0')

missing=0
while IFS= read -r need; do
	[[ -f $OUT/gamedata/${need,,} ]] || { echo "missing: $need" >&2; missing=$((missing + 1)); }
done < <(grep -o '"/LEGO/[^"]*"' "$ROOT/ISLE/islefiles.cpp" | tr -d '"' | sed 's|^/||; /testinf/d')
rm -rf "$ROOT/build/flash/iso"
((missing == 0)) || die "$missing game files not found in $1"

(cd "$OUT/gamedata" && find . -type f -printf '%s\t%P\n' | sort -k2) >"$OUT/gamedata.txt"
echo "imported $(wc -l <"$OUT/gamedata.txt") files into $OUT/gamedata"
