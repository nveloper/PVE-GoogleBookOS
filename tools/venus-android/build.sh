#!/bin/sh
# Build Mesa's Venus Vulkan driver (virtio-gpu, Vulkan commands run by the host GPU through virglrenderer) as an Android vendor
# Vulkan HAL "vulkan.venus.so" (x86_64), for gbOS86 in a VM with `virtio-vga-gl,blob=true,venus=true` (docs/proxmox-ve.md).
# hook.sh binds it over /vendor/lib64/hw/vulkan.intel.so when virtio_gpu reports +virgl +resource_blob.
#
#   tools/venus-android/build.sh [OUT_DIR]        (default: build/venus/out)
#
# No docker: runs on the host (macOS or Linux) with the Android NDK (NDK=..., default: the newest under the Android SDK), ninja,
# pkgconf and python3. meson/mako/pyyaml/packaging/ply go into a venv in the work directory. Same Mesa commit as tools/radv-android.
# Mesa's android-stub links against stub liblog/libcutils/libhardware/libnativewindow/libsync; the device's real ones are used at run time.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
W=${WORK:-$HERE/../../build/venus}; mkdir -p "$W"; W=$(cd "$W" && pwd)
OUT=${1:-$W/out}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
MESA_TAG=b888682cba909c477f405e377cee881ca68e289d
DRM_TAG=libdrm-2.4.133
SDK=34
NDK=${NDK:-$(ls -d "$HOME"/Library/Android/sdk/ndk/* "$HOME"/Android/Sdk/ndk/* 2>/dev/null | sort -V | tail -1)}
TC=$(ls -d "$NDK"/toolchains/llvm/prebuilt/*/bin | head -1)
[ -x "$TC/clang" ] || { echo "no NDK (set NDK=)"; exit 1; }
cd "$W"

[ -x venv/bin/meson ] || { python3 -m venv venv && venv/bin/pip -q install meson mako pyyaml packaging ply; }
PATH=$W/venv/bin:$PATH; export PATH

if [ ! -d mesa/.git ]; then
  git init -q mesa; git -C mesa fetch -q --depth 1 https://gitlab.freedesktop.org/mesa/mesa.git $MESA_TAG
fi
git -C mesa checkout -q -f $MESA_TAG 2>/dev/null || git -C mesa checkout -q -f FETCH_HEAD
(cd mesa && python3 "$HERE/patch_mesa.py")
[ -d drm/.git ] || git clone -q --depth 1 --branch $DRM_TAG https://gitlab.freedesktop.org/mesa/drm.git drm

mkdir -p aosp
get() { n=$1; u=$2; s=$3; shift 3
  [ -d aosp/$n ] && return 0
  git init -q aosp/$n; git -C aosp/$n remote add origin $u; git -C aosp/$n config core.sparseCheckout true
  for p in "$@"; do echo "/$p/" >> aosp/$n/.git/info/sparse-checkout; done
  git -C aosp/$n fetch -q --depth 1 --filter=blob:none origin $s; git -C aosp/$n checkout -q FETCH_HEAD; }
B=https://android.googlesource.com
get libhardware $B/platform/hardware/libhardware 7e08958a6cbe2b02c9d80a66fba68fd8a864d73d include include_all
get core $B/platform/system/core a3b721a32242006b59cb12bd62c9133632af3a2d libcutils/include libsync/include libsystem/include libutils/include liblog/include libvndksupport/include
get native $B/platform/frameworks/native 4f463a6b1de9198963dc6aff74154a504ba3f8f6 libs/nativewindow/include libs/arect/include vulkan/include
A=$W/aosp
INC="-I$A/libhardware/include -I$A/libhardware/include_all -I$A/core/libcutils/include -I$A/core/libsync/include -I$A/core/libsystem/include -I$A/core/libutils/include -I$A/core/liblog/include -I$A/core/libvndksupport/include -I$A/native/libs/nativewindow/include -I$A/native/libs/arect/include -I$A/native/vulkan/include -I$W/sys/include -I$W/sys/include/libdrm"

F="'-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables'"
cat > cross.txt <<EOF
[binaries]
ar = '$TC/llvm-ar'
c = ['$TC/x86_64-linux-android$SDK-clang', $F]
cpp = ['$TC/x86_64-linux-android$SDK-clang++', $F, '-static-libstdc++']
c_ld = 'lld'
cpp_ld = 'lld'
strip = '$TC/llvm-strip'
pkg-config = 'pkgconf'
[host_machine]
system = 'android'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
[properties]
needs_exe_wrapper = true
EOF

# libdrm, static and without GPU-specific parts (Venus only needs the core ioctls).
if [ ! -f sys/lib/libdrm.a ]; then
  rm -rf drm-b sys
  meson setup drm-b drm --cross-file cross.txt --prefix="$W/sys" --libdir=lib --default-library=static -Dintel=disabled -Dradeon=disabled \
    -Damdgpu=disabled -Dnouveau=disabled -Dvmwgfx=disabled -Dfreedreno=disabled -Dvc4=disabled -Detnaviv=disabled -Dexynos=disabled \
    -Domap=disabled -Dtegra=disabled -Dudev=false -Dcairo-tests=disabled -Dvalgrind=disabled -Dtests=false -Dman-pages=disabled \
    -Dinstall-test-programs=false > drm-setup.log 2>&1 || { tail -30 drm-setup.log; exit 1; }
  ninja -C drm-b install > drm-build.log 2>&1 || { tail -30 drm-build.log; exit 1; }
fi
export PKG_CONFIG_PATH=$W/sys/lib/pkgconfig PKG_CONFIG_LIBDIR=$W/sys/lib/pkgconfig

[ "${KEEP_BUILD:-0}" = 1 ] || rm -rf mesa-b
[ -d mesa-b ] || meson setup mesa-b mesa --cross-file cross.txt --prefix="$W/mesa-out" --buildtype=release -Db_ndebug=true \
  -Dc_args="$INC" -Dcpp_args="$INC" -Dplatforms=android -Dandroid-stub=true -Dplatform-sdk-version=$SDK \
  -Dandroid-libbacktrace=disabled -Dcpp_rtti=false -Dvulkan-drivers=virtio -Dgallium-drivers= -Dllvm=disabled -Dopengl=false \
  -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dgbm=disabled -Dglx=disabled -Dglvnd=disabled -Dvalgrind=disabled \
  -Dlibunwind=disabled -Dlmsensors=disabled -Dbuild-tests=false -Dvulkan-layers= -Dvideo-codecs= -Dgallium-va=disabled \
  -Dxlib-lease=disabled -Dzstd=disabled -Dperfetto=false -Dmicrosoft-clc=disabled -Dintel-rt=disabled -Dteflon=false \
  -Dgallium-rusticl=false -Dtools= > mesa-setup.log 2>&1 || { tail -60 mesa-setup.log; exit 1; }
ninja -C mesa-b > mesa-build.log 2>&1 || { tail -60 mesa-build.log; exit 1; }
S=$(find mesa-b -name libvulkan_virtio.so | head -1)
"$TC/llvm-strip" --strip-unneeded -o "$OUT/vulkan.venus.so" "$S"
ls -l "$OUT/vulkan.venus.so"; shasum -a 256 "$OUT/vulkan.venus.so"
