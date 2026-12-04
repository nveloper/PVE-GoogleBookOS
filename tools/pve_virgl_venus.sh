#!/bin/bash
# Rebuild virglrenderer on a Proxmox VE node so Venus (gbOS86's vulkan.venus.so) can use Android's gralloc buffers. Run as root ON THE NODE.
#
#   bash pve_virgl_venus.sh            build and install (the VMs using virtio-gl must be restarted afterwards)
#   bash pve_virgl_venus.sh --revert   put Debian's packages back (apt install --reinstall libvirglrenderer1 virgl-server)
#
# Why: Android's gralloc (minigbm) allocates its buffers in virgl's OpenGL renderer (vrend). Venus runs in a separate process
# (virgl_render_server) and can only import a vrend buffer that vrend can export as a dma-buf, which virglrenderer only compiles in
# with -Dminigbm_allocation=true (vrend then allocates through the host's libgbm). Debian builds it without, so the render server
# logs "vkr: failed to query resource props: invalid res_id N" and the guest screen stays black.
# What it does: installs the build dependencies (apt), builds virglrenderer (the same version as Debian's package) with
# -Dvenus=true -Dminigbm_allocation=true into a temporary directory, and copies libvirglrenderer.so.1.* and virgl_render_server over
# Debian's (the old files are kept in /var/lib/gbos86-virgl-backup/). apt will put Debian's back on the next virglrenderer upgrade;
# run this again then. Nothing else on the node is changed, and running VMs keep the old library until they are restarted.
set -euo pipefail
LIBDIR=/usr/lib/x86_64-linux-gnu
SERVER=/usr/libexec/virgl_render_server
BK=/var/lib/gbos86-virgl-backup
die() { echo "ERROR: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"

if [ "${1:-}" = --revert ]; then
  apt-get install -y --reinstall libvirglrenderer1 virgl-server
  echo "Debian's virglrenderer is back. Restart the VMs that use virtio-gl."
  exit 0
fi

VER=$(dpkg-query -W -f '${Version}' libvirglrenderer1 2>/dev/null) || die "libvirglrenderer1 is not installed"
UP=${VER%%-*}; UP=${UP#*:}
dpkg -s virgl-server >/dev/null 2>&1 || apt-get install -y virgl-server
echo "== virglrenderer $UP (Debian $VER) with Venus + minigbm_allocation"
apt-get install -y --no-install-recommends git meson ninja-build pkg-config gcc libc6-dev python3-yaml \
  libepoxy-dev libdrm-dev libgbm-dev libvulkan-dev libva-dev >/dev/null

W=$(mktemp -d /var/tmp/gbos86-virgl.XXXXXX)
trap 'rm -rf "$W"' EXIT
git clone -q --depth 1 --branch "$UP" https://gitlab.freedesktop.org/virgl/virglrenderer.git "$W/src" 2>/dev/null \
  || die "cannot fetch virglrenderer $UP"
# QEMU (PVE's egl-headless) hands virglrenderer its own EGL display (vrend_winsys_init_external), and that path never opens gbm, so
# -Dminigbm_allocation alone changes nothing: vrend still allocates plain GL textures that cannot be exported. Open gbm there too
# (a render node of its own); the buffers are then gbm BOs imported into QEMU's EGL as dma-buf EGLImages, exportable to Venus.
python3 - "$W/src/src/vrend_winsys.c" "$(date -u +%Y%m%dT%H%M%SZ)" <<'PY' || die "virglrenderer source changed: patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = """      egl = virgl_egl_init_external(egl_display);
      if (!egl)
         return -1;
"""
assert s.count(old) == 1
s = s.replace(old, old + """#ifdef ENABLE_GBM
      if (!gbm)
         gbm = virgl_gbm_init(-1); /* gbos86: tools/pve_virgl_venus.sh */
      fprintf(stderr, "gbos86-virgl: build GBOS_BUILD_STAMP, gbm %s\\n", gbm ? "open" : "FAILED");
#endif
""")
old2 = """   } else if (use_context == CONTEXT_EGL_EXTERNAL) {
      free(egl);
      egl = NULL;
      use_context = CONTEXT_NONE;
"""
assert s.count(old2) == 1
s = s.replace(old2, old2 + """      if (gbm) {
         virgl_gbm_fini(gbm);
         gbm = NULL;
      }
""")
s = s.replace("GBOS_BUILD_STAMP", sys.argv[2])
if "#include <stdio.h>" not in s:
    s = "#include <stdio.h>\n" + s
open(p, "w").write(s)
PY
# Which vrend resources get a gbm buffer: upstream only scanout/shared ones, the rest stay GL textures Venus cannot import (Android's
# gralloc buffers are mostly texture/render targets: SurfaceFlinger aborts "Failed to create a valid texture"; CPU-written ones then
# end Venus's ring with "invalid res_id" and vn_relax aborts). Take every 2D resource gbm can hold through gbm, and linear: the guest's gralloc describes virgl buffers as linear, while the host's
# gbm would otherwise pick a tiled AMD layout that Venus's image import does not match.
python3 - "$W/src/src/vrend_winsys_gbm.c" <<'PY' || die "virglrenderer source changed: gbm patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = "   return (flags & (VIRGL_RES_BIND_SCANOUT | VIRGL_RES_BIND_SHARED)) != 0;\n"
assert s.count(old) == 1
s = s.replace(old, "   (void)flags; /* gbos86: tools/pve_virgl_venus.sh: every 2D resource, so Venus can import any of them */\n   return true;\n")
old2 = "   if (virgl_bind_flags & VIRGL_BIND_LINEAR)\n      flags |= GBM_BO_USE_LINEAR;\n"
assert s.count(old2) == 1
s = s.replace(old2, "   flags |= GBM_BO_USE_LINEAR; /* gbos86: tools/pve_virgl_venus.sh */\n")
# Mesa's libgbm on the host only knows SCANOUT/CURSOR/RENDERING/LINEAR (and CURSOR means a 64x64 cursor: Android's 21x21 pointer fails)(/WRITE/PROTECTED/FRONT_RENDERING); the minigbm-only flags
# virglrenderer adds (TEXTURING, SW_READ/WRITE, camera, video) make gbm_bo_create fail (gralloc's small CPU-written textures, e.g.
# 21x21 BGRA, bind 0x50150008: "no gbm for res: step 6"), so keep only what Mesa's gbm understands.
old3 = "uint32_t virgl_gbm_convert_flags(uint32_t virgl_bind_flags)\n{\n   uint32_t flags = 0;\n"
assert s.count(old3) == 1
s = s.replace("\n   return flags;\n}\n", "\n   return flags;\n}\n", 1)
i = s.index(old3); j = s.index("   return flags;\n}", i)
s = s[:j] + "   flags &= GBM_BO_USE_SCANOUT | GBM_BO_USE_RENDERING | GBM_BO_USE_LINEAR; /* gbos86: no CURSOR (Mesa gbm: 64x64 only) */\n" + s[j:]
open(p, "w").write(s)
PY
# Mesa's gbm refuses some LINEAR-only allocations (gralloc's 21x21 BGRA CPU textures: "no gbm for res: step 6"); retry with
# RENDERING added, and log errno if that fails too.
python3 - "$W/src/src/vrend_renderer.c" <<'PY' || die "virglrenderer source changed: gbm retry patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = """   struct gbm_bo *bo = gbm_bo_create(gbm->device, gr->base.width0, gr->base.height0,
                                     gbm_format, gbm_flags);
"""
assert s.count(old) == 1
s = s.replace(old, old + """   if (!bo) { /* gbos86: tools/pve_virgl_venus.sh */
      int e = errno;
      bo = gbm_bo_create(gbm->device, gr->base.width0, gr->base.height0, gbm_format, gbm_flags | GBM_BO_USE_RENDERING);
      if (!bo)
         fprintf(stderr, "gbos86-virgl: gbm_bo_create %ux%u fourcc 0x%x flags 0x%x failed: errno %d, then %d with RENDERING\\n",
                 gr->base.width0, gr->base.height0, gbm_format, gbm_flags, e, errno);
   }
""")
if "#include <errno.h>" not in s:
    s = "#include <errno.h>\n" + s
open(p, "w").write(s)
PY
# Reading a gbm-backed resource back to the guest (TRANSFER_FROM_HOST: screencap, the video encoder's CPU read) went through GL
# (glReadPixels on the EGLImage) whenever the resource also had an EGLImage, and returned zeros for what Venus (another process,
# RADV) had rendered into the dma-buf: screencap was empty and screenrecord recorded black frames. Read the gbm BO directly.
python3 - "$W/src/src/vrend_renderer.c" <<'PY' || die "virglrenderer source changed: gbm read-back patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = """   if (res->gbm_bo && (transfer_mode == VIRGL_TRANSFER_TO_HOST ||
                       !has_bit(res->storage_bits, VREND_STORAGE_EGL_IMAGE))) {
"""
assert s.count(old) == 1
s = s.replace(old, "   if (res->gbm_bo) { /* gbos86: tools/pve_virgl_venus.sh: read the BO, not GL */\n")
open(p, "w").write(s)
PY
# The guest kernel (virtio_gpu with context_init) skips CTX_ATTACH_RESOURCE for buffers a process imports before its virgl context
# exists (virtio_gpu_gem_object_open), and never attaches them later: minigbm in screencap or the video encoder then transfers from
# a buffer SurfaceFlinger rendered and gets "Illegal resource" (empty screencap, black screenrecord). Attach such a resource on
# first use when it exists on the host.
python3 - "$W/src/src/vrend_renderer.c" <<'PY' || die "virglrenderer source changed: late-attach patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = """   res = vrend_renderer_ctx_res_lookup(ctx, dst_handle);
   if (!res) {
      vrend_report_context_error(ctx, VIRGL_ERROR_CTX_ILLEGAL_RESOURCE, dst_handle);
      return EINVAL;
   }

   if (!check_transfer_iovec(res, info)) {"""
assert s.count(old) == 1
s = s.replace(old, old.replace("""   if (!res) {
      vrend_report""", """   if (!res) { /* gbos86: tools/pve_virgl_venus.sh: attach a resource the guest kernel did not */
      struct virgl_resource *vr = virgl_resource_lookup(dst_handle);
      if (vr && vr->pipe_resource) {
         vrend_renderer_attach_res_ctx(ctx, vr);
         res = vrend_renderer_ctx_res_lookup(ctx, dst_handle);
      }
   }
   if (!res) {
      vrend_report""", 1))
open(p, "w").write(s)
PY
# CPU-only YUV buffers (the software video encoder's NV12 work buffers: bind has no sampler/render-target/scanout bit) have no
# GL texture format and Mesa's gbm cannot hold them: vrend failed the resource ("Unknown format is 166"), MediaCodec got nothing and
# screenrecord wrote an empty file. Keep them in guest memory only: the guest's CPU reads and writes that backing directly, so the
# host has nothing to store and their transfers are no-ops.
python3 - "$W/src/src/vrend_renderer.c" <<'PY' || die "virglrenderer source changed: YUV patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = """   if (!image_oes) {
      vrend_resource_d3d_init(gr, format);
      vrend_resource_gbm_init(gr, format);
      if (gr->gbm_bo && !has_bit(gr->storage_bits, VREND_STORAGE_EGL_IMAGE))
         return 0;
"""
assert s.count(old) == 1
s = s.replace(old, old + """
      /* gbos86: tools/pve_virgl_venus.sh */
      if (!gr->gbm_bo && pr->target == PIPE_TEXTURE_2D &&
          (format == VIRGL_FORMAT_NV12 || format == VIRGL_FORMAT_NV21 ||
           format == VIRGL_FORMAT_YV12 || format == VIRGL_FORMAT_P010) &&
          !(pr->bind & (VIRGL_BIND_SAMPLER_VIEW | VIRGL_BIND_RENDER_TARGET | VIRGL_BIND_SCANOUT))) {
         gr->storage_bits = VREND_STORAGE_GUEST_MEMORY;
         return 0;
      }
""")
old2 = """   if ((is_only_bit(res->storage_bits, VREND_STORAGE_GUEST_MEMORY) ||
       has_bit(res->storage_bits, VREND_STORAGE_HOST_SYSTEM_MEMORY)) && res->iov) {
"""
assert s.count(old2) == 2, s.count(old2)
s = s.replace(old2, """   if (is_only_bit(res->storage_bits, VREND_STORAGE_GUEST_MEMORY) && res->base.target != PIPE_BUFFER)
      return 0; /* gbos86: CPU-only YUV texture kept in guest memory */
""" + old2)
open(p, "w").write(s)
PY
# Bring-up diagnostics: why a vrend resource did not get a gbm buffer (then it cannot be exported to Venus).
python3 - "$W/src/src/vrend_renderer.c" <<'PY' || die "virglrenderer source changed: gbm log patch does not apply"
import sys, re
p = sys.argv[1]; s = open(p).read()
a = s.index("static void vrend_resource_gbm_init(struct vrend_resource *gr, uint32_t format)")
b = s.index("#else", a)
body = s[a:b]
n = [0]
def rep(m):
    n[0] += 1
    return ('%s{ fprintf(stderr, "gbos86-virgl: no gbm for res: step %d target %%d %%ux%%u fmt %%u bind 0x%%x\\n", '
            '(int)gr->base.target, gr->base.width0, gr->base.height0, format, gr->base.bind); return; }\n' % (m.group(1), n[0]))
body2 = re.sub(r'^( +)return;\n', rep, body, flags=re.M)
assert n[0] >= 6, n[0]
s = s[:a] + body2 + s[b:]
if "#include <stdio.h>" not in s:
    s = "#include <stdio.h>\n" + s
open(p, "w").write(s)
PY
# Bring-up diagnostics (journalctl | grep gbos86-virgl): every resource handed to a Venus context, and why one is not.
python3 - "$W/src/src/proxy/proxy_context.c" <<'PY' || die "virglrenderer source changed: proxy log patch does not apply"
import sys
p = sys.argv[1]; s = open(p).read()
old = "   /* avoid importing resources created from RENDER_CONTEXT_OP_CREATE_RESOURCE */\n   if (proxy_context_resource_find(ctx, res_id))\n      return;\n"
assert s.count(old) == 1
s = s.replace(old, old.replace("      return;\n", "      return;\n") + """   fprintf(stderr, "gbos86-virgl: attach res %u fd_type %d pipe %d map_size %llu\\n", res_id, (int)res->fd_type,
           res->pipe_resource != NULL, (unsigned long long)res->map_size);
""")
old2 = '      proxy_log("failed to attach res %d with fd_type %d", res_id, res->fd_type);\n'
assert s.count(old2) == 1
s = s.replace(old2, old2 + '      fprintf(stderr, "gbos86-virgl: res %u NOT attached: fd_type %d\\n", res_id, (int)res->fd_type);\n')
old3 = '         proxy_log("exported res %d to unexpected fd_type %d", res_id, res_fd_type);\n'
assert s.count(old3) == 1
s = s.replace(old3, old3 + '         fprintf(stderr, "gbos86-virgl: res %u NOT attached: export gave fd_type %d\\n", res_id, (int)res_fd_type);\n')
if "#include <stdio.h>" not in s:
    s = "#include <stdio.h>\n" + s
open(p, "w").write(s)
PY
meson setup "$W/b" "$W/src" --prefix=/usr --libdir="$LIBDIR" --libexecdir=/usr/libexec --buildtype=release \
  -Dvenus=true -Dminigbm_allocation=true -Dvideo=true -Dtests=false > "$W/setup.log" 2>&1 \
  || { tail -30 "$W/setup.log"; die "meson setup failed"; }
ninja -C "$W/b" > "$W/build.log" 2>&1 || { tail -30 "$W/build.log"; die "build failed"; }
NEWLIB=$(ls "$W"/b/src/libvirglrenderer.so.1.* | head -1)
NEWSRV=$W/b/server/virgl_render_server
[ -f "$NEWLIB" ] && [ -f "$NEWSRV" ] || die "build output missing"
OLDLIB=$(readlink -f "$LIBDIR/libvirglrenderer.so.1")
[ -f "$OLDLIB" ] || die "no $LIBDIR/libvirglrenderer.so.1"

mkdir -p "$BK"
[ -f "$BK/$(basename "$OLDLIB")" ] || cp -a "$OLDLIB" "$BK/"
[ -f "$BK/virgl_render_server" ] || cp -a "$SERVER" "$BK/"
install -m 644 "$NEWLIB" "$OLDLIB.new" && mv -f "$OLDLIB.new" "$OLDLIB"
install -m 755 "$NEWSRV" "$SERVER.new" && mv -f "$SERVER.new" "$SERVER"
ldconfig
grep -aq 'gbos86-virgl: build' "$OLDLIB" || die "the installed library is not the patched build"
echo "Installed: $OLDLIB and $SERVER (Debian's copies in $BK). Build: $(grep -ao 'gbos86-virgl: build [0-9TZ]*' "$OLDLIB" | head -1)"
echo "Restart the VMs that use virtio-gl (qm stop VMID; qm start VMID). To undo: bash $0 --revert"
