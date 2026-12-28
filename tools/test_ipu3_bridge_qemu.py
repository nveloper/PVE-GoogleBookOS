#!/usr/bin/env python3
"""The Surface Pro 5 camera route in a virtual machine: the real launcher (usb/installer/bin/ipu6-camera-bridge.sh), bridge,
v4l2loopback and kernel, with a pretend IPU3 (tools/fake_ipu3.c) in place of the camera hardware and a reader
(tools/read_camera.c) in place of an app.

  python3 tools/test_ipu3_bridge_qemu.py FAKE_IPU3.KO [KERNEL]

FAKE_IPU3.KO  tools/fake_ipu3.c built against KERNEL's source (in the gbos-kbuild container: a directory with it and
              "obj-m := fake_ipu3.o", then make -C /build/src O=/build/out ... M=<directory> modules)
KERNEL        default usb/out/BOOTX64.EFI

Checked: both cameras stream; colours and orientation (the rear delivers the bottom row first); exposure settles, also after the
light changes; the rear finds its focus; the sensors stop when no app reads and start again; then the machine suspends
(the kernel's suspend test mode: every device, but no idle phase, whose wake-up QEMU does not deliver) and the cameras
work after it. Not checked: the GPU converter, the real sensors and receiver, Android's camera HAL.
Needs gcc, a static busybox and qemu-system-x86_64. The full output stays in /tmp/ipu3-bridge-qemu.log (LOG=...).
"""
import importlib.util
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("q", ROOT / "kernel/isa_emu_test/run_isa_qemu.py")
q = importlib.util.module_from_spec(spec)
spec.loader.exec_module(q)

INIT = r"""#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mount -t proc p /proc; mount -t sysfs s /sys; mount -t tmpfs t /data
mkdir -p /data/local/tmp /tmp
mdev -s; while sleep 1; do mdev -s; done &	# this kernel has no devtmpfs
insmod /fake_ipu3.ko || echo "MARK insmod failed"
F=/sys/module/fake_ipu3/parameters
L=/postinstall/gbos/logs/boot-1
mark() { echo "MARK $(cut -d' ' -f1 /proc/uptime) $* streams=$(cat $F/streams)"; }
wait_streams() { n=0; while [ "$(cat $F/streams)" != "$1" ] && [ $n -lt "$2" ]; do sleep 1; n=$((n + 1)); done; }
# As hook.sh without an Intel GPU: a changed copy of the camera table is mounted, and its source is deleted after that.
I=/vendor/etc/camera/internal_usb_camera_info.txtpb
sed 's/true/false/' $I > /tmp/info; mount -o bind /tmp/info $I; rm /tmp/info
mark start
sh /postinstall/gbos/installer/bin/ipu6-camera-bridge.sh 1 &
n=0; while ! grep -q '^Bridge ready' $L/camera-bridge-setup.txt 2>/dev/null && [ $n -lt 60 ]; do sleep 1; n=$((n + 1)); done
mark launcher
wait_streams 0 40; mark idle
read_camera /dev/video64 12; mark front
read_camera /dev/video65 35; mark rear	# long enough for the focus scan (over 12 s here) and the exposure after it
echo 240 > $F/light
read_camera /dev/video65 30; mark light
wait_streams 0 40; mark idle-again
echo platform > /sys/power/pm_test	# all devices suspend, 5 s later they resume
if echo freeze > /sys/power/state; then mark suspended; else mark suspend-failed; fi
echo "SUSPEND success=$(cat /sys/power/suspend_stats/success) fail=$(cat /sys/power/suspend_stats/fail)"
read_camera /dev/video64 12 > /tmp/a & read_camera /dev/video65 32 > /tmp/b & wait $!; sleep 1
cat /tmp/a /tmp/b; mark both
for f in $L/camera-bridge-*.txt; do echo "LOG ${f##*/}"; cat $f; done
echo "FACING $(grep -c 'FACING_BACK' $I) $(head -n 1 $I)"
echo "UEVENT $(cat /sys/class/video4linux/video65/device/uevent | tr '\n' ' ')"
echo "DMESG"; dmesg | grep -iE 'fake-ipu3|BUG:|WARNING:|Oops|Call Trace'
echo "MARK end"
poweroff -f
"""


def build_initramfs(fake_ko, tmp):
    reader = tmp / "read_camera"
    subprocess.run(["gcc", "-O2", "-static", "-o", str(reader), str(ROOT / "tools/read_camera.c")], check=True)
    cfg = (ROOT / "usb/gbos.cfg").read_text().replace("CAMERA_BRIDGE=0", "CAMERA_BRIDGE=1")
    put = {
        "init": (0o755, INIT.encode()),
        "bin/busybox": (0o755, pathlib.Path(shutil.which("busybox")).read_bytes()),
        "bin/read_camera": (0o755, reader.read_bytes()),
        "fake_ipu3.ko": (0o644, pathlib.Path(fake_ko).read_bytes()),
        "postinstall/gbos/gbos.cfg": (0o644, cfg.encode()),
        "vendor/etc/camera/internal_usb_camera_info.txtpb": (0o644, b"use_hardware_jpeg_decoder: true\n"),
    }
    for name in ("installer/bin/ipu6-camera-bridge.sh", "installer/bin/ipu3/ipu6-loopback", "kmod/v4l2loopback.ko",
                 "surface/latitude_fake_uvc_desc-1280x720.bin", "surface/latitude_rear_fake_uvc_desc-1280x720.bin"):
        put["postinstall/gbos/" + name] = (0o755, (ROOT / "usb" / name).read_bytes())
    dirs = {"proc", "sys", "dev", "data", "tmp"}
    for name in put:
        dirs.update(str(p) for p in pathlib.PurePosixPath(name).parents if str(p) != ".")
    files = [(d, 0o40755, b"") for d in sorted(dirs)]
    files.append(("dev/console", 0o20600, b""))
    files += [(n, 0o100000 | mode, data) for n, (mode, data) in put.items()]
    image = tmp / "rd.cpio"
    image.write_bytes(q.cpio(files))
    return image


def pictures(out, device):
    """[(fps, [six (y, u, v)])] of one reader run, in order."""
    rows = []
    for m in re.finditer(r"^READ " + device + r" ([\d.]+) fps top (.*) body (.*?)\r?$", out, re.M):
        rows.append((float(m[1]), [tuple(int(v) for v in p.split("/")) for p in (m[2] + " " + m[3]).split()]))
    return rows


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    kernel = sys.argv[2] if len(sys.argv) > 2 else str(ROOT / "usb/out/BOOTX64.EFI")
    with tempfile.TemporaryDirectory() as t:
        image = build_initramfs(sys.argv[1], pathlib.Path(t))
        cmd = ["qemu-system-x86_64", "-machine", "q35", "-cpu", "Skylake-Client", "-m", "1536", "-smp", "4", "-nographic",
               "-no-reboot", "-nic", "none", "-smbios",
               "type=1,manufacturer=Microsoft Corporation,product=Surface Pro,sku=Surface_Pro_1796", "-kernel", kernel,
               "-initrd", str(image), "-append", "console=ttyS0 8250.nr_uarts=1 panic=-1 loglevel=3 rdinit=/init"]
        log = pathlib.Path(os.environ.get("LOG", "/tmp/ipu3-bridge-qemu.log"))
        with log.open("wb") as f:
            try:
                subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, timeout=360)
            except subprocess.TimeoutExpired:
                print("the machine did not finish in 6 minutes")
    out = log.read_text(errors="replace").replace("\r\n", "\n")

    failed = []

    def check(name, ok, detail=""):
        print(("ok    " if ok else "FAIL  ") + name + (": " + str(detail) if detail != "" else ""))
        if not ok:
            failed.append(name)

    marks = {m[2]: (float(m[1]), int(m[3])) for m in re.finditer(r"^MARK ([\d.]+) (\S+) streams=(\d+)", out, re.M)}
    check("launcher ready", "Bridge ready" in out, marks.get("launcher"))
    for name in ("idle", "idle-again"):
        check("sensors stopped (%s)" % name, marks.get(name, (0, 9))[1] == 0, marks.get(name))
    # Reader runs, told apart by the "done" lines.
    runs = re.split(r"^READ \S+ done.*$", out, flags=re.M)
    front, rear, light = (pictures(runs[i], d) if len(runs) > i else [] for i, d in
                          ((0, "/dev/video64"), (1, "/dev/video65"), (2, "/dev/video65")))
    after = out[out.find("SUSPEND "):] if "SUSPEND " in out else ""
    for name, rows in (("front", front), ("rear", rear), ("rear, more light", light),
                       ("front after suspend", pictures(after, "/dev/video64")),
                       ("rear after suspend", pictures(after, "/dev/video65"))):
        if not rows:
            check(name + ": pictures", False)
            continue
        fps, p = rows[-1]
        red, green, blue = p[3:]
        check(name + ": picture", all(40 < v[0] < 235 for v in p[:3]) and all(v[0] > 15 for v in p[3:]), rows[-1])
        # Red on the left, blue on the right: the picture is the right way round; the white band is at the top.
        check(name + ": colours and orientation", red[2] > 145 and red[2] > blue[2] + 30 and blue[1] > 145 and
              blue[1] > red[1] + 30 and green[1] < 125 and green[2] < 125 and p[1][0] > p[4][0], p[3:])
        last = [r[1][1][0] for r in rows[-3:]]
        check(name + ": brightness settled", max(last) - min(last) <= 6, last)
    focus = [int(v) for v in re.findall(r"^af: focus at (\d+)", out, re.M)]
    check("rear focus (the scene is sharp at 700)", bool(focus) and all(abs(v - 700) <= 32 for v in focus), focus)
    check("suspend", "SUSPEND success=1 fail=0" in out, out[out.find("SUSPEND "):][:30].strip())
    check("rear listed as the back camera", "FACING 1 use_hardware_jpeg_decoder: false" in out and "PRODUCT=1209/1/100" in out)
    check("no kernel or launcher problem", not re.search(r"BUG:|WARNING:|Oops|Call Trace|^ERROR", out[out.find("LOG "):], re.M))
    check("machine reached the end", "MARK end" in out)
    print("IPU3_BRIDGE_QEMU_TEST_" + ("FAIL" if failed else "PASS"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
