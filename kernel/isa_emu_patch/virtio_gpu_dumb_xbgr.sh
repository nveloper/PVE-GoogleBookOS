#!/bin/sh
# virtio-gpu without blob resources (Proxmox VE `vga: virtio`, docs/proxmox-ve.md): red and blue are swapped in Android.
# virtio_gpu_mode_dumb_create() makes every dumb buffer a B8G8R8X8 host resource, and the non-blob scanout does not pass the
# framebuffer format, so the host shows Android's XBGR8888 frames (R,G,B,X in memory) as B,G,R,X.
# Adds the module parameter virtio_gpu.dumb_xbgr (default off, writable at run time): dumb buffers created while it is set are
# R8G8B8X8 resources. usb/hook.sh sets it, after the boot menu, only when virtio_gpu drives a card. Idempotent.
set -e
cd /build/src/drivers/gpu/drm/virtio
grep -q 'virtio_gpu_dumb_xbgr' virtgpu_gem.c && { echo already; exit 0; }
python3 - virtgpu_gem.c <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
func = "int virtio_gpu_mode_dumb_create(struct drm_file *file_priv,\n"
fmt = "\tparams.format = virtio_gpu_translate_format(DRM_FORMAT_HOST_XRGB8888);\n"
inc = '#include "virtgpu_drv.h"\n'
assert s.count(func) == 1, "dumb_create anchor mismatch"
assert s.count(fmt) == 1, "format anchor mismatch"
assert s.count(inc) == 1, "include anchor mismatch"
s = s.replace(inc, "#include <linux/moduleparam.h>\n\n" + inc)
s = s.replace(func, """/* gbos: kernel/isa_emu_patch/virtio_gpu_dumb_xbgr.sh */
static bool virtio_gpu_dumb_xbgr;
MODULE_PARM_DESC(dumb_xbgr, "Create dumb buffers as R8G8B8X8 instead of B8G8R8X8 host resources");
module_param_named(dumb_xbgr, virtio_gpu_dumb_xbgr, bool, 0644);

""" + func)
s = s.replace(fmt, """	params.format = virtio_gpu_translate_format(READ_ONCE(virtio_gpu_dumb_xbgr) ?
						    DRM_FORMAT_XBGR8888 :
						    DRM_FORMAT_HOST_XRGB8888);
""")
open(p, 'w').write(s)
EOF
grep -n 'dumb_xbgr' virtgpu_gem.c
