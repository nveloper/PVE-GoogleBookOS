#!/usr/bin/env python3
"""Run from the Mesa source root; idempotent. gbOS86 fixes for Venus (tools/venus-android/build.sh).

vn_device_memory_emit_report() reads mem->base_bo->res_id for imported/exported memory even when the import has just failed and
base_bo is still NULL: SurfaceFlinger (RenderEngine, through ANGLE) then dies with SIGSEGV at fault addr 0x4 in vn_AllocateMemory
instead of getting the error back (gbOS86 VM 115, 2026-12-04)."""
P = 'src/virtio/vulkan/vn_device_memory.c'
OLD = '''      (mem_vk->import_handle_type | mem_vk->export_handle_types)
         ? mem->base_bo->res_id
         : mem->base.id;'''
NEW = '''      ((mem_vk->import_handle_type | mem_vk->export_handle_types) &&
       mem->base_bo) /* gbos86: NULL after a failed import */
         ? mem->base_bo->res_id
         : mem->base.id;'''
s = open(P).read()
if NEW not in s:
    assert s.count(OLD) == 1, 'vn_device_memory_emit_report anchor changed'
    s = s.replace(OLD, NEW)
    open(P, 'w').write(s)
    print('patched', P)
else:
    print('already patched', P)

# Diagnostics while Venus on gbOS86 is being brought up: Mesa drops MESA_LOG_DEBUG lines in a release build, and the
# debug.mesa.vn.debug property did not reach SurfaceFlinger, so log Venus's lines as errors and always enable VN_DEBUG=init,result
# (init: once per VkInstance; result: only failing VkResults). Remove once Venus works.
P2 = 'src/virtio/vulkan/vn_common.c'
s = open(P2).read()
O1 = '   mesa_log_v(MESA_LOG_DEBUG, "MESA-VIRTIO", format, ap);'
N1 = '   mesa_log_v(MESA_LOG_ERROR, "MESA-VIRTIO", format, ap); /* gbos86 */'
O2 = '      parse_debug_string(os_get_option("VN_DEBUG"), vn_debug_options);\n'
N2 = O2 + '   vn_env.debug |= VN_DEBUG_INIT | VN_DEBUG_RESULT; /* gbos86 */\n'
if N1 not in s:
    assert s.count(O1) == 1 and s.count(O2) == 1, 'vn_common.c anchors changed'
    s = s.replace(O1, N1).replace(O2, N2)
    open(P2, 'w').write(s)
    print('patched', P2)
else:
    print('already patched', P2)

# Bring-up: log the gralloc layout that Venus hands the host driver (RADV rejected it with
# VK_ERROR_INVALID_DRM_FORMAT_MODIFIER_PLANE_LAYOUT_EXT on gbOS86 VM 115).
P3 = 'src/vulkan/runtime/vk_android.c'
s = open(P3).read()
O3 = '''   for (size_t i = 0; i < info.num_planes; i++) {
      out_layouts[i].offset = info.offsets[i];
      out_layouts[i].rowPitch = info.strides[i];
   }
'''
N3 = O3 + '''   /* gbos86: Google's minigbm answers the CrOS gralloc0 buffer-info query with a struct Mesa reads wrong: stride0 1, size 0
    * (VM 115, 2026-12-04). For a single-plane linear buffer with an impossible stride, use the AHB's pixel stride instead. */
   if (info.num_planes == 1 && info.modifier == DRM_FORMAT_MOD_LINEAR && in_hnd->pixel_stride > 0) {
      unsigned cpp = 0;
      switch (info.drm_fourcc) {
      case DRM_FORMAT_ABGR8888: case DRM_FORMAT_XBGR8888: case DRM_FORMAT_ARGB8888: case DRM_FORMAT_XRGB8888:
      case DRM_FORMAT_ABGR2101010: case DRM_FORMAT_XBGR2101010: cpp = 4; break;
      case DRM_FORMAT_RGB565: cpp = 2; break;
      case DRM_FORMAT_BGR888: case DRM_FORMAT_RGB888: cpp = 3; break;
      case DRM_FORMAT_ABGR16161616F: case DRM_FORMAT_XBGR16161616F: cpp = 8; break;
      case DRM_FORMAT_R8: cpp = 1; break;
      default: break;
      }
      if (cpp && info.strides[0] < (uint32_t)in_hnd->pixel_stride * cpp) {
         out_layouts[0].rowPitch = (uint32_t)in_hnd->pixel_stride * cpp;
         out_layouts[0].offset = 0;
      }
   }
   /* gbos86: the host side of these buffers is a linear gbm BO (tools/pve_virgl_venus.sh), whose pitch AMD aligns to 256 bytes;
    * RADV rejects a smaller explicit rowPitch (the 21x21 pointer: 84 -> INVALID_DRM_FORMAT_MODIFIER_PLANE_LAYOUT_EXT). */
   if (info.num_planes == 1 && info.modifier == DRM_FORMAT_MOD_LINEAR)
      out_layouts[0].rowPitch = (out_layouts[0].rowPitch + 255) & ~(VkDeviceSize)255;
   mesa_loge("gbos86: gralloc layout fourcc 0x%x modifier 0x%llx planes %u stride0 %u offset0 %u size %llu",
             (unsigned)info.drm_fourcc, (unsigned long long)info.modifier, (unsigned)info.num_planes,
             (unsigned)out_layouts[0].rowPitch, (unsigned)info.offsets[0], (unsigned long long)info.alloc_size);
'''
if 'gbos86: gralloc layout' not in s:
    assert s.count(O3) == 1, 'vk_android.c anchor changed'
    s = s.replace(O3, N3)
    open(P3, 'w').write(s)
    print('patched', P3)
