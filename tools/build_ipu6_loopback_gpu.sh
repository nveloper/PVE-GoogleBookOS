#!/bin/sh
# Android-native (bionic) build of the camera bridge with the Vulkan compute path (-DIPU6_GPU):
# usb/installer/bin/vulkan/ipu6-loopback. The static glibc build (tools/build_ipu6_loopback.sh)
# stays as the CPU fallback; the launcher picks this one only when `--probe-gpu` succeeds.
#   sh tools/build_ipu6_loopback_gpu.sh [BUILD...]     (all builds without an argument)
# Needs the Android NDK (r27: ANDROID_NDK, default ~/Android/Sdk/ndk/27.3.13750724).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
NDK=${ANDROID_NDK:-$HOME/Android/Sdk/ndk/27.3.13750724}
BIN=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin
API=30
cd "$ROOT"	# relative source path: no local paths in the binary
# The builds of tools/build_ipu6_loopback.sh (see there), each in the vulkan/ directory next to its CPU build.
[ $# -gt 0 ] || set -- default 1280x720 640x480 1920x1440 ipu3
for build in "$@"; do
	out=$ROOT/usb/installer/bin/$build/vulkan/ipu6-loopback
	case "$build" in
		default) out=$ROOT/usb/installer/bin/vulkan/ipu6-loopback; size= ;;
		1280x720|640x480|1920x1440) size="-DOUT_WIDTH=${build%x*} -DOUT_HEIGHT=${build#*x}" ;;
		ipu3) size="-DOUT_WIDTH=1280 -DOUT_HEIGHT=720" ;;
		*) echo "unknown build: $build" >&2; exit 1 ;;
	esac
	mkdir -p "$(dirname "$out")"
	# shellcheck disable=SC2086
	"$BIN/x86_64-linux-android$API-clang" -O2 -pthread -Wall -Wextra -Werror -DIPU6_GPU $size \
		-ffile-prefix-map="$ROOT/=" -ffile-prefix-map="$NDK/=ndk/" \
		-o "$out" kernel/ipu6-loopback.c -lm -ldl
	"$BIN/llvm-strip" "$out"
	if strings -n 6 "$out" | grep -q -e "$HOME" -e /home/; then
		echo "$out embeds a local path" >&2
		exit 1
	fi
	file "$out"
done
