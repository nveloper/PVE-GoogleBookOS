#!/system/bin/sh
# sleep-log.sh N: how well the machine sleeps, for logs/boot-N/sleep.txt. Started by the gbos_sleep_log service of hook.sh on Surface
# machines that may suspend (gbos_surface_services). It only watches: no wake lock, no settings for the hardware.
#
# One block per time the screen was off:
#   screen off, battery
#   slept N s in M suspends, of that N s in the deepest state (S0ix), woken by ...     after each sleep
#   suspend failed: device, step, error                                               when a driver refused
#   awake for a minute with the screen off + what keeps it awake                       once
#   screen on after ...: totals, battery used, average power, are Wi-Fi and touch back
# "S0ix 0 s" means that the tablet slept but some part stayed on, and the battery runs down several times faster. The reasons that the
# chipset gives then go to sleep-s0ix.txt, once per boot, and to the kernel log. A log that ends with "screen off" or "slept": it never
# woke up again (SLEEP_GUARD=1 in gbos.cfg stops it from suspending).
# Android's shell calculates in 32 bits: times are in 1/100 s or ms, never in us.
# GBOS_G, GBOS_SYS, GBOS_PROC, GBOS_STEP, GBOS_TICKS exist for tools/test_sleep_log.sh.
N=$1
SYS=${GBOS_SYS:-/sys}
PROC=${GBOS_PROC:-/proc}
STEP=${GBOS_STEP:-10}
L=${GBOS_G:-/postinstall/gbos}/logs/boot-$N
LOG=$L/sleep.txt
STATS=$SYS/power/suspend_stats
PMC=$SYS/kernel/debug/pmc_core
[ -r "$STATS/success" ] || exit 0

say() { echo "$(date '+%m-%d %T') $*" >> "$LOG"; }
num() { v=$(cat "$1" 2>/dev/null); case "$v" in ''|*[!0-9]*) echo 0;; *) echo "$v";; esac; }
uptime_cs() { read -r up _ < "$PROC/uptime"; echo "${up%.*}${up#*.}"; }
hw_ms() { v=$(num "$STATS/total_hw_sleep"); case "$v" in ????*) echo "${v%???}";; *) echo 0;; esac; }
screen_off() { for d in "$SYS"/class/drm/card*-eDP-1/dpms; do [ "$(cat "$d" 2>/dev/null)" = Off ] && return 0; done; return 1; }
# Charge of the battery in mWh (or mAh, when the firmware counts so) and whether it is discharging.
battery() {
  charge=0; unit=mWh; state=
  for b in "$SYS"/class/power_supply/BAT*; do
    if [ -r "$b/energy_now" ]; then charge=$(($(num "$b/energy_now") / 1000))
    elif [ -r "$b/charge_now" ]; then charge=$(($(num "$b/charge_now") / 1000)); unit=mAh
    else continue; fi
    state=$(cat "$b/status" 2>/dev/null)
    return
  done
}
blockers() {
  echo "  kernel wake locks held now:"
  for w in "$SYS"/class/wakeup/wakeup*; do
    [ "$(num "$w/active_time_ms")" = 0 ] || echo "    $(cat "$w/name"), for $(num "$w/active_time_ms") ms"
  done
  [ -z "$(cat "$SYS/power/wake_lock" 2>/dev/null)" ] || echo "    from user space: $(cat "$SYS/power/wake_lock")"
  echo "  Android:"
  timeout 10 dumpsys suspend_control_internal --wakelocks 2>/dev/null | grep -w Active | head -n 20
  timeout 10 dumpsys power 2>/dev/null | sed -n '/^Wake Locks/,/^$/p' | head -n 20
}
s0ix_report() {
  [ -e "$L/sleep-s0ix.txt" ] && return
  [ -d "$PMC" ] || mount -t debugfs debugfs "$SYS/kernel/debug" 2>/dev/null
  for f in slp_s0_residency_usec package_cstate_show ltr_show pch_ip_power_gating_status pll_status mphy_core_lanes_power_gating_status; do
    echo "== $f"; cat "$PMC/$f"
  done > "$L/sleep-s0ix.txt" 2>&1
  echo "== PCI devices that are not in a low-power state" >> "$L/sleep-s0ix.txt"
  for d in "$SYS"/bus/pci/devices/*; do
    [ "$(cat "$d/power_state" 2>/dev/null)" != D0 ] ||
      echo "${d##*/} $(cat "$d/vendor"):$(cat "$d/device") runtime $(cat "$d/power/runtime_status") control $(cat "$d/power/control")"
  done >> "$L/sleep-s0ix.txt" 2>/dev/null
}

say "watching: $(cat "$SYS/power/mem_sleep" 2>/dev/null), S0ix counter $([ -r "$STATS/total_hw_sleep" ] && echo present || echo missing)"
# The kernel log then says at each resume what woke the machine, and why it did not reach S0ix.
echo 1 2>/dev/null > "$SYS/power/pm_debug_messages"
echo Y 2>/dev/null > "$SYS/module/intel_pmc_core/parameters/warn_on_s0ix_failures"

ok=$(num "$STATS/success"); bad=$(num "$STATS/fail"); hw=$(hw_ms)
off=0; check=0; tick=0
while [ -z "$GBOS_TICKS" ] || [ $tick -lt "$GBOS_TICKS" ]; do
  tick=$((tick + 1))
  t=$(uptime_cs); sleep "$STEP"; now=$(uptime_cs)
  # "sleep" does not count the time in suspend, the uptime does.
  slept=$((now - t - STEP * 100)); [ $slept -ge 100 ] || slept=0

  new_ok=$(num "$STATS/success"); new_bad=$(num "$STATS/fail"); new_hw=$(hw_ms)
  if [ "$new_ok" != "$ok" ]; then
    asleep=$((asleep + slept)); awake=0
    lines=$((lines + 1))
    [ $lines -gt 100 ] || say "slept $((slept / 100)) s in $((new_ok - ok)) suspend(s), of that $(((new_hw - hw) / 1000)) s in S0ix, woken by: $(cat "$SYS/kernel/wakeup_reasons/last_resume_reason" 2>/dev/null | tr '\n' ' ')"
    [ $slept -lt 3000 ] || [ "$new_hw" != "$hw" ] || s0ix_report
  else
    awake=$((awake + STEP))
  fi
  if [ "$new_bad" != "$bad" ]; then
    lines=$((lines + 1))
    [ $lines -gt 100 ] || say "suspend failed $((new_bad - bad)) time(s): device '$(cat "$STATS/last_failed_dev" 2>/dev/null)', step '$(cat "$STATS/last_failed_step" 2>/dev/null)', error $(cat "$STATS/last_failed_errno" 2>/dev/null)"
  fi
  ok=$new_ok; bad=$new_bad; hw=$new_hw

  if [ $check = 1 ]; then
    check=0
    touch=missing; grep -lq '^HID_ID=.*:0*1B96:0*1F$' "$SYS"/class/hidraw/hidraw*/device/uevent 2>/dev/null && touch=present
    say "  after it: Wi-Fi wlan0 $(cat "$SYS/class/net/wlan0/operstate" 2>/dev/null || echo missing), touchscreen $touch"
  fi
  if screen_off; then
    if [ $off = 0 ]; then
      off=1; since=$now; asleep=0; awake=0; lines=0; asked=0; ok0=$ok; bad0=$bad; hw0=$hw
      battery; charge0=$charge
      say "screen off, battery $charge $unit $state"
    elif [ $asked = 0 ] && [ $awake -ge 60 ]; then
      asked=1
      say "awake for $awake s with the screen off"
      blockers >> "$LOG" 2>&1
    fi
  elif [ $off = 1 ]; then
    off=0; check=1
    total=$(((now - since) / 100)); [ $total -gt 0 ] || total=1
    battery
    say "screen on after $total s: slept $((asleep / 100)) s, of that $(((hw - hw0) / 1000)) s in S0ix; $((ok - ok0)) suspends, $((bad - bad0)) failed; battery $charge0 -> $charge $unit $state ($(((charge0 - charge) * 3600 / total)) ${unit%h} on average)"
  fi
done
