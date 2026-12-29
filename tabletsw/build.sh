#!/bin/sh
# Build usb/surface/tablet-switch with the Android NDK (bionic libc only). NDK=path overrides the default SDK location.
set -e
cd "$(dirname "$0")"
NDK=${NDK:-$(ls -d "$HOME"/Library/Android/sdk/ndk/* "$HOME"/Android/Sdk/ndk/* 2>/dev/null | sort | tail -1)}
CC=$(ls "$NDK"/toolchains/llvm/prebuilt/*/bin/clang | head -1)
"$CC" --target=x86_64-linux-android30 -O2 -fPIE -pie -Wall -Wextra -Werror -s -o "${1:-../usb/surface/tablet-switch}" tablet-switch.c
