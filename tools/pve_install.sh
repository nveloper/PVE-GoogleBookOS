#!/bin/bash
# One-command gbOS86 on a Proxmox VE node: download, build the image here, create the VM. Run as root ON THE NODE:
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/nveloper/PVE-GoogleBookOS/main/tools/pve_install.sh)"
#
# With options:  bash -c "$(curl -fsSL URL)" _ --vmid 210 --storage local-lvm
#   --vmid N          VM number (default: the next free one)
#   --storage NAME    storage for the VM's disks (asked when not given; default: local-lvm, else the one with the most free space)
#   --workdir DIR     where to build and keep the installer stick (default: the local directory with the most free space;
#                     when none has 13 GB free, a temporary disk on --storage is used instead)
#   --disk-size GB (asked; 64)  --cores N (6)  --memory MB (8192)  --bridge vmbr0  --name NAME
#   --ref REF         branch or tag of the repository (main)
#   -y                don't ask
#   --update VMID     an installed VM: copy this repository's (--ref) scripts and binaries (hook.sh, gbos_vminput, ...) onto
#                     its disk. No Google download, no rebuild; the VM must be shut down (asked). Old files: gbos/.pre-update/
#   --detach VMID     after the install: remove the installer stick from the (stopped) VM and free its space
#   --build-only DIR  only build DIR/gbOS86.img, create no VM (needs no Proxmox VE)
#
# Google's OS comes from dl.google.com (7.7 GB) and is assembled on this machine. No docker, nothing is installed on the host:
# the few tools needed are unpacked from Debian packages into the work directory, which is deleted at the end.
set -euo pipefail

REPO=https://github.com/nveloper/PVE-GoogleBookOS
NEED_GB=13
VMID= STORAGE= WORKDIR= SIZE= CORES=6 MEM=8192 BRIDGE=vmbr0 NAME= REF=main YES=0 DETACH= BUILD_ONLY=
UPDATE= LOOP= RBDDEV= W= WORKVOL= STICKVOL= MNT= LINK= DONE=0 CREATED=0 STICK=

say() { printf '\n== %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
free_gb() { df -Pk "$1" 2>/dev/null | awk 'NR==2 {print int($4 / 1048576)}'; }

cleanup() {
  local rc=$?
  trap - EXIT
  set +e
  cd /
  [ -z "$W" ] || rm -rf "$W"
  if [ "$DONE" = 0 ]; then
    [ -z "$STICKVOL" ] || pvesm free "$STICKVOL" >/dev/null
    [ -z "$STICK" ] || { rm -f "$STICK"; rmdir "$(dirname "$STICK")" 2>/dev/null; }
    [ "$CREATED" = 0 ] || printf '\nThe VM may be half made. Before trying again, remove it:  qm destroy %s\n' "$VMID" >&2
  fi
  # The temporary work disk and, unless the VM is complete, the link and the stick.
  if [ -z "$LINK" ]; then :; elif [ "$DONE" = 0 ] || [ -n "$WORKVOL" ]; then rm -f "$LINK"; fi
  [ -z "$LOOP" ] || { mountpoint -q "$MNT" 2>/dev/null && umount "$MNT"; losetup -d "$LOOP"; }
  [ -z "$RBDDEV" ] || rbd unmap "$RBDDEV" || echo "WARNING: unmap it yourself: rbd unmap $RBDDEV" >&2
  if [ -n "$MNT" ]; then
    if mountpoint -q "$MNT"; then umount "$MNT" || echo "WARNING: $MNT is still mounted" >&2; fi
    rmdir "$MNT" 2>/dev/null
  fi
  [ -z "$WORKVOL" ] || pvesm free "$WORKVOL" >/dev/null || echo "WARNING: free it yourself: pvesm free $WORKVOL" >&2
  exit $rc
}

detach() {
  local old new f vol
  [[ $VMID =~ ^[0-9]+$ ]] || die "--detach needs a VM number"
  [ "$(qm status "$VMID" 2>/dev/null | awk '{print $2}')" = stopped ] || die "VM $VMID is not stopped: shut it down first"
  old=$(qm config "$VMID" | sed -n 's/^args: //p')
  f=$(printf '%s\n' "$old" | sed -nE 's/.*-drive file=([^ ,]*),[^ ]*id=gbstick,.*/\1/p')
  [ -n "$f" ] || die "VM $VMID has no gbOS86 stick"
  new=$(printf '%s\n' "$old" | sed -E 's/-device qemu-xhci,id=gbxhci ?//; s/-drive file=[^ ]*id=gbstick,[^ ]* ?//; s/-device usb-storage,[^ ]*drive=gbstick[^ ]* ?//; s/ +$//')
  # Only ever delete what this script (or pve_create_vm.sh) made.
  case $f in
    "/var/lib/vz/images/$VMID/gbos-stick.raw") ;;
    *"vm-$VMID-disk-91") vol=$(qm config "$VMID" | sed -n 's/.*gbstick-storage=\([A-Za-z0-9._-]*\).*/\1/p')
      [ -n "$vol" ] || die "cannot tell which storage $f is on; nothing changed"
      vol=$vol:vm-$VMID-disk-91
      [ "$(pvesm path "$vol")" = "$f" ] || die "$f is not $vol; nothing changed";;
    *) die "unexpected stick path $f; nothing changed";;
  esac
  if [ -n "$new" ]; then qm set "$VMID" --args "$new"; else qm set "$VMID" --delete args; fi
  if [ -n "${vol:-}" ]; then pvesm free "$vol"
  else
    rm -f "$f"
    f=/var/lib/vz/images/$VMID
    if [ -L "$f" ]; then rmdir "$(readlink "$f")" 2>/dev/null || true; rm -f "$f"; else rmdir "$f" 2>/dev/null || true; fi
  fi
  echo "VM $VMID: stick removed. It now boots from its own disk."
}

# --update: the installed system lives in GBOSSYS (partition 2, FAT32) of the VM's install disk (sata0, or the args NVMe drive).
update() {
  local dev vol f n=0 st a
  [[ $VMID =~ ^[0-9]+$ ]] || die "--update needs a VM number"
  qm config "$VMID" >/dev/null 2>&1 || die "no VM $VMID"
  st=$(qm status "$VMID" | awk '{print $2}')
  if [ "$st" != stopped ]; then
    if [ $YES = 0 ]; then
      read -r -p "VM $VMID is $st. Shut it down now? [y/N] " a </dev/tty || die "no terminal: add -y"
      case $a in y|Y|yes) ;; *) exit 1;; esac
    fi
    qm shutdown "$VMID" --timeout 120 || qm stop "$VMID" || die "cannot stop VM $VMID"
    echo "VM $VMID stopped (if this stops with an error: qm start $VMID)"
  fi
  vol=$(qm config "$VMID" | sed -n 's/^sata0: \([^,]*\).*/\1/p')
  if [ -n "$vol" ]; then
    case $vol in /*) dev=$vol;; *) pvesm path "$vol" >/dev/null || die "unknown volume $vol"; dev=$(pvesm path "$vol");; esac
  else dev=$(qm config "$VMID" | sed -nE 's/.*-drive file=([^ ,]*),[^ ]*id=gbnvme.*/\1/p'); fi
  [ -n "$dev" ] || die "VM $VMID has no gbOS86 install disk (sata0 or the args NVMe drive)"
  # Ceph RBD without krbd: pvesm path gives rbd:POOL/IMAGE:conf=...:id=...:keyring=...; map it as a block device.
  if [[ $dev == rbd:* ]]; then
    local r=${dev#rbd:} spec o ra=()
    spec=${r%%:*}
    for o in $(tr ':' ' ' <<<"${r#*:}"); do
      case $o in conf=*) ra+=(--conf "${o#conf=}");; id=*) ra+=(--id "${o#id=}");; keyring=*) ra+=(--keyring "${o#keyring=}");; esac
    done
    RBDDEV=$(rbd map "$spec" "${ra[@]}") || die "rbd map $spec failed"
    dev=$RBDDEV
  fi
  [ -e "$dev" ] || lvchange -ay "$dev" 2>/dev/null || true
  [ -e "$dev" ] || die "$dev does not exist (is the storage active?)"

  say "1/3 Repository ($REF)"
  W=$(mktemp -d /var/tmp/gbos86-update.XXXXXX)
  curl -fL --retry 5 -o "$W/src.tgz" "$REPO/archive/$REF.tar.gz" || die "cannot download $REPO ($REF)"
  mkdir "$W/src"; tar -xzf "$W/src.tgz" -C "$W/src" --strip-components=1
  local files; files=$(sed -n 's/^FILES="\(.*\)"$/\1/p' "$W/src/usb/install.sh" | head -1)
  [ -n "$files" ] || die "cannot read the file list from usb/install.sh"
  files="$files gbos_fp gbos86-updater.apk patched/vulkan.venus.so"

  say "2/3 Opening the VM disk"
  LOOP=$(losetup --find --show -P "$dev") || die "losetup $dev failed"
  udevadm settle 2>/dev/null || true
  [ "$(blkid -s LABEL -o value "${LOOP}p2" 2>/dev/null)" = GBOSSYS ] || die "partition 2 of $dev is not GBOSSYS: is gbOS86 installed on this VM?"
  MNT=$(mktemp -d /run/gbos86.XXXXXX)
  mount -t vfat -o noatime "${LOOP}p2" "$MNT" || die "cannot mount GBOSSYS"
  [ -f "$MNT/gbos/hook.sh" ] || die "no gbos/hook.sh on GBOSSYS"

  say "3/3 Copying"
  mkdir -p "$MNT/gbos/.pre-update"
  for f in $files; do
    case $f in super.img|super.layout) continue;; esac
    [ -f "$W/src/usb/$f" ] || continue
    if [ -f "$MNT/gbos/$f" ] && cmp -s "$W/src/usb/$f" "$MNT/gbos/$f"; then continue; fi
    mkdir -p "$(dirname "$MNT/gbos/.pre-update/$f")" "$(dirname "$MNT/gbos/$f")"
    [ ! -f "$MNT/gbos/$f" ] || cp "$MNT/gbos/$f" "$MNT/gbos/.pre-update/$f"
    cp "$W/src/usb/$f" "$MNT/gbos/$f.new" && mv -f "$MNT/gbos/$f.new" "$MNT/gbos/$f" || die "copying $f failed"
    echo "  updated $f"; n=$((n + 1))
  done
  sync; umount "$MNT"; losetup -d "$LOOP"; LOOP=; rmdir "$MNT"; MNT=
  [ -z "$RBDDEV" ] || { rbd unmap "$RBDDEV"; RBDDEV=; }
  DONE=1
  if [ $n = 0 ]; then echo "VM $VMID is already up to date ($REF)."; else
    echo "VM $VMID: $n file(s) updated from $REF. The previous ones are in gbos/.pre-update/."; fi
  if [ "$st" != stopped ]; then qm start "$VMID" && echo "VM $VMID started."; fi
}

# Local directories first; network mounts are only used with --workdir (the stick stays there).
pick_workdir() {
  local d g best=0
  for d in /var/lib/vz /root $(awk '$1 == "path" {print $2}' /etc/pve/storage.cfg 2>/dev/null); do
    case $d in /mnt/pve/*) continue;; esac
    [ -d "$d" ] || continue
    g=$(free_gb "$d"); [ -n "$g" ] || continue
    if [ "$g" -ge $NEED_GB ] && [ "$g" -gt "$best" ]; then best=$g; WORKDIR=$d; fi
  done
}

fetch() { # url dest sha256
  mkdir -p "$(dirname "$2")"
  curl -fL --retry 5 --retry-delay 3 -C - -o "$2" "$1" || die "download failed: $1 (run again)"
  echo "$3  $2" | sha256sum -c --status || die "checksum mismatch: $1"
}

# $W/img.raw from Google's image and the repository.
build() {
  local v src=$W/src t=$W/tools p
  say "1/5 Repository ($REF) and tools"
  mkdir -p "$src" "$t/deb" "$t/root" "$t/bin"
  curl -fL --retry 5 -o "$W/src.tgz" "$REPO/archive/$REF.tar.gz" || die "cannot download $REPO ($REF)"
  tar -xzf "$W/src.tgz" -C "$src" --strip-components=1; rm "$W/src.tgz"
  cd "$t/deb"
  # _apt cannot write here (a harmless notice); on stale package lists refresh them once.
  if ! apt-get download mtools dosfstools busybox-static >/dev/null 2>"$t/apt.log"; then
    apt-get update >/dev/null 2>&1 || true
    apt-get download mtools dosfstools busybox-static >/dev/null 2>"$t/apt.log" || { cat "$t/apt.log" >&2; die "cannot download mtools/dosfstools/busybox-static (check the Debian repositories of this node)"; }
  fi
  for p in ./*.deb; do dpkg-deb -x "$p" "$t/root"; done
  cd "$src"
  mkdir -p kernel/out
  for p in bin usr/bin; do [ ! -f "$t/root/$p/busybox" ] || install -m755 "$t/root/$p/busybox" kernel/out/busybox; done
  [ -x kernel/out/busybox ] || die "busybox not found in its package"
  export PATH="$t/bin:$t/root/usr/bin:$t/root/usr/sbin:$t/root/bin:$t/root/sbin:$PATH"
  export MTOOLS_SKIP_CHECK=1
  # Versions and checksums have one home: build.sh and lapis/BUILD.
  for v in REL MODS MODS_SHA REL_FW FW FW_SHA REL_SWR SWR SWR_SHA REL_KSU KSU_APK KSU_APK_SHA KSUD KSUD_SHA; do
    p=$(grep -oE "(^|[ ;])$v=[^ ;]+" build.sh | head -1) || die "build.sh does not define $v"
    local "$v=${p#*=}"
  done
  local URL; URL=$(sed -n 's/^URL=//p' lapis/BUILD)

  say "2/5 Kernel modules, firmware, graphics driver"
  fetch "$REL/$MODS" "$W/dl/$MODS" "$MODS_SHA"; tar -xJf "$W/dl/$MODS" -C usb
  fetch "$REL_FW/$FW" "$W/dl/$FW" "$FW_SHA"; tar -xJf "$W/dl/$FW" -C usb
  fetch "$REL_SWR/$SWR" "$W/dl/$SWR" "$SWR_SHA"; tar -xJf "$W/dl/$SWR" -C usb
  fetch "$REL_KSU/$KSU_APK" usb/ksu/manager.apk "$KSU_APK_SHA"
  fetch "$REL_KSU/$KSUD" usb/ksu/ksud "$KSUD_SHA"; chmod 755 usb/ksu/ksud
  rm -rf "$W/dl"

  say "3/5 Google's OS image (7.7 GB from dl.google.com)"
  # A build ported from Google's delta OTA has no checksum of the zip ("none"); the partitions are always checked (lapis/parts.sha256).
  p=$(cut -d' ' -f1 lapis/recovery.zip.sha256)
  if [[ $p =~ ^[0-9a-f]{64}$ ]]; then fetch "$URL" lapis/recovery.zip "$p"
  else curl -fL --retry 5 --retry-delay 3 -C - -o lapis/recovery.zip "$URL" || die "download failed: $URL (run again)"; fi
  python3 tools/fetch_google_parts.py lapis/recovery.zip lapis/parts system_a vendor_a product_a system_ext_a system_dlkm_a vendor_dlkm_a
  sh tools/pin_parts.sh lapis/parts --check || die "Google's image does not hold the expected partitions (lapis/parts.sha256)"
  rm lapis/recovery.zip

  say "4/5 Building the image"
  # make_gbos86_image.sh runs its last step (FAT + GPT) in docker. This stand-in does the same step with the tools above,
  # straight into the image file, so the node needs neither docker nor a second copy of the data.
  cat > "$t/bin/docker" <<'SHIM'
#!/bin/bash
set -euo pipefail
cd "$GBOS_OUT"
S=$(echo *.stage); IMG=${S%.stage}.img
[ -d "$S/gbos" ] || { echo "no stage directory in $GBOS_OUT" >&2; exit 1; }
rm -rf "$GBOS_PARTS"
EFI=256 SYS=6144
rm -f "$IMG"; truncate -s $((EFI + SYS + 2))M "$IMG"
printf 'label: gpt\nstart=2048, size=%d, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="gbOS86 EFI"\nsize=%d, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="gbOS86"\n' $((EFI * 2048)) $((SYS * 2048)) | sfdisk -q "$IMG"
# Cluster sizes are explicit: mkfs.fat would take them from the whole file, and the EFI partition would not be valid FAT32.
mkfs.fat -F 32 -s 1 -n EFI --offset 2048 "$IMG" $((EFI * 1024)) >/dev/null
mkfs.fat -F 32 -s 8 -n GBOS --offset $(((1 + EFI) * 2048)) "$IMG" $((SYS * 1024)) >/dev/null
mcopy -s -i "$IMG@@1M" "$S"/efi/EFI ::/
mcopy -s -i "$IMG@@$((1 + EFI))M" "$S"/gbos/* ::/
mdir -i "$IMG@@$((1 + EFI))M" ::/gbos | grep -qi 'super *img' || { echo "the image has no super.img" >&2; exit 1; }
SHIM
  chmod 755 "$t/bin/docker"
  GBOS_OUT=$W/out GBOS_PARTS=$src/lapis/parts GBOS_IPU6_CAMERA_BRIDGE=0 sh tools/make_gbos86_image.sh --type standard "$W/out"
  mv "$W"/out/gbOS86-*.img "$W/img.raw"
}

main() {
  while [ $# -gt 0 ]; do
    case $1 in -y|--yes) YES=1; shift; continue;; -h|--help) echo "See $REPO/blob/main/tools/pve_install.sh"; exit 0;; esac
    [ $# -ge 2 ] || die "$1: unknown option, or its value is missing"
    case $1 in
      --vmid) VMID=$2;; --storage) STORAGE=$2;; --workdir) WORKDIR=$2;; --disk-size) SIZE=$2;; --cores) CORES=$2;;
      --memory) MEM=$2;; --bridge) BRIDGE=$2;; --name) NAME=$2;; --ref) REF=$2;; --detach) DETACH=1; VMID=$2;; --update) UPDATE=1; VMID=$2;;
      --build-only) BUILD_ONLY=$2;;
      *) die "unknown option $1";;
    esac
    shift 2
  done
  for c in curl tar xz python3 sfdisk dpkg-deb apt-get shasum; do command -v $c >/dev/null || die "missing '$c'"; done
  [ "$(uname -m)" = x86_64 ] || [ -n "$BUILD_ONLY" ] || die "this needs an x86-64 machine"
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP

  if [ -n "$BUILD_ONLY" ]; then
    mkdir -p "$BUILD_ONLY"; BUILD_ONLY=$(cd "$BUILD_ONLY" && pwd)
    W=$(mktemp -d "$BUILD_ONLY/gbos86-build.XXXXXX")
    build
    mv "$W/img.raw" "$BUILD_ONLY/gbOS86.img"; DONE=1
    say "Done: $BUILD_ONLY/gbOS86.img"; exit 0
  fi

  [ "$(id -u)" = 0 ] || die "run this as root on the Proxmox VE node"
  command -v qm >/dev/null || die "this is not a Proxmox VE node"
  [ -z "$DETACH" ] || { DONE=1; detach; exit 0; }
  [ -z "$UPDATE" ] || { update; exit 0; }
  case $(pveversion 2>/dev/null) in pve-manager/[1-8].*) die "Proxmox VE 9 or newer is needed (busybox)";; esac
  grep -m1 -qw avx2 /proc/cpuinfo || die "this CPU has no AVX2: Google's OS cannot run"

  if [ $YES = 0 ]; then { exec 3</dev/tty; } 2>/dev/null || die "no terminal: add -y"; fi
  [ -n "$VMID" ] || VMID=$(pvesh get /cluster/nextid)
  [[ $VMID =~ ^[0-9]+$ ]] || die "bad VM number: $VMID"
  if [ -e "/etc/pve/qemu-server/$VMID.conf" ] || ls /etc/pve/nodes/*/{qemu-server,lxc}/"$VMID.conf" >/dev/null 2>&1; then die "VM $VMID already exists"; fi
  local st; st=$(pvesm status --content images | awk 'NR > 1 && $3 == "active" {print $1, $2, int($6 / 1048576)}')
  [ -n "$st" ] || die "no active storage for VM disks (pvesm status)"
  local a i
  if [ -z "$STORAGE" ]; then
    local def; if grep -q '^local-lvm ' <<<"$st"; then def=local-lvm; else def=$(sort -k3 -n -r <<<"$st" | head -1 | cut -d' ' -f1); fi
    if [ $YES = 0 ] && [ "$(wc -l <<<"$st")" -gt 1 ]; then
      printf '\nStorage for the VM disk:\n'
      awk -v d="$def" '{printf "  %d) %-16s %-8s %6d GB free%s\n", NR, $1, $2, $3, $1 == d ? "   [default]" : ""}' <<<"$st"
      while :; do
        read -r -p "Number [default: $def]: " a <&3 || die "no terminal: add -y"
        [ -n "$a" ] || { STORAGE=$def; break; }
        i=; if [[ $a =~ ^[0-9]{1,3}$ ]]; then i=$(awk -v n="$((10#$a))" 'NR == n {print $1}' <<<"$st"); fi
        [ -z "$i" ] || { STORAGE=$i; break; }
        echo "  Type one of the numbers above."
      done
    else STORAGE=$def; fi
  fi
  if [ -z "$SIZE" ] && [ $YES = 0 ]; then
    while :; do
      read -r -p "VM disk size in GB [default: 64]: " SIZE <&3 || die "no terminal: add -y"
      SIZE=${SIZE:-64}
      if [[ $SIZE =~ ^[1-9][0-9]{0,4}$ ]] && [ "$SIZE" -ge 32 ]; then break; fi
      echo "  Type a number of 32 or more."
    done
  fi
  SIZE=${SIZE:-64}
  [[ $SIZE =~ ^[1-9][0-9]{0,4}$ ]] || die "bad disk size: $SIZE"
  local type sfree; read -r _ type sfree < <(grep "^$STORAGE " <<<"$st") || die "no active storage '$STORAGE' for VM disks (pvesm status)"

  local dest=/var/lib/vz/images/$VMID
  [ ! -e "$dest" ] && [ ! -L "$dest" ] || die "$dest already exists: use another --vmid"
  local where block=0
  if [ -n "$WORKDIR" ]; then
    [ -d "$WORKDIR" ] || die "no directory $WORKDIR"
    [ "$(free_gb "$WORKDIR")" -ge $NEED_GB ] || die "$WORKDIR has only $(free_gb "$WORKDIR") GB free; $NEED_GB are needed"
  else pick_workdir; fi
  if [ -n "$WORKDIR" ]; then where="$WORKDIR ($(free_gb "$WORKDIR") GB free)"
  else
    case $type in lvm|lvmthin|zfspool) ;; *) die "no local directory has $NEED_GB GB free: pass --workdir DIR";; esac
    [ "$sfree" -ge $((NEED_GB + 10)) ] || die "neither a local directory nor $STORAGE ($sfree GB free) has room: pass --workdir DIR or --storage NAME"
    block=1; where="a temporary disk on $STORAGE ($sfree GB free)"
  fi

  cat <<INFO

  VM           $VMID, $CORES cores, $MEM MB memory, network $BRIDGE
  VM disk      $SIZE GB on $STORAGE ($type, $sfree GB free)
  Build in     $where
  Download     about 8 GB (Google's OS image from dl.google.com, the rest from GitHub)
INFO
  if [ $YES = 0 ]; then
    read -r -p "Continue? [y/N] " a <&3 || die "no terminal: add -y"
    case $a in y|Y|yes) ;; *) exit 1;; esac
  fi

  if [ $block = 1 ]; then
    WORKVOL=$STORAGE:vm-$VMID-disk-90
    pvesm alloc "$STORAGE" "$VMID" "vm-$VMID-disk-90" $((NEED_GB + 2))G --format raw >/dev/null || { WORKVOL=; die "cannot make a temporary disk on $STORAGE"; }
    local dev; dev=$(pvesm path "$WORKVOL"); udevadm settle 2>/dev/null || true
    [ -b "$dev" ] || die "no block device $dev"
    mkfs.ext4 -q -F -m 0 "$dev"
    MNT=$(mktemp -d /run/gbos86.XXXXXX); mount -o discard "$dev" "$MNT"; WORKDIR=$MNT
  fi
  W=$(mktemp -d "$WORKDIR/gbos86-build.XXXXXX")
  build

  say "5/5 Creating VM $VMID"
  cd "$W"; rm -rf "$W/out"
  local create=$W/src/tools/pve_create_vm.sh
  # pve_create_vm.sh copies the image to /var/lib/vz/images/VMID: send that to the work directory when it is elsewhere.
  if [ "$(stat -c %d "$WORKDIR")" != "$(stat -c %d /var/lib/vz)" ]; then
    local keep=$WORKDIR/gbos86-$VMID; mkdir "$keep" || die "$keep already exists"
    LINK=$dest; mkdir -p /var/lib/vz/images; ln -s "$keep" "$LINK"
  fi
  STICK=$dest/gbos-stick.raw; [ -z "$LINK" ] || STICK=$(readlink "$LINK")/gbos-stick.raw
  CREATED=1
  bash "$create" --vmid "$VMID" --gpu virtio --image "$W/img.raw" --storage "$STORAGE" --disk-size "$SIZE" \
    --cores "$CORES" --memory "$MEM" --bridge "$BRIDGE" ${NAME:+--name "$NAME"} >"$W/create.log" 2>&1 || { cat "$W/create.log" >&2; die "creating the VM failed"; }
  if [ $block = 1 ]; then
    # The work disk goes away: the stick moves to a disk of its own.
    local bytes args sdev; bytes=$(stat -c %s "$STICK")
    pvesm alloc "$STORAGE" "$VMID" "vm-$VMID-disk-91" "$((bytes / 1024))" --format raw >/dev/null
    STICKVOL=$STORAGE:vm-$VMID-disk-91; sdev=$(pvesm path "$STICKVOL"); udevadm settle 2>/dev/null || true
    [ -b "$sdev" ] || die "no block device $sdev"
    dd if="$STICK" of="$sdev" bs=4M conv=fsync status=none
    cmp -n "$bytes" "$STICK" "$sdev" || die "the stick was not copied correctly"
    args=$(qm config "$VMID" | sed -n 's/^args: //p')
    qm set "$VMID" --args "${args/"file=$dest/gbos-stick.raw"/"file=$sdev"}" --description "gbOS86 (virtio). Install-target serial: GBOSVM$VMID. gbstick-storage=$STORAGE" >/dev/null
    qm config "$VMID" | grep -qF "file=$sdev," || die "could not point VM $VMID at the stick"
    rm -f "$STICK"; rmdir "$(dirname "$STICK")"
  fi
  DONE=1
  cat <<INFO

VM $VMID is ready.

  1. Start it:   qm start $VMID      (then open its Console in the web UI)
  2. Install:    choose the install entry and type the disk serial:  GBOSVM$VMID
  3. Afterwards, shut the VM down and remove the installer stick:
     bash -c "\$(curl -fsSL https://raw.githubusercontent.com/nveloper/PVE-GoogleBookOS/main/tools/pve_install.sh)" _ --detach $VMID
INFO
}

main "$@"
