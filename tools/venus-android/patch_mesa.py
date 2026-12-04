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

# The gralloc layout Venus hands the host driver: fix the stride Google's minigbm reports (RADV rejected it with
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
'''
if 'gbos86: Google' not in s:
    assert s.count(O3) == 1, 'vk_android.c anchor changed'
    s = s.replace(O3, N3)
    open(P3, 'w').write(s)
    print('patched', P3)

# virgl video: Mesa renumbered enum pipe_video_chroma_format (NONE=0, 400=1, 420=2, ...) but the virgl wire protocol and
# virglrenderer 1.1 still use the old order (400=0, 420=1, 422=2): the host read our 420 as 422 and refused to create the encoder
# ("format 0x2 not supported, supported formats: 0x1"), so VA-API encoding produced 0 bytes (VM 115, 2026-12-04).
P4 = 'src/gallium/drivers/virgl/virgl_encode.c'
s = open(P4).read()
O4 = '   virgl_encoder_write_dword(ctx->cbuf, PIPE_VIDEO_CHROMA_FORMAT_420);\n'
N4 = '   virgl_encoder_write_dword(ctx->cbuf, 1); /* gbos86: 420 in the virgl wire numbering */\n'
if N4 not in s:
    assert s.count(O4) == 1, 'virgl_encode.c chroma anchor changed'
    s = s.replace(O4, N4)
    open(P4, 'w').write(s)
    print('patched', P4)

# virgl video encode: the host's VA driver (Mesa 25 radeonsi) takes the NAL unit type, nal_ref_idc and the SPS/PPS/slice headers it
# writes from the application's packed headers, which the virgl protocol never carried: the stream came out with NAL header bytes
# 0x00 and no SPS/PPS. Carry them in the last 4 KiB of the picture-descriptor buffer (magic "GBRH", count, then per header:
# u8 type, u8 is_slice, u16 0, u32 size, bytes with emulation prevention already applied); tools/pve_virgl_venus.sh reads them
# back on the host and passes them to vaRenderPicture as packed headers.
P5h = 'src/gallium/drivers/virgl/virgl_video.h'
P5 = 'src/gallium/drivers/virgl/virgl_video.c'
s = open(P5h).read()
O = '    struct pipe_resource *feed_buffers[VIRGL_VIDEO_CODEC_BUF_NUM];\n};\n'
N = '    struct pipe_resource *feed_buffers[VIRGL_VIDEO_CODEC_BUF_NUM];\n    uint8_t gbos_hdr[4096];             /* gbos86: packed headers for the host */\n};\n#define GBOS_HDR_AREA 4096\n'
if 'gbos_hdr' not in s:
    assert s.count(O) == 1, 'virgl_video.h anchor'
    s = s.replace(O, N); open(P5h, 'w').write(s); print('patched', P5h)
s = open(P5).read()
if 'gbos_hdr' not in s:
    O1 = '''    if (codec->entrypoint == PIPE_VIDEO_ENTRYPOINT_ENCODE)
        fill_enc_picture_desc(picture, &vcdc->desc);
'''
    N1 = O1 + '''
    if (codec->entrypoint == PIPE_VIDEO_ENTRYPOINT_ENCODE) { /* gbos86: packed headers, see virgl_video.h */
        struct util_dynarray *raw = NULL;
        uint32_t *w = (uint32_t *)vcdc->gbos_hdr, n = 0, pos = 8;
        switch (u_reduce_video_profile(codec->profile)) {
        case PIPE_VIDEO_FORMAT_MPEG4_AVC: raw = &((struct pipe_h264_enc_picture_desc *)picture)->raw_headers; break;
        case PIPE_VIDEO_FORMAT_HEVC: raw = &((struct pipe_h265_enc_picture_desc *)picture)->raw_headers; break;
        default: break;
        }
        memset(vcdc->gbos_hdr, 0, 8);
        if (raw) {
            util_dynarray_foreach(raw, struct pipe_enc_raw_header, h) {
                if (pos + 8 + h->size > GBOS_HDR_AREA)
                    break;
                vcdc->gbos_hdr[pos] = h->type;
                vcdc->gbos_hdr[pos + 1] = h->is_slice;
                vcdc->gbos_hdr[pos + 2] = vcdc->gbos_hdr[pos + 3] = 0;
                memcpy(vcdc->gbos_hdr + pos + 4, &h->size, 4);
                memcpy(vcdc->gbos_hdr + pos + 8, h->buffer, h->size);
                pos += 8 + h->size;
                n++;
            }
        }
        w[0] = 0x48524247; /* "GBRH" */
        w[1] = n;
    }
'''
    assert s.count(O1) == 1, 'begin_frame anchor'
    s = s.replace(O1, N1)
    O2 = '''    memcpy(ptr, &vcdc->desc, sizeof(vcdc->desc));
    pipe_buffer_unmap(&vctx->base, xfer);

    /* Init feedback */'''
    N2 = '''    memcpy(ptr, &vcdc->desc, sizeof(vcdc->desc));
    memcpy((uint8_t *)ptr + vcdc->desc_buffers[vcdc->cur_buffer]->width0 - GBOS_HDR_AREA, vcdc->gbos_hdr, GBOS_HDR_AREA);
    pipe_buffer_unmap(&vctx->base, xfer);

    /* Init feedback */'''
    assert s.count(O2) == 1, 'encode_bitstream anchor'
    s = s.replace(O2, N2)
    O3 = '''        vcdc->desc_buffers[i] = pipe_buffer_create(ctx->screen,
                            PIPE_BIND_CUSTOM, PIPE_USAGE_STAGING,
                            sizeof(union virgl_picture_desc));'''
    N3 = '''        vcdc->desc_buffers[i] = pipe_buffer_create(ctx->screen,
                            PIPE_BIND_CUSTOM, PIPE_USAGE_STAGING,
                            ((sizeof(union virgl_picture_desc) + 4095) & ~4095u) + GBOS_HDR_AREA);'''
    assert s.count(O3) == 1, 'desc buffer anchor'
    s = s.replace(O3, N3)
    open(P5, 'w').write(s); print('patched', P5)
