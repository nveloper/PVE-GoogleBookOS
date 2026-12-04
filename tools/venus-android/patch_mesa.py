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
