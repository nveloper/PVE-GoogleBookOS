#!/bin/sh
# VM screen timeout (usb/hook.sh GBOS_VM_SCREEN_START / gbos_vm_screen): only in VMs, opt-out, once per /data.
set -eu
HOOK=$(cd "$(dirname "$0")/.." && pwd)/usb/hook.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/vm-screen.XXXXXX"); trap 'rm -rf "$T"' EXIT
sed -n '/^GBOS_VM_SCREEN_START=$/,/^fi$/p' "$HOOK" > "$T/d.sh"; [ -s "$T/d.sh" ]
echo 'flags : fpu hypervisor avx2' > "$T/vm"; echo 'flags : fpu avx2' > "$T/real"
d() { ( log() { :; }; CPUINFO=$T/$1; VM_SCREEN_OFF=$2; . "$T/d.sh"; [ -n "$GBOS_VM_SCREEN_START" ] && echo on || echo off ); }
[ "$(d vm 0)" = on ]; [ "$(d vm 1)" = off ]; [ "$(d real 0)" = off ]
CMD=$(sed -n 's#^service gbos_vm_screen /system/bin/sh -c "\(.*\)"$#\1#p' "$HOOK" | sed "s#/data/local/tmp#$T#g"); [ -n "$CMD" ]
case $CMD in *'$'*) echo 'FAIL: $ in an .rc command'; exit 1;; esac
run() { ( sleep() { :; }; settings() { echo "$*" >> "$T/calls"; }; eval "$CMD" ); }
run; run
[ "$(grep -c 'screen_off_timeout 2147483647' "$T/calls")" = 2 ]
[ "$(grep -c '^    disabled' "$HOOK")" -gt 0 ]; grep -q '^\$GBOS_VM_SCREEN_START$' "$HOOK"
echo VM_SCREEN_TEST_PASS
