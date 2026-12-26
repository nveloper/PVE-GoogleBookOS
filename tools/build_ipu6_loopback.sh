#!/bin/sh
# Static CPU builds of the camera bridge (kernel/ipu6-loopback.c), one per output size, in usb/installer/bin/.
#
#   sh tools/build_ipu6_loopback.sh [BUILD...]
#
#   default     1920x1080 (usb/installer/bin/ipu6-loopback)
#   1280x720    the CAMERA_SIZE builds (installer/bin/<size>/)
#   640x480
#   1920x1440   the libcamera rear's 4:3 build (CAMERA_LIBCAMERA=1)
#   ipu3        Surface Pro 5, 1280x720 (installer/bin/ipu3/)
#
# No argument: all of them.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
[ $# -gt 0 ] || set -- default 1280x720 640x480 1920x1440 ipu3
for build in "$@"; do
	dir=usb/installer/bin/$build
	case "$build" in
		default) dir=usb/installer/bin; size= ;;
		1280x720|640x480|1920x1440) size="-DOUT_WIDTH=${build%x*} -DOUT_HEIGHT=${build#*x}" ;;
		ipu3) size="-DOUT_WIDTH=1280 -DOUT_HEIGHT=720" ;;
		*) echo "unknown build: $build" >&2; exit 1 ;;
	esac
	mkdir -p "$ROOT/$dir"
	docker run --rm --network none -v "$ROOT:/repo" -w /repo gbos-kbuild \
		sh -c "gcc -O2 -static -pthread -Wall -Wextra $size -o $dir/ipu6-loopback kernel/ipu6-loopback.c -lm"
	file "$ROOT/$dir/ipu6-loopback"
done
