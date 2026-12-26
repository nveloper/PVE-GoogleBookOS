#!/system/bin/sh
# iptsd-run.sh N: multitouch on Surface machines with an IPTS device. Started by the gbos_iptsd service of hook.sh.
#   045E:0C9F  touchpad of the Surface Laptop 7 (Intel), behind the quickspi bus. The kernel's hid-multitouch gets a plain pointer from
#              it, but no multitouch, palm rejection or physical click.
#   1B96:001F  touchscreen and pen of the Surface Pro 5, behind the MEI bus (CONFIG_HID_IPTS, kernel/surface_patch/).
# iptsd (static build of a fork, surface/iptsd) reads the raw frames from the hidraw node and creates multitouch uinput devices.
# Log: logs/boot-N/iptsd.txt.
# Exits at once without surface/iptsd on the stick, and after WAIT seconds (default 120) when no such hidraw node ever appears (every
# other laptop), so the service costs nothing there. Once the device was seen, iptsd is restarted when it dies. The touchscreen's hidraw
# node goes away in suspend and comes back after it (the MEI bus is reset), which ends iptsd: from then on it is looked for every second for
# half a minute.
# GBOS_G, GBOS_SYS, GBOS_DEV, GBOS_WAIT, GBOS_SLEEP, GBOS_ONCE exist for tools/test_iptsd_run.sh.
N=$1
G=${GBOS_G:-/postinstall/gbos}
S=$G/surface
SYS=${GBOS_SYS:-/sys}
DEVDIR=${GBOS_DEV:-/dev}
WAIT=${GBOS_WAIT:-120}
STEP=${GBOS_SLEEP:-3}
L=$G/logs/boot-$N
LOG=$L/iptsd.txt
[ -x $S/iptsd ] && [ -x $S/iptsd-check-device ] || exit 0
if [ -f $S/Vendor_045e_Product_0c9f.idc ] && [ ! -f /data/system/devices/idc/Vendor_045e_Product_0c9f.idc ]; then
  mkdir -p /data/system/devices/idc 2>/dev/null
  cp $S/Vendor_045e_Product_0c9f.idc /data/system/devices/idc/ 2>/dev/null
  chmod 0644 /data/system/devices/idc/Vendor_045e_Product_0c9f.idc 2>/dev/null
fi
echo "$(date +%T) iptsd-run started" >> $LOG
( sleep 25; echo "== input devices (25 s after start)"; cat /proc/bus/input/devices ) >> $LOG 2>&1 &
seen=0; waited=0
while true; do
  dev=
  for d in $SYS/class/hidraw/hidraw*; do
    [ -e $d/device/uevent ] || continue
    # HID_ID=BUS:VENDOR:PRODUCT, e.g. 0044:00001B96:0000001F
    case "$(sed -n 's/^HID_ID=[0-9A-Fa-f]*://p' $d/device/uevent | tr a-f A-F)" in
      0000045E:00000C9F) kind=touchpad; conf=$S/iptsd.conf;;
      00001B96:0000001F) kind=touchscreen; conf=$S/iptsd-surface-pro-5.conf;;
      *) continue;;
    esac
    cand=$DEVDIR/${d##*/}
    echo "$(date +%T) candidate $cand ($(grep HID_NAME $d/device/uevent), $kind)" >> $LOG
    export IPTSD_CONFIG_FILE=$conf
    if $S/iptsd-check-device --quiet --type $kind $cand >> $LOG 2>&1; then dev=$cand; break; fi
  done
  if [ -z "$dev" ]; then
    [ $waited = 0 ] && echo "$(date +%T) waiting for an IPTS hidraw node" >> $LOG
    if [ $seen = 0 ] && [ $waited -ge $WAIT ]; then echo "$(date +%T) no IPTS device on this machine, giving up" >> $LOG; exit 0; fi
    [ -n "$GBOS_ONCE" ] && exit 1
    [ $waited -ge 30 ] && STEP=${GBOS_SLEEP:-3}
    sleep $STEP; waited=$((waited + STEP)); continue
  fi
  seen=1
  echo "$(date +%T) running iptsd on $dev (config $IPTSD_CONFIG_FILE)" >> $LOG
  $S/iptsd $dev >> $LOG 2>&1
  rc=$?
  echo "$(date +%T) iptsd exited rc=$rc" >> $LOG
  [ -n "$GBOS_ONCE" ] && exit 0
  STEP=${GBOS_SLEEP:-1}; waited=0
  sleep $STEP
done
