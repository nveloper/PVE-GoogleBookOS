# Surface patches

Kernel patches for the Surface Pro 5 (2017). Most also help its siblings with the same parts (Surface Pro 4 and 6, Book 1 and 2,
Laptop 1 and 2). `apply.sh` applies them in order; `kernel/build_kernel.sh` runs it.

| Patch | For |
|---|---|
| `0001-mwifiex.patch` | Marvell Wi-Fi and Bluetooth: S0ix, firmware crashes after suspend |
| `0002-ipts.patch` | Touchscreen and pen |
| `0003-surface-typecover.patch` | Tablet mode switch and backlight of the Type Cover |
| `0004-ipu3.patch` | IPU3 cameras: IOMMU, focus motor |
| `0005-ov8865-ov5693-mode.patch` | Camera sensors: resolution changes reach the sensor |
| `0006-mwifiex-wlan0.patch` | Marvell Wi-Fi: the interface is `wlan0`, the name Android looks for |
| `0007-ipu3-cio2-each-sensor.patch` | IPU3 cameras: one sensor that fails no longer disables the others |

`0001` to `0004` come from [linux-surface](https://github.com/linux-surface/linux-surface) (commit `b9c7ea7`, `patches/6.18/`). Each file
names its authors and says what was changed here. All are GPL-2.0, like the kernel.

The other linux-surface patches are left out on purpose: they are for other models (Surface 3, Go, AMD models, Pro 9, Laptop Studio 2).
