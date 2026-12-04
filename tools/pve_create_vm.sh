#!/bin/bash
# Create a Proxmox VE VM for gbOS86 (run as root ON THE PVE NODE). See docs/proxmox-ve.md for why each setting is what it is.
#
#   pve_create_vm.sh --vmid 210 --gpu intel  --image gbOS86-20261125.img [--pci 0000:00:02.0]
#   pve_create_vm.sh --vmid 211 --gpu amd    --image gbOS86-20261125.img --pci 0000:07:00 --romfile vbios_1638.bin
#   pve_create_vm.sh --vmid 212 --gpu virtio --image gbOS86-20261125.img
#   pve_create_vm.sh --vmid 212 --detach-stick     (after the install: remove the stick from the VM and delete its copy)
#
# Options: --storage STORAGE (target disk, default local-lvm)  --disk-size GB (64)  --disk-bus sata|nvme (sata)
#          --cores N (4; 6 for virtio)  --memory MB (8192)  --name NAME (gbos86-VMID)  --bridge vmbr0  --dry-run
#
# What it builds: q35 + OVMF (Secure Boot keys not enrolled), cpu host, no balloon, e1000e NIC, ich9 HDA, serial socket,
#   - ONE empty install-target disk on SATA (or emulated NVMe via args) with the short serial GBOSVM<VMID>, FIRST in the boot
#     order: the installer only targets NVMe/eMMC/SATA and asks you to type that serial before it erases anything,
#   - the gbOS86 image attached as a **USB stick** (raw copy in /var/lib/vz/images/VMID/), SECOND in the boot order: while the
#     disk is empty OVMF falls through to the stick and the installer runs; once installed, the VM boots from its own disk.
#     The stick is only needed for the install (and later Updates/log copies): --detach-stick removes it.
# It never touches an existing VM, never binds/unbinds host drivers, and never starts the VM.
set -euo pipefail

VMID= GPU= IMAGE= PCI= ROMFILE= STORAGE=local-lvm SIZE=64 BUS=sata CORES= MEM=8192 NAME= BRIDGE=vmbr0 DRY=0 DETACH=0
while [ $# -gt 0 ]; do
  case $1 in
    --vmid) VMID=$2; shift;; --gpu) GPU=$2; shift;; --image) IMAGE=$2; shift;; --pci) PCI=$2; shift;;
    --romfile) ROMFILE=$2; shift;; --storage) STORAGE=$2; shift;; --disk-size) SIZE=$2; shift;;
    --disk-bus) BUS=$2; shift;; --cores) CORES=$2; shift;; --memory) MEM=$2; shift;; --name) NAME=$2; shift;;
    --bridge) BRIDGE=$2; shift;; --dry-run) DRY=1;; --detach-stick) DETACH=1;;
    -h|--help) sed -n '2,20p' "$0"; exit 0;;
    *) echo "unknown option $1" >&2; exit 2;;
  esac
  shift
done
die() { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
run() { echo "+ $*"; [ $DRY = 1 ] || "$@"; }

# --detach-stick: drop the stick's three args entries (the xHCI controller, its drive, the usb-storage device) and its file.
if [ $DETACH = 1 ]; then
  [ -n "$VMID" ] || die "--detach-stick needs --vmid"
  command -v qm >/dev/null || die "qm not found: run this on a Proxmox VE node"
  [ "$(qm status "$VMID" 2>/dev/null | awk '{print $2}')" = stopped ] || die "VM $VMID is not stopped (shut it down first)"
  OLD=$(qm config "$VMID" | sed -n 's/^args: //p')
  NEW=$(printf '%s\n' "$OLD" | sed -E 's/-device qemu-xhci,id=gbxhci ?//; s/-drive file=[^ ]*gbos-stick\.raw,[^ ]* ?//; s/-device usb-storage,[^ ]*drive=gbstick[^ ]* ?//; s/ +$//')
  [ "$NEW" != "$OLD" ] || die "VM $VMID has no gbOS86 stick in its args"
  if [ -n "$NEW" ]; then run qm set "$VMID" --args "$NEW"; else run qm set "$VMID" --delete args; fi
  run rm -f "/var/lib/vz/images/$VMID/gbos-stick.raw"
  rmdir "/var/lib/vz/images/$VMID" 2>/dev/null || true
  echo "VM $VMID: stick removed; it now boots only from its own disk. To update or collect logs later, attach a stick again."
  exit 0
fi

[ -n "$VMID" ] && [ -n "$GPU" ] && [ -n "$IMAGE" ] || die "--vmid, --gpu and --image are required (--help)"
case $GPU in intel|amd|virtio) ;; *) die "--gpu must be intel, amd or virtio";; esac
case $BUS in sata|nvme) ;; *) die "--disk-bus must be sata or nvme (virtio disks are never install targets)";; esac
[ -f "$IMAGE" ] || die "image not found: $IMAGE"
command -v qm >/dev/null || die "qm not found: run this on a Proxmox VE node"
qm status "$VMID" >/dev/null 2>&1 && die "VM $VMID already exists (this script never modifies an existing VM)"
NAME=${NAME:-gbos86-$VMID}
CORES=${CORES:-$([ $GPU = virtio ] && echo 6 || echo 4)}
SERIAL=GBOSVM$VMID

# --- host checks (warnings only where the user may know better) ---
grep -m1 -qw avx2 /proc/cpuinfo || die "host CPU has no AVX2: Google's userspace cannot run (docs/proxmox-ve.md, 2)"
if [ $GPU != virtio ]; then
  [ -n "$(ls -A /sys/kernel/iommu_groups 2>/dev/null)" ] || die "IOMMU is off (BIOS + intel_iommu=on / amd_iommu on, iommu=pt)"
  if [ $GPU = intel ]; then PCI=${PCI:-0000:00:02.0}; fi
  [ -n "$PCI" ] || die "--pci is required for --gpu amd (the iGPU's bus, e.g. 0000:07:00; see lspci -nn | grep 1638)"
  PCI=${PCI%.0}; FN0=$PCI.0
  [ -e /sys/bus/pci/devices/$FN0 ] || die "no PCI device $FN0"
  drv=$(basename "$(readlink /sys/bus/pci/devices/$FN0/driver 2>/dev/null)" 2>/dev/null || true)
  [ "$drv" = vfio-pci ] || warn "$FN0 is bound to '${drv:-nothing}', not vfio-pci: the VM will fail to start until the host releases it"
  if [ $GPU = amd ]; then
    [ "$(cat /sys/bus/pci/devices/$FN0/device)" = 0x1638 ] || warn "$FN0 is not the 5600G Cezanne iGPU (1002:1638)"
    [ -n "$ROMFILE" ] || warn "no --romfile: the Cezanne iGPU usually needs its vBIOS (docs/proxmox-ve.md 3.B)"
    [ -z "$ROMFILE" ] || [ -f "/usr/share/kvm/$ROMFILE" ] || die "/usr/share/kvm/$ROMFILE not found"
    [ -e "/sys/bus/pci/devices/$PCI.1" ] || die "no PCI device $PCI.1 (the iGPU's HDMI audio function)"
    drv1=$(basename "$(readlink "/sys/bus/pci/devices/$PCI.1/driver" 2>/dev/null)" 2>/dev/null || true)
    [ "$drv1" = vfio-pci ] || warn "$PCI.1 is bound to '${drv1:-nothing}', not vfio-pci"
  fi
fi

# --- VM ---
run qm create "$VMID" --name "$NAME" --ostype l26 --machine q35 --bios ovmf --cpu host \
  --cores "$CORES" --sockets 1 --memory "$MEM" --balloon 0 \
  --efidisk0 "$STORAGE:1,efitype=4m,pre-enrolled-keys=0" \
  --net0 "e1000e,bridge=$BRIDGE" --audio0 device=ich9-intel-hda,driver=none \
  --serial0 socket --tablet 1 --onboot 0 \
  --description "gbOS86 ($GPU). Created by tools/pve_create_vm.sh; see docs/proxmox-ve.md. Install-target serial: $SERIAL"

case $GPU in
  intel) run qm set "$VMID" --vga none --hostpci0 "$FN0,pcie=1,x-vga=1";;
  amd)   run qm set "$VMID" --vga none --hostpci0 "$PCI.0,pcie=1,x-vga=1${ROMFILE:+,romfile=$ROMFILE}" --hostpci1 "$PCI.1,pcie=1";;
  virtio) run qm set "$VMID" --vga virtio;;
esac

# The stick: a raw copy attached as USB mass storage (not a PVE-managed disk, so it never shows up as an install target).
DIR=/var/lib/vz/images/$VMID
STICK=$DIR/gbos-stick.raw
run mkdir -p "$DIR"
run cp --sparse=always "$IMAGE" "$STICK"
ARGS="-device qemu-xhci,id=gbxhci -drive file=$STICK,if=none,id=gbstick,format=raw,cache=writeback -device usb-storage,bus=gbxhci.0,drive=gbstick,removable=on,bootindex=900"

# The install target.
if [ $BUS = sata ]; then
  run qm set "$VMID" --sata0 "$STORAGE:$SIZE,ssd=1,discard=on,serial=$SERIAL" --boot order=sata0
else
  # File-based storages (dir, nfs, cifs, btrfs, ...) need the extension in the volume name; block ones (lvmthin, lvm, zfspool, rbd) must not have it.
  STYPE=$(pvesm status --storage "$STORAGE" 2>/dev/null | awk -v s="$STORAGE" '$1 == s {print $2}')
  [ -n "$STYPE" ] || die "storage $STORAGE not found (pvesm status)"
  case $STYPE in
    lvm|lvmthin|zfspool|rbd|iscsi*) VNAME=vm-$VMID-disk-1;;
    *) VNAME=vm-$VMID-disk-1.raw;;
  esac
  VOL="$STORAGE:$VNAME"
  run pvesm alloc "$STORAGE" "$VMID" "$VNAME" "${SIZE}G" --format raw
  DEV=$([ $DRY = 1 ] && echo "<path of $VOL>" || pvesm path "$VOL")
  ARGS="$ARGS -drive file=$DEV,if=none,id=gbnvme,format=raw,cache=none,aio=native -device nvme,drive=gbnvme,serial=$SERIAL,bootindex=1"
  warn "the NVMe disk is attached through args: PVE backups/snapshots/migration do not see it and PVE does not activate it before start (free it with: pvesm free $VOL)"
  case $STYPE in lvm|lvmthin) warn "$STYPE: if the LV is inactive after a host reboot, the VM fails to start; activate it with: lvchange -ay $DEV";; esac
fi
run qm set "$VMID" --args "$ARGS"

cat <<EOF

VM $VMID ($NAME) created, not started.
  GPU:      $GPU$([ $GPU != virtio ] && echo " (picture on the GPU's physical output only; plug a monitor or HDMI dummy)")
  Target:   $BUS disk, serial $SERIAL, first in the boot order (type the serial when the installer asks).
  Stick:    $STICK (USB), second: used while the disk is empty. Logs land in gbos/logs/ inside it: read them only while the VM is OFF.
Start:      qm start $VMID   (first start: the installer; after it, the VM boots from its disk)
After the install: shut the VM down, then  $0 --vmid $VMID --detach-stick
EOF
