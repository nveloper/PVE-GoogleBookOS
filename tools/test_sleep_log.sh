#!/bin/sh
# Test of usb/surface/sleep-log.sh: a pretend /sys and /proc and a "sleep" that plays the machine's evening, one step per call.
# Runs with every shell it finds (Android's is mksh, which calculates in 32 bits). Run: sh tools/test_sleep_log.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0
want() { grep -Fq -- "$2" "$W/log" || { echo "FAIL ($1): no '$2' in the log"; fail=1; }; }
count() { [ "$(grep -Fc -- "$2" "$W/log")" = "$3" ] || { echo "FAIL ($1): '$2' $(grep -Fc -- "$2" "$W/log") times, not $3"; fail=1; }; }

mkdir -p "$W/bin"
# sleep: the uptime moves on by the step, plus by what step N of $W/plan says.
cat > "$W/bin/sleep" <<'EOS'
#!/bin/sh
n=$(($(cat "$W/n") + 1)); echo $n > "$W/n"
add() { echo $(($(cat "$W/up") + $1)) > "$W/up"; }
add "$1"
eval "$(sed -n "s/^$n: //p" "$W/plan")"
echo "$(cat "$W/up").00 1.00" > "$W/proc/uptime"
EOS
cat > "$W/bin/dumpsys" <<'EOS'
#!/bin/sh
case "$1" in
  power) printf 'Something: 1\n\nWake Locks: size=1\n  PARTIAL_WAKE_LOCK  AudioMix (uid=1041)\n\nSuspend Blockers: size=4\n';;
  *) printf '| PowerManagerService.WakeLocks | Active |\n| other | Inactive |\n';;
esac
EOS
printf '#!/bin/sh\nexit 1\n' > "$W/bin/mount"
chmod +x "$W/bin/"*

setup() {
  rm -rf "$W/sys" "$W/proc" "$W/gbos"
  mkdir -p "$W/gbos/logs/boot-3" "$W/proc" "$W/sys/power/suspend_stats" "$W/sys/class/drm/card0-eDP-1" "$W/sys/class/power_supply/BAT1" \
    "$W/sys/class/wakeup/wakeup1" "$W/sys/class/wakeup/wakeup2" "$W/sys/class/net/wlan0" "$W/sys/class/hidraw/hidraw0/device" \
    "$W/sys/kernel/debug/pmc_core" "$W/sys/kernel/wakeup_reasons" "$W/sys/bus/pci/devices/0000:01:00.0/power"
  s=$W/sys; st=$s/power/suspend_stats
  echo '[s2idle]' > $s/power/mem_sleep
  for f in success fail last_failed_errno total_hw_sleep; do echo 0 > $st/$f; done
  echo > $st/last_failed_dev; echo > $st/last_failed_step
  echo On > $s/class/drm/card0-eDP-1/dpms
  echo 40000000 > $s/class/power_supply/BAT1/energy_now; echo Discharging > $s/class/power_supply/BAT1/status
  echo idle-source > $s/class/wakeup/wakeup1/name; echo 0 > $s/class/wakeup/wakeup1/active_time_ms
  echo usb-stick > $s/class/wakeup/wakeup2/name; echo 0 > $s/class/wakeup/wakeup2/active_time_ms
  echo up > $s/class/net/wlan0/operstate
  echo 'HID_ID=0044:00001B96:0000001F' > $s/class/hidraw/hidraw0/device/uevent
  echo 'LTR: something' > $s/kernel/debug/pmc_core/ltr_show
  d=$s/bus/pci/devices/0000:01:00.0; echo D0 > $d/power_state; echo 0x11ab > $d/vendor; echo 0x2b38 > $d/device
  echo active > $d/power/runtime_status; echo on > $d/power/control
  printf '9 acpi\n' > $s/kernel/wakeup_reasons/last_resume_reason
  echo 1000 > "$W/up"; echo "1000.00 1.00" > "$W/proc/uptime"; echo 0 > "$W/n"
}
run() { # SHELL TICKS
  env W="$W" PATH="$W/bin:$PATH" GBOS_G="$W/gbos" GBOS_SYS="$W/sys" GBOS_PROC="$W/proc" GBOS_STEP=10 GBOS_TICKS="$2" $1 "$ROOT/usb/surface/sleep-log.sh" 3
  cp "$W/gbos/logs/boot-3/sleep.txt" "$W/log"
}

for shell in dash "bash --posix" mksh; do
  command -v "${shell%% *}" > /dev/null || { echo "skipped: no ${shell%% *}"; continue; }
  # A night: 8 hours asleep in two parts, all but 100 s in S0ix (28.7 billion us do not fit in 32 bits), 800 mWh used.
  setup
  cat > "$W/plan" <<'EOS'
2: echo Off > $W/sys/class/drm/card0-eDP-1/dpms
3: add 14400; echo 1 > $W/sys/power/suspend_stats/success; echo 14350000123 > $W/sys/power/suspend_stats/total_hw_sleep
4: add 14400; echo 4 > $W/sys/power/suspend_stats/success; echo 28700000456 > $W/sys/power/suspend_stats/total_hw_sleep
5: echo On > $W/sys/class/drm/card0-eDP-1/dpms; echo 39200000 > $W/sys/class/power_supply/BAT1/energy_now
EOS
  run "$shell" 7
  want "$shell" "watching: [s2idle], S0ix counter present"
  want "$shell" "screen off, battery 40000 mWh Discharging"
  want "$shell" "slept 14400 s in 1 suspend(s), of that 14350 s in S0ix, woken by: 9 acpi"
  want "$shell" "slept 14400 s in 3 suspend(s), of that 14350 s in S0ix"
  want "$shell" "screen on after 28830 s: slept 28800 s, of that 28700 s in S0ix; 4 suspends, 0 failed; battery 40000 -> 39200 mWh Discharging (99 mW on average)"
  want "$shell" "after it: Wi-Fi wlan0 up, touchscreen present"
  count "$shell" "awake for" 0
  [ ! -e "$W/gbos/logs/boot-3/sleep-s0ix.txt" ] || { echo "FAIL ($shell): S0ix report without a reason"; fail=1; }

  # Slept, but never deeply; Wi-Fi and touch did not come back.
  setup
  cat > "$W/plan" <<'EOS'
1: echo Off > $W/sys/class/drm/card0-eDP-1/dpms
2: add 600; echo 1 > $W/sys/power/suspend_stats/success; rm -r $W/sys/class/net/wlan0 $W/sys/class/hidraw/hidraw0
3: echo On > $W/sys/class/drm/card0-eDP-1/dpms
EOS
  run "$shell" 5
  want "$shell" "slept 600 s in 1 suspend(s), of that 0 s in S0ix"
  want "$shell" "after it: Wi-Fi wlan0 missing, touchscreen missing"
  grep -q 'LTR: something' "$W/gbos/logs/boot-3/sleep-s0ix.txt" && grep -q '0000:01:00.0 0x11ab:0x2b38 runtime active control on' "$W/gbos/logs/boot-3/sleep-s0ix.txt" ||
    { echo "FAIL ($shell): S0ix report"; fail=1; }

  # Never suspends: a wake lock is held, then a driver refuses. The blockers are listed once per time the screen is off.
  setup
  cat > "$W/plan" <<'EOS'
1: echo Off > $W/sys/class/drm/card0-eDP-1/dpms; echo 61234 > $W/sys/class/wakeup/wakeup2/active_time_ms
10: echo 2 > $W/sys/power/suspend_stats/fail; echo 0000:00:14.3 > $W/sys/power/suspend_stats/last_failed_dev; echo suspend > $W/sys/power/suspend_stats/last_failed_step; echo -16 > $W/sys/power/suspend_stats/last_failed_errno
EOS
  run "$shell" 20
  count "$shell" "awake for 60 s with the screen off" 1
  want "$shell" "usb-stick, for 61234 ms"
  count "$shell" "idle-source" 0
  want "$shell" "PowerManagerService.WakeLocks"
  want "$shell" "AudioMix"
  count "$shell" "Inactive" 0
  count "$shell" "Suspend Blockers" 0
  want "$shell" "suspend failed 2 time(s): device '0000:00:14.3', step 'suspend', error -16"
  echo "checked with $shell"
done
[ $fail = 0 ] && echo SLEEP_LOG_TEST_PASS
exit $fail
