#!/bin/sh
# Test of the camera bridge's IPU3 side (kernel/ipu3-input.c and the Surface Pro 5 sensors in kernel/ipu6-loopback.c), once plain and
# once with the address and undefined-behaviour sanitizers. Run: sh tools/test_ipu3_input.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$ROOT"
build() { gcc "$@" -Wall -Wextra -Werror -pthread -DOUT_WIDTH=1280 -DOUT_HEIGHT=720 tools/test_ipu3_input.c -lm; }
build -O2 -o "$W/plain"
build -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -o "$W/sanitized"
"$W/plain" && "$W/sanitized"
echo IPU3_INPUT_SH_TEST_PASS
