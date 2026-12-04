#!/bin/sh
# Build VA-API for gbOS86 in a VM with virtio-gpu 3D (x86_64 Android, NDK, no docker): libva + libva-drm 2.22.0, Mesa's gallium
# virgl VA driver (virtio_gpu_drv_video.so: H.264/HEVC decode and encode run on the VM host's GPU through virglrenderer's video
# support, enabled by tools/pve_virgl_venus.sh) and vainfo. Reuses tools/venus-android/build.sh's work directory (run that first:
# NDK cross file, static libdrm, AOSP headers, the Mesa checkout).
#
#   tools/vaapi-android/build.sh [OUT_DIR]      (default: build/venus/va-out)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
W=${WORK:-$HERE/../../build/venus}; W=$(cd "$W" && pwd)
OUT=${1:-$W/va-out}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
cd "$W"
[ -f cross.txt ] && [ -f sys/lib/libdrm.a ] && [ -d mesa/.git ] || { echo "run tools/venus-android/build.sh first"; exit 1; }
(cd mesa && python3 "$HERE/../venus-android/patch_mesa.py")
PATH=$W/venv/bin:$PATH; export PATH
[ -d libva ] || git clone -q --depth 1 --branch 2.22.0 https://github.com/intel/libva.git libva
[ -d libva-utils ] || git clone -q --depth 1 --branch 2.22.0 https://github.com/intel/libva-utils.git libva-utils
export PKG_CONFIG_PATH=$W/sys/lib/pkgconfig:$W/sysva/lib/pkgconfig PKG_CONFIG_LIBDIR=$W/sys/lib/pkgconfig:$W/sysva/lib/pkgconfig
rm -rf va-b sysva
meson setup va-b libva --cross-file cross.txt --prefix="$W/sysva" --libdir=lib -Ddriverdir=/vendor/lib64/dri -Dwith_x11=no \
  -Dwith_glx=no -Dwith_wayland=no -Dwith_win32=no -Denable_docs=false > va-setup.log 2>&1 || { tail -30 va-setup.log; exit 1; }
ninja -C va-b install > va-build.log 2>&1 || { tail -30 va-build.log; exit 1; }
A=$W/aosp
INC="-I$A/libhardware/include -I$A/libhardware/include_all -I$A/core/libcutils/include -I$A/core/libsync/include -I$A/core/libsystem/include -I$A/core/libutils/include -I$A/core/liblog/include -I$A/core/libvndksupport/include -I$A/native/libs/nativewindow/include -I$A/native/libs/arect/include -I$A/native/vulkan/include -I$W/sys/include -I$W/sys/include/libdrm"
rm -rf mesa-va-b
meson setup mesa-va-b mesa --cross-file cross.txt --prefix="$W/mesa-va-out" --buildtype=release -Db_ndebug=true \
  -Dc_args="$INC" -Dcpp_args="$INC" -Dplatforms=android -Dandroid-stub=true -Dplatform-sdk-version=34 -Dandroid-libbacktrace=disabled \
  -Dcpp_rtti=false -Dvulkan-drivers= -Dgallium-drivers=virgl -Dgallium-va=enabled -Dvideo-codecs=h264dec,h264enc,h265dec,h265enc \
  -Dllvm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dgbm=disabled -Dglx=disabled -Dglvnd=disabled \
  -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dbuild-tests=false -Dvulkan-layers= -Dxlib-lease=disabled \
  -Dzstd=disabled -Dperfetto=false -Dmicrosoft-clc=disabled -Dintel-rt=disabled -Dteflon=false -Dgallium-rusticl=false -Dtools= \
  > mesa-va-setup.log 2>&1 || { tail -40 mesa-va-setup.log; exit 1; }
ninja -C mesa-va-b > mesa-va-build.log 2>&1 || { tail -40 mesa-va-build.log; exit 1; }
rm -rf vu-b
meson setup vu-b libva-utils --cross-file cross.txt -Ddrm=true -Dx11=false -Dwayland=false -Dtests=false > vu-setup.log 2>&1 || { tail -20 vu-setup.log; exit 1; }
ninja -C vu-b vainfo/vainfo > vu-build.log 2>&1 || { tail -20 vu-build.log; exit 1; }
TC=$(sed -n "s/^strip = '\(.*\)'$/\1/p" cross.txt)
"$TC" --strip-unneeded -o "$OUT/libva.so" sysva/lib/libva.so
"$TC" --strip-unneeded -o "$OUT/libva-drm.so" sysva/lib/libva-drm.so
"$TC" --strip-unneeded -o "$OUT/virtio_gpu_drv_video.so" mesa-va-b/src/gallium/targets/va/libgallium_drv_video.so
"$TC" --strip-unneeded -o "$OUT/vainfo" vu-b/vainfo/vainfo
ls -l "$OUT"
