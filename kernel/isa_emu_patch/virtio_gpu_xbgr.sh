#!/bin/sh
# virtio-gpu (Proxmox VE / QEMU without GPU passthrough, docs/proxmox-ve.md): let the primary plane scan out the byte order Android uses.
# Android's client target is RGBX_8888/RGBA_8888, which gralloc maps to DRM_FORMAT_XBGR8888/ABGR8888 (XB24/AB24). Upstream virtio_gpu
# offers only XRGB8888 on the primary plane, so drmModeAddFB2 fails with -EINVAL and drm_hwcomposer never presents a frame.
# QEMU's 2D virtio-gpu device accepts the R8G8B8X8/R8G8B8A8 resource formats as well (pixman x8b8g8r8/a8b8g8r8), so this adds
# XBGR8888 and ABGR8888 to the primary plane and maps them to those. Google's minigbm virtio_gpu backend needs no change: its 2D resolve drops SCANOUT for non-XRGB formats, so XB24 dumb buffers allocate. Idempotent.
set -e
cd /build/src/drivers/gpu/drm/virtio
grep -q 'gbos: XBGR8888' virtgpu_plane.c && { echo already; exit 0; }
# AOSP android17-6.18 (kernel/common) already lists XBGR8888/ABGR8888 in virtio_gpu_formats[] and translates them (checked at
# 1afe39edb, 2025-11-19); only upstream-shaped trees, which offer DRM_FORMAT_HOST_XRGB8888 alone, need the edit below.
grep -q '^	DRM_FORMAT_XBGR8888,$' virtgpu_plane.c && grep -q '^	case DRM_FORMAT_XBGR8888:$' virtgpu_plane.c \
  && { echo "already in this tree"; exit 0; }
python3 - virtgpu_plane.c <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
old_fmt = """static const uint32_t virtio_gpu_formats[] = {
	DRM_FORMAT_HOST_XRGB8888,
};"""
new_fmt = """static const uint32_t virtio_gpu_formats[] = {
	DRM_FORMAT_HOST_XRGB8888,
	/* gbos: XBGR8888/ABGR8888 for Android (kernel/isa_emu_patch/virtio_gpu_xbgr.sh). */
	DRM_FORMAT_XBGR8888,
	DRM_FORMAT_ABGR8888,
};"""
old_tr = """	case DRM_FORMAT_BGRA8888:
		format = VIRTIO_GPU_FORMAT_A8R8G8B8_UNORM;
		break;
"""
new_tr = old_tr + """	case DRM_FORMAT_XBGR8888:
		format = VIRTIO_GPU_FORMAT_R8G8B8X8_UNORM;
		break;
	case DRM_FORMAT_ABGR8888:
		format = VIRTIO_GPU_FORMAT_R8G8B8A8_UNORM;
		break;
"""
assert s.count(old_fmt) == 1, "formats anchor mismatch"
assert s.count(old_tr) == 1, "translate_format anchor mismatch"
s = s.replace(old_fmt, new_fmt).replace(old_tr, new_tr)
open(p, 'w').write(s)
EOF
grep -n -A4 'gbos: XBGR8888' virtgpu_plane.c
