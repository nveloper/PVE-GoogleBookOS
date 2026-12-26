#!/bin/sh
# Test of usb/surface/iptsd-run.sh against a fake /sys, fake /dev and fake iptsd binaries (nothing touches the machine):
#   - the Surface touchpad's hidraw node (HID_ID ...045E:00000C9F) is found and iptsd is started on it, another HID device is ignored
#   - the Surface Pro 5 touchscreen (1B96:001F) is started as a touchscreen with its own config, and again after its node went away
#   - a rejecting iptsd-check-device means no start
#   - no such touchpad: gives up (exit 0) after WAIT; without the binaries it exits at once and writes no log
#   - the service in hook.sh is oneshot (the script exits by itself on other laptops, init must not restart it)
# Run: sh tools/test_iptsd_run.sh
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
R=$ROOT/usb/surface/iptsd-run.sh
W=$(mktemp -d "${TMPDIR:-/tmp}/iptsdtest.XXXXXX"); trap 'rm -rf "$W"' EXIT
fail=0; n=0
ok()  { n=$((n+1)); echo "ok   $*"; }
bad() { n=$((n+1)); fail=$((fail+1)); echo "FAIL $*"; }

mkdev() { # mkdev SYS NAME HID_ID HID_NAME
  mkdir -p "$1/class/hidraw/$2/device"
  printf 'HID_ID=%s\nHID_NAME=%s\n' "$3" "$4" > "$1/class/hidraw/$2/device/uevent"
}
mkstick() { # mkstick DIR CHECK_RC : fake gbos dir with stub binaries
  mkdir -p "$1/surface" "$1/logs/boot-1"
  printf '#!/bin/sh\nexit %s\n' "$2" > "$1/surface/iptsd-check-device"
  printf '#!/bin/sh\necho "iptsd on $1" > "%s/ran"\nexit 0\n' "$1" > "$1/surface/iptsd"
  chmod +x "$1/surface/iptsd" "$1/surface/iptsd-check-device"
}
run() { # run GBOSDIR SYSDIR [extra env...]
  g=$1; s=$2; shift 2
  env GBOS_G="$g" GBOS_SYS="$s" GBOS_DEV=/dev GBOS_SLEEP=0 "$@" sh "$R" 1
}

# 1. touchpad present, one other HID device
S=$W/sys1; G=$W/g1
mkdev $S hidraw0 0003:000004F2:0000B6B7 "USB Camera"
mkdev $S hidraw1 0018:0000045E:00000C9F "MSHW0264:00 045E:0C9F"
mkstick $G 0
run $G $S GBOS_ONCE=1; rc=$?
[ $rc = 0 ] && ok "touchpad present: exit 0" || bad "touchpad present: exit $rc"
grep -q 'iptsd on /dev/hidraw1' $G/ran 2>/dev/null && ok "iptsd started on /dev/hidraw1 (not on the camera's hidraw0)" || bad "iptsd not started on hidraw1: $(cat $G/ran 2>&1)"
grep -q 'iptsd exited rc=0' $G/logs/boot-1/iptsd.txt && ok "exit status of iptsd logged correctly" || bad "rc not logged: $(cat $G/logs/boot-1/iptsd.txt)"

# 1b. Surface Pro 5 touchscreen (HID_ID with the IPTS driver's IDs, lower case too), with its own config and type
S=$W/sys1b; G=$W/g1b
mkdev $S hidraw0 0003:0000045E:000009C0 "Microsoft Surface Type Cover"
mkdev $S hidraw1 0044:00001b96:0000001f "IPTS 1B96:001F"
mkstick $G 0
printf '#!/bin/sh\necho "$*" > "%s/check"\nexit 0\n' "$G" > "$G/surface/iptsd-check-device"
printf '#!/bin/sh\necho "iptsd on $1 with $IPTSD_CONFIG_FILE" > "%s/ran"\n' "$G" > "$G/surface/iptsd"
run $G $S GBOS_ONCE=1; rc=$?
[ $rc = 0 ] && grep -qx "iptsd on /dev/hidraw1 with $G/surface/iptsd-surface-pro-5.conf" $G/ran 2>/dev/null && ok "Surface Pro 5: iptsd on the touchscreen with its own config (not on the Type Cover)" || bad "Surface Pro 5: rc=$rc ran=$(cat $G/ran 2>&1)"
grep -q -- '--type touchscreen /dev/hidraw1' $G/check 2>/dev/null && ok "Surface Pro 5: checked as a touchscreen" || bad "Surface Pro 5 type: $(cat $G/check 2>&1)"
C=$ROOT/usb/surface/iptsd-surface-pro-5.conf
[ -s "$C" ] && grep -q '^InvertX = true' "$C" && grep -q '^Width = 25.98' "$C" && ok "Surface Pro 5 config shipped" || bad "no $C"

# 1c. suspend: the node disappears, iptsd ends; when it is back iptsd starts again (without GBOS_ONCE)
S=$W/sys1c; G=$W/g1c
mkdev $S hidraw3 0044:00001B96:0000001F "IPTS 1B96:001F"
mkstick $G 0
printf '#!/bin/sh\necho run >> "%s/runs"; mv "%s/class/hidraw/hidraw3" "%s/away"\nexit 1\n' "$G" "$S" "$S" > "$G/surface/iptsd"
env GBOS_G="$G" GBOS_SYS="$S" GBOS_DEV=/dev GBOS_SLEEP=1 sh "$R" 1 > /dev/null 2>&1 & pid=$!   # not run(): $! has to be the script itself
i=0; while [ ! -d $S/away ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
sleep 0.3; mkdir -p $S/class/hidraw; mv $S/away $S/class/hidraw/hidraw4
i=0; while [ "$(wc -l < $G/runs 2>/dev/null || echo 0)" -lt 2 ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
kill $pid 2>/dev/null; wait $pid 2>/dev/null
[ "$(wc -l < $G/runs)" -ge 2 ] && grep -q 'running iptsd on /dev/hidraw4' $G/logs/boot-1/iptsd.txt && ok "after suspend: iptsd restarted on the new node" || bad "not restarted: $(cat $G/logs/boot-1/iptsd.txt)"

# 2. check-device rejects the node
S=$W/sys1; G=$W/g2; mkstick $G 1
run $G $S GBOS_ONCE=1; rc=$?
[ $rc = 1 ] && [ ! -e $G/ran ] && ok "rejected by iptsd-check-device: iptsd not started" || bad "rejected case: rc=$rc ran=$(cat $G/ran 2>&1)"

# 3. no such touchpad on this machine
S=$W/sys3; mkdev $S hidraw0 0003:000004F2:0000B6B7 "USB Camera"
G=$W/g3; mkstick $G 0
run $G $S GBOS_WAIT=0; rc=$?
[ $rc = 0 ] && grep -q 'giving up' $G/logs/boot-1/iptsd.txt && [ ! -e $G/ran ] && ok "other laptop: gives up with exit 0, iptsd never started" || bad "other laptop: rc=$rc"

# 4. binaries missing
G=$W/g4; mkdir -p $G/logs/boot-1
run $G $S GBOS_WAIT=0; rc=$?
[ $rc = 0 ] && [ ! -e $G/logs/boot-1/iptsd.txt ] && ok "no surface/iptsd on the stick: exit 0, no log" || bad "no binaries: rc=$rc"

# 5. hook.sh / syntax
H=$ROOT/usb/hook.sh
awk '/^service gbos_iptsd /{f=1} f&&/oneshot/{print "yes"; exit} f&&/^$/{exit}' "$H" | grep -q yes && ok "hook: gbos_iptsd is oneshot" || bad "hook: gbos_iptsd service not oneshot"
grep -qF 'start gbos_iptsd' "$H" && ok "hook: gbos_iptsd is started" || bad "hook: gbos_iptsd never started"
sh -n "$R" && sh -n "$H" && ok "sh -n iptsd-run.sh hook.sh" || bad "syntax"

echo "$n checks, $fail failed"
[ $fail = 0 ] && echo IPTSD_RUN_TEST_PASS
exit $fail
