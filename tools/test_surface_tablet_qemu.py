#!/usr/bin/env python3
"""Tablet mode and motion sensors of the Surface Pro 5 in a virtual machine: the real kernel with its Type Cover, HID sensor hub and
input drivers, and the real switch program (tabletsw/tablet-switch.c), with a pretend cover, lid and sensor hub
(tools/fake_surface_hid.c).

  python3 tools/test_surface_tablet_qemu.py MODULES [KERNEL]

MODULES  directory with the HID sensor modules (*.ko, searched recursively) that belong to KERNEL
KERNEL   default usb/out/BOOTX64.EFI

Checked: the state for every position of the cover, also when it is attached, taken off, or gone for a moment as after a wake-up, or
moved without a word (as while the machine sleeps); that a closed cover is laptop state; that nothing else hears the cover's own switch; what the sensor driver's code finds.
Not checked: Android (its policy, the sensor HAL's data path), the real cover and sensors, suspend.
Needs gcc, a static busybox and qemu-system-x86_64. The full output stays in /tmp/surface-tablet-qemu.log (LOG=...).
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

SENSOR_MODULES = ("hid-sensor-hub", "hid-sensor-iio-common", "hid-sensor-trigger", "hid-sensor-accel-3d", "hid-sensor-gyro-3d",
                  "hid-sensor-als")

# (name, commands for the pretend machine, seconds to wait, word expected in the state file, switch expected)
STEPS = [
    ("no cover", "", 0, "detached", 1),
    ("attached", "cover flat", 3, "attached", 0),
    ("folded back", "cover folded", 3, "folded", 1),
    ("unfolded", "cover flat", 3, "attached", 0),
    ("closed", "cover closed;SLEEP 0.3;lid closed", 4, "attached", 0),
    ("opened", "lid open;SLEEP 0.3;cover flat", 3, "attached", 0),
    ("gone for a moment", "cover off;SLEEP 1;cover flat", 4, "attached", 0),
    ("just taken off", "cover off", 1, "attached", 0),
    ("taken off", "", 3, "detached", 1),
    ("attached folded back", "cover folded", 3, "folded", 1),
    ("taken off again", "cover off", 4, "detached", 1),
    ("attached closed", "lid closed;cover closed", 3, "attached", 0),
    ("moved unnoticed, then opened", "cover flat unnoticed;SLEEP 0.3;lid open", 3, "attached", 0),
    ("closed again", "cover closed;SLEEP 0.3;lid closed", 2, "attached", 0),
    ("moves while it is asked", "cover flat when asked;lid open", 3, "attached", 0),
    ("opened slowly", "cover closed;SLEEP 0.3;lid closed;SLEEP 1;lid open", 3, "attached", 0),
    ("all the way around", "cover folded unnoticed", 3, "folded", 1),
    ("back", "cover flat", 2, "attached", 0),
]


def init_script():
    lines = [r"""#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mount -t proc p /proc; mount -t sysfs s /sys; mount -t tmpfs t /tmp
mkdir -p /dev/input
mdev -s; uevent mdev &	# this kernel has no devtmpfs
echo; echo "MARK start"	# after what the firmware left on the line
for m in /ko/*.ko; do insmod $m || echo "MARK insmod $m failed"; done
mkfifo /tmp/c; fake_surface_hid run /tmp/c > /tmp/fake.txt 2>&1 &
sleep 0.5; echo "lid open" > /tmp/c; sleep 0.5
tablet-switch /tmp/cover > /tmp/switch.txt 2>&1 &
sleep 4"""]
    for name, commands, wait, _, _ in STEPS:
        for c in filter(None, commands.split(";")):
            lines.append("sleep " + c.split()[1] if c.startswith("SLEEP") else "echo '%s' > /tmp/c" % c)
        lines.append("sleep %d; echo \"STEP %s: $(cat /tmp/cover)\"; fake_surface_hid switches" % (wait, name))
    lines.append(r"""echo hub > /tmp/c; sleep 3
list_hid_sensors 2>/dev/null
for d in /sys/bus/iio/devices/iio:device*; do echo "IIO $(cat $d/name)"; done
# While another program holds the cover's switch, a second reader gets nothing.
for e in /sys/class/input/event*; do
  case "$(cat $e/device/name)" in *Cover*Switch) n=/dev/input/${e##*/};; esac
done
cat $n > /tmp/heard & sleep 1; echo "cover folded" > /tmp/c; sleep 2
echo "HEARD $n $(wc -c < /tmp/heard)"
kill -0 $(pidof tablet-switch) && echo "MARK still running"
echo "LOG switch"; cat /tmp/switch.txt; echo "LOG fake"; cat /tmp/fake.txt
echo "DMESG"; dmesg | grep -iE 'BUG:|WARNING:|Oops|Call Trace|hid-multitouch|hid-sensor'
echo "MARK end"
poweroff -f
""")
    return "\n".join(lines)


def build_initramfs(modules, tmp):
    def cc(compiler, out, *args):
        subprocess.run([compiler, "-O2", "-static", "-o", str(tmp / out), *args], check=True)
        return (0o755, (tmp / out).read_bytes())
    trogdor = ROOT / "sensors/trogdor"
    put = {
        "init": (0o755, init_script().encode()),
        "bin/busybox": (0o755, pathlib.Path(shutil.which("busybox")).read_bytes()),
        "bin/fake_surface_hid": cc("gcc", "fake", str(ROOT / "tools/fake_surface_hid.c")),
        "bin/tablet-switch": cc("gcc", "switch", str(ROOT / "tabletsw/tablet-switch.c")),
        "bin/list_hid_sensors": cc("g++", "list", "-std=c++17", "-w", "-I" + str(trogdor / "tests/include"), "-I" + str(trogdor),
                                   str(ROOT / "tools/list_hid_sensors.cpp"), str(trogdor / "iio_utils.cpp")),
    }
    for i, name in enumerate(SENSOR_MODULES):
        found = sorted(pathlib.Path(modules).rglob(name + ".ko"))
        if not found:
            sys.exit("no %s.ko in %s" % (name, modules))
        put["ko/%d-%s.ko" % (i, name)] = (0o644, found[0].read_bytes())
    dirs = {"proc", "sys", "dev", "tmp"}
    for name in put:
        dirs.update(str(p) for p in pathlib.PurePosixPath(name).parents if str(p) != ".")
    files = [(d, 0o40755, b"") for d in sorted(dirs)]
    files.append(("dev/console", 0o20600, b""))
    files += [(n, 0o100000 | mode, data) for n, (mode, data) in put.items()]
    image = tmp / "rd.cpio"
    image.write_bytes(q.cpio(files))
    return image


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    kernel = sys.argv[2] if len(sys.argv) > 2 else str(ROOT / "usb/out/BOOTX64.EFI")
    with tempfile.TemporaryDirectory() as t:
        image = build_initramfs(sys.argv[1], pathlib.Path(t))
        cmd = ["qemu-system-x86_64", "-machine", "q35", "-cpu", "Skylake-Client", "-m", "1024", "-smp", "2", "-nographic",
               "-no-reboot", "-nic", "none", "-smbios",
               "type=1,manufacturer=Microsoft Corporation,product=Surface Pro,sku=Surface_Pro_1796", "-kernel", kernel,
               "-initrd", str(image), "-append", "console=ttyS0 8250.nr_uarts=1 panic=-1 loglevel=3 rdinit=/init"]
        log = pathlib.Path(os.environ.get("LOG", "/tmp/surface-tablet-qemu.log"))
        with log.open("wb") as f:
            try:
                subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, timeout=300)
            except subprocess.TimeoutExpired:
                print("the machine did not finish in 5 minutes")
    out = log.read_text(errors="replace").replace("\r\n", "\n")

    failed = []

    def check(name, ok, detail=""):
        print(("ok    " if ok else "FAIL  ") + name + (": " + str(detail) if detail != "" else ""))
        if not ok:
            failed.append(name)

    for name, _, _, word, switch in STEPS:
        m = re.search(r"^STEP %s: (.*)\n((?:SW .*\n)*)" % re.escape(name), out, re.M)
        ours = re.search(r"^SW gbOS Tablet Mode Switch tablet (\d)", m[2], re.M) if m else None
        check(name, bool(ours) and m[1] == word and int(ours[1]) == switch, (m[1], ours[0]) if ours else "no answer")
    # The name in Android's exclude list (usb/hook.sh) is the one that the kernel gives to the cover's switch.
    name = re.search(r'device name="([^"]*Cover[^"]*)"', (ROOT / "usb/hook.sh").read_text())[1]
    check("the cover's switch has the name that hook.sh excludes", "SW %s tablet 1" % name in out, name)
    heard = re.search(r"^HEARD (\S+) (\d+)", out, re.M)
    check("the cover's switch is taken", bool(heard) and heard[2] == "0", heard and heard[0])
    changes = re.findall(r" (detached|folded|attached): (?:tablet|laptop)$", out[out.find("LOG switch"):], re.M)
    want = ["detached", "attached", "folded", "attached", "detached", "folded", "detached", "attached", "folded", "attached",
            "folded"]
    check("no other changes", changes == want, " ".join(changes))
    check("this machine is known", "PROFILE 1" in out)
    for sensor, scale in (("accel_3d", 0.00980665), ("gyro_3d", 0.0001745)):
        m = re.search(r"^SENSOR %s layout (\d) rate (\S+) scale (\S+)" % sensor, out, re.M)
        check(sensor, bool(m) and m[1] == "1" and float(m[2]) == 10 and abs(float(m[3]) / scale - 1) < 0.01, m and m[0])
    check("light sensor", "IIO als" in out)
    check("no kernel problem", not re.search(r"BUG:|WARNING:|Oops|Call Trace", out))
    check("machine reached the end", "MARK still running" in out and "MARK end" in out and "failed" not in out)
    print("SURFACE_TABLET_QEMU_TEST_" + ("FAIL" if failed else "PASS"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
