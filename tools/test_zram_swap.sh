#!/bin/sh
# Test of gbos_zram_swap (usb/hook.sh): which machines get zram swap, how large it is, and that a failure undoes the half-made setup.
# Files stand in for sysfs/procfs; mkswap, swapon and mknod are fakes.   Run: sh tools/test_zram_swap.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
sed -n '/^gbos_zram_swap() {/,/^}/p' "$ROOT/usb/hook.sh" > "$W/f.sh"
[ -s "$W/f.sh" ] || { echo "FAIL: gbos_zram_swap not in hook.sh"; exit 1; }
mkdir "$W/bin"; for c in mkswap mknod; do printf '#!/bin/sh\nexit 0\n' > "$W/bin/$c"; done
printf '#!/bin/sh\ncase $1 in -*) echo "busybox swapon has no $1" >&2; exit 1;; esac\n[ ! -e "%s/swapon-fails" ] || exit 1\necho "$*" > "%s/swapon"\n' "$W" "$W" > "$W/bin/swapon"; chmod +x "$W"/bin/*
fail=0
check() { # NAME MemTotal_kB ZRAM EXPECTED_disksize ("" = untouched)
  rm -rf "$W/sys" "$W/proc" "$W/dev" "$W/swapon"; mkdir -p "$W/sys/block/zram0" "$W/proc/sys/vm" "$W/dev"
  echo 254:0 > "$W/sys/block/zram0/dev"; : > "$W/sys/block/zram0/disksize"; echo 'lzo [lz4] zstd' > "$W/sys/block/zram0/comp_algorithm"
  echo 60 > "$W/proc/sys/vm/swappiness"; echo 3 > "$W/proc/sys/vm/page-cluster"; printf 'MemTotal:       %s kB\n' "$2" > "$W/proc/meminfo"
  rc=0; msg=$(PATH="$W/bin:$PATH" SYSFS="$W/sys" PROCFS="$W/proc" DEVFS="$W/dev" ZRAM="$3" sh -c 'log() { echo "$*"; }; . "$1"; gbos_zram_swap' sh "$W/f.sh") || rc=$?
  got=$(cat "$W/sys/block/zram0/disksize"); on=no; [ ! -e "$W/swapon" ] || on=yes; want=no; [ -z "$4" ] || want=yes
  if [ "$got" = "$4" ] && [ $on = $want ] && [ $rc = 0 ]; then echo "ok   $1 ($msg)"; else echo "FAIL $1: disksize '$got' want '$4', swapon $on, rc $rc, $msg"; fail=1; fi
}
check "4 GB Surface Pro 5"  3960000 auto 2970000K
[ "$(cat "$W/proc/sys/vm/swappiness")" = 100 ] || { echo "FAIL swappiness"; fail=1; }
check "8 GB laptop"         8000000 auto ""
check "4 GB, ZRAM=0"        3960000 0    ""
check "8 GB, ZRAM=50"       8000000 50   4000000K
check "bad value is auto"   8000000 yes  ""
check "unset is auto"       3960000 ""   2970000K
: > "$W/swapon-fails"; mkdir -p "$W/sys/block/zram0"; printf 'MemTotal: 3960000 kB\n' > "$W/proc/meminfo"
if PATH="$W/bin:$PATH" SYSFS="$W/sys" PROCFS="$W/proc" DEVFS="$W/dev" sh -c 'log() { :; }; . "$1"; gbos_zram_swap' sh "$W/f.sh"; then echo "FAIL a failing swapon is not reported"; fail=1
elif [ "$(cat "$W/sys/block/zram0/reset" 2>/dev/null)" = 1 ]; then echo "ok   failing swapon: zram reset"; else echo "FAIL failing swapon: zram not reset"; fail=1; fi
grep -q '^gbos_zram_swap || true' "$ROOT/usb/hook.sh" || { echo "FAIL hook.sh never calls gbos_zram_swap"; fail=1; }
[ $fail = 0 ] && echo ZRAM_SWAP_TEST_PASS
exit $fail
