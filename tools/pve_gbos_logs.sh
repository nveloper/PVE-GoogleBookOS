#!/bin/bash
# Summarise the last boot of a gbOS86 VM from its logs, on the Proxmox VE node, read-only. Run as root ON THE NODE; the VM must be off.
#
#   bash pve_gbos_logs.sh VMID [extra grep -E pattern]
#
# Opens the VM's install disk read-only (rbd map / losetup -r), reads gbos/logs/boot-N (newest), prints: crashes, graphics errors
# (SurfaceFlinger, composer, gralloc, Venus/Mesa, ANGLE), boot progress, the busiest log tags, an optional extra pattern, and the
# node's QEMU / virgl_render_server lines of the last 15 minutes. Everything is unmapped again at the end, also on errors.
set -uo pipefail
VMID=${1:?usage: pve_gbos_logs.sh VMID [pattern]}; PAT=${2:-}
MNT= LOOP= RBD=
cleanup() {
  [ -z "$MNT" ] || { umount "$MNT" 2>/dev/null; rmdir "$MNT" 2>/dev/null; }
  [ -z "$LOOP" ] || losetup -d "$LOOP"
  [ -z "$RBD" ] || rbd unmap "$RBD"
}
trap cleanup EXIT
die() { echo "ERROR: $*" >&2; exit 1; }
[ "$(qm status "$VMID" 2>/dev/null | awk '{print $2}')" = stopped ] || die "VM $VMID is not stopped (the disk is read only while it is off)"
vol=$(qm config "$VMID" | sed -n 's/^sata0: \([^,]*\).*/\1/p')
[ -n "$vol" ] || die "VM $VMID has no sata0 disk"
dev=$(pvesm path "$vol") || die "unknown volume $vol"
if [[ $dev == rbd:* ]]; then
  r=${dev#rbd:}; spec=${r%%:*}; ra=()
  for o in $(tr ':' ' ' <<<"${r#*:}"); do
    case $o in conf=*) ra+=(--conf "${o#conf=}");; id=*) ra+=(--id "${o#id=}");; keyring=*) ra+=(--keyring "${o#keyring=}");; esac
  done
  RBD=$(rbd map --read-only "$spec" "${ra[@]}") || die "rbd map failed"; dev=$RBD
fi
LOOP=$(losetup -r --find --show -P "$dev") || die "losetup failed"
udevadm settle 2>/dev/null || true
MNT=$(mktemp -d /run/gbos86-logs.XXXXXX)
mount -o ro "${LOOP}p2" "$MNT" || die "cannot mount GBOSSYS"
B=$(ls -dt "$MNT"/gbos/logs/boot-* 2>/dev/null | head -1)
[ -n "$B" ] || die "no gbos/logs/boot-N"
LC=$(ls -tr "$B"/logcat.txt.* "$B"/logcat.txt 2>/dev/null)
# message text without date, time and pids, for de-duplication
msg() { sed -E 's/^[0-9-]+ [0-9:.]+ +[0-9]+ +[0-9]+ //' | cut -c1-260 | sort | uniq -c | sort -rn; }

echo "== $(basename "$B")  ($(du -ch $LC 2>/dev/null | tail -1 | cut -f1) of logcat)"
grep -hE 'hook: (software rendering|VM:|virtio_gpu)' "$B/stage0-dmesg.txt" 2>/dev/null | sed 's/.*gbos-stage0: //'
echo; echo "== crashes"
[ -z "$LC" ] || grep -hE 'Abort message|Fatal signal|FATAL EXCEPTION|backtrace:|#0[0-3] pc' $LC | msg | head -15
echo; echo "== graphics (E/W/F)"
[ -z "$LC" ] || grep -hE ' [EWF] (SurfaceFlinger|drmhwc|android.hardware.composer[^ ]*|MESA[^ ]*|libEGL|ANGLE|gralloc[^ ]*|minigbm|BufferQueue[^ ]*|RenderEngine|HWComposer|BootAnimation)\b' $LC \
  | grep -v IStats | msg | head -30
echo; echo "== boot progress"
[ -z "$LC" ] || grep -hE 'boot_progress|Boot is finished|BOOT_COMPLETED|bootanim|Starting phase|SystemServer: Entered' $LC | msg | head -12
echo; echo "== busiest tags"
[ -z "$LC" ] || cat $LC | awk '{print $5, $6}' | sort | uniq -c | sort -rn | head -10
if [ -n "$PAT" ] && [ -n "$LC" ]; then echo; echo "== $PAT"; grep -hE "$PAT" $LC | msg | head -30; fi
if [ -f "$B/adb.txt" ]; then echo; echo "== adb.txt"; head -60 "$B/adb.txt"; fi
echo; echo "== node: QEMU / virgl_render_server (15 min)"
journalctl -b --since "-15 min" 2>/dev/null | grep -E 'QEMU\[|render_server' | sed -E 's/^.*(QEMU|virgl_render_server)\[[0-9]+\]: //' | sort | uniq -c | sort -rn | head -15
