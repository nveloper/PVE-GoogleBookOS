# Surface runtime files

For the Surface Laptop 7 (Intel Lunar Lake) and the Surface Pro 5 (2017, [docs/surface-pro-5.md](../../docs/surface-pro-5.md)).

Copied to the stick as `gbos/surface/` (and by the installer to the internal disk).

| File | What |
|---|---|
| `iptsd-run.sh` | started by the `gbos_iptsd` service in `hook.sh`; finds the hidraw node of the Surface Laptop 7's touchpad (045E:0C9F) or the Surface Pro 5's touchscreen (1B96:001F) and keeps `iptsd` running on it. Exits by itself on other laptops. |
| `iptsd-surface-pro-5.conf` | size and orientation of the Surface Pro 5 touchscreen |
| `iptsd.conf` | Surface Laptop 7: touchpad calibration for the alex-lentz iptsd fork + LiftGraceMs patch |
| `Vendor_045e_Product_0c9f.idc` | Android Input Device Configuration for the virtual multitouch uinput touchpad device |
| `surface-camera.sh` | started by the `gbos_camera` service in `hook.sh`. Surface Laptop 7: loads v4l2loopback, sets up fake UVC sysfs node, and starts `surface-webcam`. Surface Pro 5 and Latitude 7320: runs `installer/bin/ipu6-camera-bridge.sh` when `CAMERA_BRIDGE=1` |
| `fake_uvc_desc.bin` | UVC binary descriptors presented to Android USB camera HAL |
| `sleep-guard.sh` | started by the `gbos_sleep_guard` service in `hook.sh`; monitors lid state, prevents s2idle freezes, and manages power profiles. Made for the Surface Laptop 7; every Surface except the Surface Pro 5 runs it (`SLEEP_GUARD` in `gbos.cfg` changes that) |
| `sleep-log.sh` | started by the `gbos_sleep_log` service in `hook.sh` on every Surface that runs without the sleep guard; only watches, and writes to `logs/boot-N/sleep.txt` how long the machine slept, how much of that in S0ix, what woke it and the battery used |
| `tablet-switch` | Surface Pro 5: started by the `gbos_tablet_switch` service in `hook.sh`; watches the Type Cover and tells Android, through a switch of its own, when the machine is used as a tablet. Log: `logs/boot-N/tablet-switch.txt`. Built from [`tabletsw/tablet-switch.c`](../../tabletsw/tablet-switch.c) by `tabletsw/build.sh` (Android NDK r27d) |
| `android.hardware.sensors@2.1-trogdor-subhal.so` | Surface Pro 5: the motion sensor driver for Android, used instead of Google's (`SENSOR_HAL` in `gbos.cfg`). Built from [`sensors/trogdor/`](../../sensors/trogdor/README.md) by its `build_compact.py`; contains no Google code beyond the Apache-2.0 sources named there |
| `iptsd`, `iptsd-check-device` | static binaries, **not committed**: built by `tools/build_surface_tools.sh`, which `build.sh` runs when they are missing (alex-lentz/iptsd, a fork of linux-surface/iptsd with Surface Laptop 7 support, plus `tools/iptsd/0004-...patch`) |
| `surface-webcam` | static binary, **not committed**: built from `kernel/surface-webcam.c` by `tools/build_surface_tools.sh`. Bridges raw IPU7 CSI-2 sensor to v4l2loopback with dynamic scaling, center crop (4:3 / 16:9), and on-demand sensor power gating |

Credit: the iptsd fork is alex-lentz's; the calibration, the `LiftGraceMs` patch and touchpad research come from nierdal's write-up in linux-surface/linux-surface issue #1710.
