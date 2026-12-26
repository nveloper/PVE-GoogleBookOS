#!/bin/sh
# Test of gbos_surface_services (usb/hook.sh): which machines start the camera bridge, the Surface sleep guard and the sleep log. A guard on the Surface
# Pro 5 would keep it from ever suspending; the camera bridge on another Surface with an IPU3 would kill cameraserver.
# Run: sh tools/test_surface_services.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
sed -n '/^gbos_surface_services() {/,/^}/p' "$ROOT/usb/hook.sh" > "$W/f.sh"
[ -s "$W/f.sh" ] || { echo "FAIL: gbos_surface_services not in hook.sh"; exit 1; }
fail=0
check() { # NAME PRODUCT SKU EXPECTED(cam guard log) [VAR=value...]
  n=$1; p=$2; k=$3; want=$4; shift 4
  mkdir -p "$W/class/dmi/id"; printf '%s\n' "$p" > "$W/class/dmi/id/product_name"; printf '%s\n' "$k" > "$W/class/dmi/id/product_sku"
  out=$(env "$@" SYSFS="$W" sh -eu -c 'log() { :; }; . "$1"; gbos_surface_services; printf "    %s\n" "$SURFACESTART"' sh "$W/f.sh")
  got=
  echo "$out" | grep -qx '    start gbos_camera' && got=cam
  echo "$out" | grep -qx '    start gbos_sleep_guard' && got="$got guard"
  echo "$out" | grep -qx '    start gbos_sleep_log' && got="$got log"
  [ "$(echo $got)" = "$want" ] || { echo "FAIL: $n: got '$got', want '$want'"; fail=1; }
  # every line must be an init command or a comment
  echo "$out" | grep -vqE '^    (start [a-z_]+|# .*)$' && { echo "FAIL: $n: bad init lines: $out"; fail=1; }
  return 0
}
check "Surface Pro 5"            "Surface Pro" Surface_Pro_1796 "log"
check "Surface Pro 5 LTE"        "Surface Pro" Surface_Pro_1807 "log"
check "Pro 5, cameras"           "Surface Pro" Surface_Pro_1796 "cam log" CAMERA_BRIDGE=1
check "Pro 5 LTE, cameras"       "Surface Pro" Surface_Pro_1807 "cam log" CAMERA_BRIDGE=1
check "Pro 4, bridge on"         "Surface Pro 4" Surface_Pro_4 "guard" CAMERA_BRIDGE=1
check "Pro 5, guard forced on"   "Surface Pro" Surface_Pro_1796 "guard" SLEEP_GUARD=1
check "Surface Laptop 7"         "Surface Laptop for Business 7th Edition with Intel" x "cam guard"
check "Surface Laptop 7 (,)"     "Microsoft Surface Laptop, 7th Edition" x "cam guard"
check "Laptop 7, guard off"      "Microsoft Surface Laptop, 7th Edition" x "cam log" SLEEP_GUARD=0
check "Surface Pro 4"            "Surface Pro 4" Surface_Pro_4 "guard"
check "Surface Pro 4, guard off" "Surface Pro 4" Surface_Pro_4 "log" SLEEP_GUARD=0
check "Latitude 7320"            "Latitude 7320 Detachable" 0A45 "" SLEEP_GUARD=1
check "Latitude 7320, bridge"    "Latitude 7320 Detachable" 0A45 "cam" CAMERA_BRIDGE=1
check "other laptop"             "Latitude 5300" 08B8 "" SLEEP_GUARD=1 CAMERA_BRIDGE=1
for s in gbos_camera gbos_sleep_guard gbos_sleep_log; do grep -q "^service $s " "$ROOT/usb/hook.sh" || { echo "FAIL: no service $s"; fail=1; }; done
grep -q '^  gbos_surface_services$' "$ROOT/usb/hook.sh" || { echo "FAIL: hook.sh never calls gbos_surface_services"; fail=1; }
[ $fail = 0 ] && echo SURFACE_SERVICES_TEST_PASS
exit $fail
