# PVE-GoogleBookOS

**English** | [한국어](README.ko.md)

Run Google's **Googlebook OS** (the `lapis` Android desktop build) in a **Proxmox VE virtual machine**.
Derived from gbOS86, which targets ordinary x86 laptops; the laptop boot code is still included.

This is an independent project, not affiliated with Google. The OS image is not in this repository: the build downloads
Google's public recovery image. `usb/patched/` and `usb/libkm_compat.so` are modified Google libraries; Google's terms apply to them.

## Status (2026-12-03, kernel #68, modules r7)

| Item | Status |
|---|---|
| Live boot on PVE 9.2.3 (`vga: virtio`) | Confirmed |
| Web console colours | Confirmed (red/blue swap fixed) |
| Screen stays on | Confirmed |
| Web console mouse | Works, but relative (the cursor drifts) |
| Display speed | Slow: CPU rendering |
| Boot after installing to the virtual disk | QEMU only; not confirmed on PVE |
| Intel/AMD GPU passthrough, GVT-g | Not confirmed |
| Kernel #68 on a real laptop | Not confirmed (earlier kernels: [laptop list](docs/details.md#tested-laptops)) |

## Requirements

- **PVE node:** a CPU with AVX2, UEFI (OVMF), Secure Boot off, at least 8 GB of VM memory
- **Node disk:** **about 14 GB** in `/root` and `/var/lib/vz` for the image and its copy, plus 64 GB of storage for the VM disk
- **Build computer:** macOS or Linux, Docker, Python 3, about 35 GB free

## Install

### 1. Build the image

```sh
git clone https://github.com/nveloper/PVE-GoogleBookOS && cd PVE-GoogleBookOS
./build.sh --standard
```

The result is `dist/gbOS86-YYYYMMDD.img`.

- If the fingerprint HAL step stops because `gbos-erofs`, `gbos-kbuild` or `gbos-ksrc` is missing: `GBOS_FINGERPRINT=0 ./build.sh --standard` skips it and uses the committed file (only the Latitude 7320 needs it). To build it, prepare them first (several GB of downloads):
  ```sh
  docker build -t gbos-erofs tools/erofs-docker
  docker build -t gbos-kbuild kernel/docker
  sh kernel/fetch_kernel_sources.sh
  ```
- With colima on macOS, a checkout outside your home folder must be shared: `colima start --mount PATH:w`.
- Delete an older `usb/modules` before building. The kernel and modules must come from the same build.

### 2. Copy to PVE (build computer)

```sh
scp dist/gbOS86-YYYYMMDD.img tools/pve_create_vm.sh root@NODE_IP:/root/
```

### 3. Create and start the VM (PVE node)

```sh
bash /root/pve_create_vm.sh --vmid 212 --gpu virtio --image /root/gbOS86-YYYYMMDD.img
qm start 212
```

In the web UI's **Console**, choose live (1) or install (2). Live data is lost at power-off.
The installer asks for the disk serial: `GBOSVM212` (it follows the VM ID).

### 4. Detach the image after installing

Shut the VM down, then run:

```sh
bash /root/pve_create_vm.sh --vmid 212 --detach-stick
```

## VM settings (`gbos.cfg`)

| Setting | Meaning |
|---|---|
| `VIRTIO_XBGR=0` | Turn off the virtio colour-order fix |
| `VM_SCREEN_OFF=1` | Keep Android's automatic screen-off |
| `VM_SUSPEND=1` | Allow the VM to suspend |
| `RESOLUTION=1280x720` | Lower the resolution to reduce CPU load |

## Warnings

- Installing can **erase the whole target disk**. On a real PC, try live mode first.
- SELinux is permissive and the security services are software stand-ins. Do not treat this as a secure device.

## Documentation

| Document | Contents |
|---|---|
| [docs/proxmox-ve.md](docs/proxmox-ve.md) | PVE settings, GPU passthrough, troubleshooting (Korean) |
| [docs/surface-pro-5.md](docs/surface-pro-5.md) | Surface Pro 5 (2017) support: status, build, remaining work (Korean) |
| [docs/details.md](docs/details.md) | How it works, laptops, disk install, building from scratch |
| [docs/system-update.md](docs/system-update.md) | System updates |
| [porting.md](porting.md) | Moving to a new Google build |
| [HANDOFF.md](HANDOFF.md) | Engineering log |

## Origin

Derived from [gbos-x86](https://github.com/linuxkid473/gbos-x86) (gbOS86).
