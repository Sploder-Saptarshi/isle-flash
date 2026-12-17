#!/usr/bin/env bash
# Build the Flash version of the game.
#
#   game C++17 --clang--> wasm --wasm2c--> C --CrossBridge--> SWC --mxmlc--> SWF
#
# Usage: scripts/flash/build.sh [wasm|c|swc|swf|release|all]   (default: all)
#
#   CHECKS=1  keep memory bounds checks (slower, traps instead of corrupting)
#   JOBS=n    parallel CrossBridge compiles (default 4; each needs ~1 GB)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS="$ROOT/.tools"
BUILD="$ROOT/build/flash"
OUT="$BUILD/out"
SDK="$TOOLS/crossbridge-linux/sdk"
JAVA8="${JAVA8_HOME:-/usr/lib/jvm/java-8-openjdk}"
JOBS="${JOBS:-4}"
CHECKS="${CHECKS:-0}"

die() { echo "build: $*" >&2; exit 1; }
[[ -x "$SDK/usr/bin/gcc" && -d "$TOOLS/sdl3" ]] || die "toolchain missing, run: make bootstrap"
[[ -x "$JAVA8/bin/java" ]] || die "Java 8 not found at $JAVA8 (set JAVA8_HOME)"

# CrossBridge ships its own old cmake and binutils, so it only goes on PATH for
# the steps that need it.
use_crossbridge() {
	export PATH="$JAVA8/bin:$SDK/usr/bin:$PATH" FLASCC="$SDK" JAVA_HOME="$JAVA8"
}

build_wasm() {
	cmake -S "$ROOT" -B "$BUILD/wasm" \
		-DCMAKE_TOOLCHAIN_FILE="$TOOLS/wasi-sdk/share/cmake/wasi-sdk-p1.cmake" \
		-DWASI_SDK_PREFIX="$TOOLS/wasi-sdk" \
		-DCMAKE_BUILD_TYPE=Release \
		-DISLE_EXTENSIONS=OFF -DISLE_BUILD_CONFIG=OFF -DBUILD_SHARED_LIBS=OFF \
		-DISLE_RENDERER_SDLGPU=OFF -DCMAKE_DISABLE_FIND_PACKAGE_OpenGL=ON \
		-DSDL_UNIX_CONSOLE_BUILD=ON \
		-DFETCHCONTENT_SOURCE_DIR_SDL3="$TOOLS/sdl3" >"$BUILD/cmake.log" 2>&1 ||
		{ cat "$BUILD/cmake.log"; die "cmake failed"; }
	cmake --build "$BUILD/wasm" -j"$(nproc)"
}

translate() {
	local tmp="$BUILD/c.new" f
	rm -rf "$tmp"
	mkdir -p "$tmp" "$BUILD/c"
	"$TOOLS/wabt/bin/wasm2c" "$BUILD/wasm/isle" -n isle --num-outputs=64 -o "$tmp/isle.c"

	# GCC 4.2 rejects a const pointer variable as a static initializer, so use
	# the array form wasm2c already has for other compilers.
	sed -i 's/^#if defined(__GNUC__) || defined(__clang__)\n#define FUNC_TYPE/&/;
		/^#define FUNC_TYPE_DECL_EXTERN_T(x) extern const char\* const x$/,/^#define FUNC_TYPE_T(x) static const char\* const x$/c\
#define FUNC_TYPE_DECL_EXTERN_T(x) extern const char x[]\
#define FUNC_TYPE_EXTERN_T(x) const char x[]\
#define FUNC_TYPE_T(x) static const char x[]' "$tmp"/*.[ch]
	# CrossBridge calls out for floorf and ceilf and its memset is slow. The
	# rasterizer and the frame clears lean on all three.
	sed -i '/^static float wasm_floorf(float x) {$/,/^}$/c\
static inline float wasm_floorf(float x) {\
  float t;\
  if (!(x > -8388608.f \&\& x < 8388608.f)) return x;\
  t = (float)(int)x;\
  return t > x ? t - 1.f : t;\
}
		/^static float wasm_ceilf(float x) {$/,/^}$/c\
static inline float wasm_ceilf(float x) {\
  float t;\
  if (!(x > -8388608.f \&\& x < 8388608.f)) return x;\
  t = (float)(int)x;\
  return t < x ? t + 1.f : t;\
}
		s/^  memset(MEM_ADDR(mem, d, n), val, n);$/  extern void flash_fill(void*, int, unsigned);\n  flash_fill(MEM_ADDR(mem, d, n), val, n);/' "$tmp"/isle-impl.h

	if [[ $CHECKS != 1 ]]; then
		# Float to int conversions: AVM2 does not need the range checks, which
		# cost several branches each in the rasterizer.
		sed -i '/^#define TRUNC_S(ut, st, ft, min, minop, max, x) *\\$/,/(ut)(st)(x))$/c\
#define TRUNC_S(ut, st, ft, min, minop, max, x) ((ut)(st)(x))
			/^#define TRUNC_U(ut, ft, max, x) *\\$/,/(ut)(x))$/c\
#define TRUNC_U(ut, ft, max, x) ((ut)(x))
			/^#define TRUNC_SAT_S(ut, st, ft, min, smin, minop, max, smax, x) *\\$/,/(ut)(st)(x))$/c\
#define TRUNC_SAT_S(ut, st, ft, min, smin, minop, max, smax, x) ((ut)(st)(x))
			/^#define TRUNC_SAT_U(ut, ft, max, smax, x) *\\$/,/(ut)(x))$/c\
#define TRUNC_SAT_U(ut, ft, max, smax, x) ((ut)(x))' "$tmp"/isle-impl.h
		sed -i 's/^#define MEMCHECK_DEFAULT32(mem, local_memory_size, a, t) *\\$/#define MEMCHECK_DEFAULT32(mem, local_memory_size, a, t) do {} while (0)\n#define UNUSED_MEMCHECK_(mem, local_memory_size, a, t) \\/' "$tmp"/*.[ch]
	fi

	# wasm2c's runtime header, minus the check that demands a signal handler.
	sed '/^#if WASM_RT_STACK_EXHAUSTION_HANDLER && !WASM_RT_INSTALL_SIGNAL_HANDLER$/,/^#endif$/d' \
		"$TOOLS/wabt/include/wasm-rt.h" >"$tmp/wasm-rt.h"

	# Only replace files that changed, so unchanged objects are reused.
	for f in "$tmp"/*; do
		cmp -s "$f" "$BUILD/c/${f##*/}" || cp "$f" "$BUILD/c/"
	done
	rm -rf "$tmp"
}

CFLAGS=(-std=gnu99 -O2 -fno-strict-aliasing -w
	-DWASM_RT_STACK_DEPTH_COUNT=0 -DWASM_RT_STACK_EXHAUSTION_HANDLER=1
	-DWASM_RT_INSTALL_SIGNAL_HANDLER=0 -DWASM_RT_SKIP_SIGNAL_RECOVERY=1
	-DWASM_RT_USE_MMAP=0 -DWASM_RT_MEMCHECK_GUARD_PAGES=0
	-DWASM_RT_MEMCHECK_BOUNDS_CHECK=1)

build_swc() {
	local obj="$BUILD/obj" src o
	local -a todo=()
	use_crossbridge
	mkdir -p "$obj"
	for src in "$BUILD"/c/*.c "$ROOT"/flash/runtime/*.c; do
		o="$obj/$(basename "${src%.c}").o"
		if [[ ! -f $o || $src -nt $o || $BUILD/c/isle.h -nt $o || $BUILD/c/isle-impl.h -nt $o ]]; then
			todo+=("$src")
		fi
	done
	echo "compiling ${#todo[@]} C files with CrossBridge (this is the slow step)"
	if ((${#todo[@]})); then
		printf '%s\n' "${todo[@]}" | xargs -P "$JOBS" -I{} bash -c '
			src=$1; obj=$2; shift 2
			o=$obj/$(basename "${src%.c}").o
			gcc "$@" -c "$src" -o "$o" 2>"$o.log" || { rm -f "$o"; echo "failed: $src"; grep -v warning "$o.log" | head; exit 255; }
		' _ {} "$obj" "${CFLAGS[@]}" -I"$BUILD/c" -I"$ROOT/flash/runtime"
	fi
	echo "linking isle.swc"
	gcc -emit-swc=isle -o "$BUILD/isle.swc" "$obj"/*.o
}

compile_swf() {
	local output="$1" main="$2"
	shift 2
	use_crossbridge
	mkdir -p "$(dirname "$output")"
	"$TOOLS/flex-sdk/bin/mxmlc" "$@" \
		-target-player=11.1 -swf-version=19 \
		-library-path+="$BUILD/isle.swc" \
		-static-link-runtime-shared-libraries=true \
		-omit-trace-statements=false \
		-default-script-limits 1000 60 \
		-output "$output" \
		"$main"
}

build_swf() {
	compile_swf "$OUT/isle.swf" "$ROOT/flash/host/Main.as"
}

# One SWF holding the game files too, from what gamedata.sh imported.
build_release() {
	local gen="$BUILD/release/gen"
	[[ -f $OUT/gamedata.txt ]] || die "no game files, run: make flash GAMEDATA=/path/to/your/LEGO/Island"
	rm -rf "$gen"
	python3 "$ROOT/scripts/flash/bake.py" stubs "$OUT" "$gen"
	compile_swf "$gen/stub.swf" "$gen/Release.as" -source-path+="$ROOT/flash/host"
	python3 "$ROOT/scripts/flash/bake.py" fill "$OUT" "$gen/stub.swf" "$BUILD/release/isle.swf"
}

mkdir -p "$BUILD"
case "${1:-all}" in
	wasm) build_wasm ;;
	c) translate ;;
	swc) build_swc ;;
	swf) build_swf ;;
	release) build_release ;;
	all) build_wasm; translate; build_swc; build_swf ;;
	*) die "unknown step $1" ;;
esac
