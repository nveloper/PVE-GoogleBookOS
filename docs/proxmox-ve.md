# gbOS86을 Proxmox VE VM으로 돌리기

상태 (2026-12-03): **C(virtio-gpu + SwiftShader) 노드는 실제 PVE 9.2.3(i9-10900K, KVM)에서 라이브 부팅해 데스크톱까지 확인했습니다.**
색 정상 표시도 커널 #68과 `virtio_gpu.dumb_xbgr`로 확인했습니다. A·B(GPU 패스스루)와 디스크 설치 후 부팅은 실제 PVE에서 아직 시험하지 않았습니다.
결과가 나오면 이 문서를 고치고 `HANDOFF.md`에 날짜를 붙여 기록하세요.

대상 노드는 두 종류입니다.

| 노드 | 화면 경로 | 기대 수준 |
|---|---|---|
| **A. Intel iGPU 노드** (iGPU 패스스루) | i915 + Google 자체 Vulkan(ANV). 실제 노트북과 같은 경로 | 가장 유력 |
| **B. AMD Ryzen 5 5600G 노드** (Vega iGPU 패스스루) | amdgpu + RADV 또는 SwiftShader(`GPU_SOFTWARE=auto`가 자동 선택) | 패스스루만 되면 동작할 가능성 있음. 패스스루 자체가 까다로움 |
| **C. GPU 없음** (A·B 공통 대안) | virtio-gpu + SwiftShader(CPU 렌더링) | 실제 PVE에서 라이브 부팅 확인 (2026-12-03). 느림 |

## 1. 코드 쪽 준비 (이 저장소에서 바꾼 것)

- `kernel/configure_whl.py`의 GENERIC 테이블에 VM용 드라이버를 넣었습니다.
  - 커널 내장(`y`): virtio PCI, virtio-blk, virtio-scsi, KVM 게스트, 8250 시리얼 콘솔
  - 모듈(`m`): virtio-net, balloon, input, console, rng, **virtio-gpu**, vsock
  - virtio PCI와 virtio-blk가 내장이 되면서 `virtio_pci*.ko`와 `virtio_blk.ko`가 더 이상 만들어지지 않으므로
    `kernel/stage0_modules.txt`에서 뺐습니다. 이 목록에 없는 모듈이 남아 있으면 stage0 initramfs 단계가 실패합니다.
  - AOSP 트리(1afe39edb)와 system clang 18로 `olddefconfig`를 돌려 위 심볼이 모두 요청한 값으로 남는 것을 확인했습니다 (2026-11-26).
- 저장소의 커널(`usb/out/BOOTX64.EFI`, #68)과 모듈 릴리스 `pve-modules-r7`에 이 설정이 들어 있습니다. `./build.sh`가 r7을 받습니다.
  커널을 직접 다시 빌드하면 모듈도 같은 빌드에서 나와야 합니다(서명 키가 빌드마다 다름).
- 빌드 로그의 `configure_whl.py --check` 출력에서 "generic symbols not resolved" 목록을 확인하세요.
  여기에 VIRTIO 항목이 나오면 Google 기본 config에 의존성이 빠져 있다는 뜻입니다.
- `hook.sh`의 GPU 판단 로직은 바꿀 필요가 없었습니다. `virtio_gpu`와 `amdgpu`는 이미 "실제 GPU"로 취급돼서
  소프트웨어 렌더링이 켜지고, Intel이 보이면 꺼집니다. `tools/test_gpu_select.sh`에 PVE 경우 4개를 추가했습니다.
- `install.sh`는 **일부러 고치지 않았습니다.** 설치 대상은 NVMe, eMMC, SATA뿐이고, virtio 디스크는 대상이
  아닙니다. 지우기 안전장치 규칙 때문이에요. 그래서 VM 디스크를 NVMe나 SATA로 붙여야 합니다 (아래 4장).

## 2. 공통 VM 설정 (`/etc/pve/qemu-server/<vmid>.conf`)

이 장, 3장, 4장의 설정은 `tools/pve_create_vm.sh`가 한 번에 만들어 줍니다. PVE 노드에서 root로 실행하세요.
`--dry-run`으로 실행할 명령만 먼저 볼 수 있습니다. 이 스크립트는 기존 VM이나 호스트 드라이버 바인딩은 건드리지 않습니다.

```
tools/pve_create_vm.sh --vmid 210 --gpu intel  --image gbOS86-YYYYMMDD.img
tools/pve_create_vm.sh --vmid 211 --gpu amd    --image gbOS86-YYYYMMDD.img --pci 0000:07:00 --romfile vbios_1638.bin
tools/pve_create_vm.sh --vmid 212 --gpu virtio --image gbOS86-YYYYMMDD.img
```

설치 이미지는 **설치할 때만** 씁니다. ISO를 계속 붙여 두고 부팅하는 구조가 아닙니다.

1. 스크립트가 빈 설치 대상 디스크를 부팅 순서 1번, 이미지(가상 USB)를 그다음에 둡니다. 디스크가 비어 있으면 OVMF가
   디스크를 건너뛰고 이미지로 부팅해서 설치기가 뜹니다.
2. 설치가 끝나면 VM은 자기 디스크로 부팅합니다. 설치기가 ESP에 기본 경로 `EFI/BOOT/BOOTX64.EFI`를 쓰므로,
   EFI 부팅 항목 없이도 OVMF가 디스크를 부팅합니다.
3. VM을 끄고 `tools/pve_create_vm.sh --vmid <vmid> --detach-stick`으로 이미지를 VM에서 떼고 그 복사본을 지웁니다.
   업데이트나 로그 회수가 필요할 때만 다시 붙입니다.

QEMU(q35 + OVMF + virtio-vga, SATA 대상, 가상 USB 이미지)에서 이 흐름을 확인했습니다 (2026-12-02, KVM 없이 TCG).
설치기 → 무결성 검증 통과 → 이미지를 뗀 상태로 디스크 부팅 → Android 부팅 완료(`sys.boot_completed=1`) → 사용자 선택 화면까지
그려지는 것을 봤습니다. TCG는 매우 느려서 system_server가 Watchdog에 몇 번 재시작됐는데(설정 XML 파싱이 60초를 넘김),
KVM에서는 생기지 않을 문제입니다. 또 Ubuntu 24.04의 QEMU 8.2 TCG에서는 Android init이 `std::set` 안에서 SIGSEGV로
죽었고, QEMU 10.0에서는 같은 디스크가 정상 부팅했습니다(TCG 에뮬레이션 문제). 실제 PVE(KVM)와 패스스루는 아직 미검증입니다.

손으로 설정할 때의 기준값은 아래와 같습니다.

```
bios: ovmf
machine: q35
efidisk0: <storage>:1,efitype=4m,pre-enrolled-keys=0
cpu: host
cores: 4
memory: 8192
balloon: 0
sata0: <storage>:64,ssd=1,discard=on
net0: e1000e=...,bridge=vmbr0
audio0: device=ich9-intel-hda,driver=none
serial0: socket
tablet: 1
boot: order=sata0
ostype: l26
```

이렇게 설정하는 이유는 아래와 같습니다.

- **`cpu: host` 필수.** Google 바이너리는 AVX2를 기본으로 씁니다. PVE 기본값(`x86-64-v2-AES`, `kvm64`)으로는
  `REQUIRE_AVX=1` 검사에서 멈추고, 끄면 init이 SIGILL로 죽습니다. 그 밖의 최신 명령어(GFNI, VAES, AVX-VNNI 등)는
  커널의 ISA 에뮬레이터가 대신 처리하므로, 호스트 CPU가 그 명령어를 가질수록 빨라집니다.
  - 5600G(Zen 3)는 AVX2, SHA-NI, VAES는 있지만 GFNI, AVX-VNNI, AVX-512는 없어서 일부 명령어가 에뮬레이션됩니다.
  - `cpu: host`를 쓰면 CPU 모델이 다른 노드로 라이브 마이그레이션할 수 없습니다. 패스스루를 쓰면 원래 불가능합니다.
- **Secure Boot 끄기.** gbOS86 EFI는 서명돼 있지 않습니다. `pre-enrolled-keys=0`로 만들거나, OVMF 설정 화면에서 끄세요.
- **`balloon: 0`, 메모리 8GB 이상.** Android는 메모리 회수에 민감합니다. 패스스루를 쓰면 어차피 메모리가 고정 할당됩니다.
- **디스크 버스는 SATA나 NVMe.** 이유는 4장에 있습니다.
- **NIC는 `e1000e`.** 커널에 모듈로 들어 있습니다. virtio-net은 새 커널에서만 됩니다.
  - Android는 이더넷을 그대로 인식하지만, Wi-Fi가 없다는 이유로 설정 마법사 일부가 이상하게 동작할 수 있습니다 (미검증).
- **오디오는 `ich9-intel-hda`.** Google 오디오 HAL은 ALSA 카드 id `PCH`를 찾습니다.
  - QEMU HDA의 카드 id가 다르면 소리가 안 납니다. `audio0`의 `driver=none`은 호스트 출력이 없다는 뜻이고, 소리가 꼭 필요하지 않다면 이 항목을 빼도 됩니다.
- **`tablet: 1`** (PVE 기본값, 웹 UI 옵션 → "Use tablet for pointer"). QEMU USB 태블릿은 그대로는 Android 포인터가 아니라서,
  이미지의 `gbos_vminput`(VM에서만 실행)이 이를 터치스크린으로 바꿉니다: 콘솔 커서 위치를 클릭하면 그 자리가 터치되고, 오른쪽 클릭 = 뒤로,
  가운데 = 홈, 휠 = 스와이프. 콘솔 키보드도 같은 브리지가 받아 일반 키보드로 넘깁니다. 로그 `logs/boot-N/vminput.txt`, 끄기 `VM_INPUT=0`.
- **절전(S3) 안 함.** 화면이 꺼지면 Android가 S3에 들어가는데, S3에 들어간 게스트는 키보드나 마우스로 깨어나지 않고 호스트에서
  `qm resume`해야 합니다. 그래서 `hook.sh`가 하이퍼바이저를 감지하면 커널 wakelock(`gbos_vm_no_suspend`)을 잡아 절전을 막습니다.
  `gbos.cfg`의 `VM_SUSPEND=1`로 되돌릴 수 있습니다.
- **화면 자동 꺼짐 안 함.** 게스트가 출력을 끄면 콘솔에 QEMU의 "Display output is not active."가 나옵니다(커널 #68, QEMU 10.0에서 재현).
  `hook.sh`가 VM에서 화면 시간 제한을 최대로 바꿉니다(`/data`마다 한 번, `VM_SCREEN_OFF=1`이면 안 함). 실제 PVE VM에서 확인했습니다.
- **블루투스 끔.** 블루투스 컨트롤러가 없는 VM에서는 블루투스 HAL 초기화가 실패해 `com.google.android.bluetooth`가 1분마다
  abort하고 재시작합니다. `hook.sh`가 VM에 `hci` 장치가 없으면 `boot_completed` 때 블루투스를 끄고(`bluetooth_on=0`, 유지됨)
  다음 부팅부터는 블루투스 스택이 시작되지 않습니다. USB 블루투스 어댑터를 넘기면 이 처리는 하지 않습니다.
- **`serial0: socket`.** 로그를 보는 유일하게 편한 방법입니다. 다만 기본 cmdline은 `console=tty0`라서,
  시리얼로 보려면 커널 cmdline에 `console=ttyS0`를 추가한 별도 빌드가 필요합니다
  (`kernel/isa_emu_patch/debug_cmdline.txt` 참고). 기본 상태에서는 스틱 이미지의 `gbos/logs/boot-N/`이 증거입니다.

## 3. 노드별 GPU 설정

### A. Intel iGPU 노드

1. 호스트 준비
   - 커널 cmdline에 `intel_iommu=on iommu=pt`를 넣습니다.
   - `vfio`, `vfio_pci`, `vfio_iommu_type1` 모듈을 로드합니다.
   - iGPU(`00:02.0`)를 `vfio-pci`에 묶고, 호스트 i915는 블랙리스트에 넣습니다.
   - 호스트 콘솔 화면은 사라집니다. 관리는 SSH나 웹 UI로 하세요.
2. VM 설정
   ```
   hostpci0: 0000:00:02.0,pcie=1,x-vga=1
   vga: none
   ```
   - **`vga: none`이 중요합니다.** PVE 기본 VGA(bochs)가 남아 있으면 `/sys/class/drm`에 카드가 두 개 생깁니다.
     `hook.sh`가 Intel을 보고 하드웨어 렌더링을 고르긴 하지만, drm_hwcomposer가 "connected" 커넥터가 있는
     첫 카드(bochs)를 기본 디스플레이로 잡을 수 있습니다. 그러면 화면이 noVNC에만 나오거나 검게 나옵니다.
   - 그 결과 **화면은 iGPU의 물리 출력(HDMI/DP)으로만 나옵니다.** noVNC 콘솔에는 아무것도 보이지 않습니다.
     노드에 모니터나 HDMI 더미 플러그를 꽂으세요. 연결된 모니터가 없으면 커넥터가 disconnected가 돼서 화면 출력이 안 됩니다.
3. 세대별 주의점
   - Gen 9 이상(Skylake 이후)이어야 Google Vulkan이 동작합니다. Gen 8 이하면 자동으로 SwiftShader로 바뀝니다.
   - 6~10세대는 **GVT-g**(`i915.enable_gvt=1`, mdev)로 iGPU를 나눠 쓸 수도 있습니다. 하지만 GVT-g mdev는
     물리 출력이 없어서, 화면은 `display=on`과 dma-buf로 SPICE에서만 볼 수 있습니다 (미검증, 비권장).
   - 11~14세대 이상(Xe)은 **SR-IOV**(`i915-sriov-dkms`, 서드파티)를 쓸 수 있는데, VF에는 물리 출력이 없어서 같은 한계가 있습니다.
   - 이 프로젝트 기준으로는 **전체 iGPU를 패스스루하는 방식**을 권장합니다.
   - Xe(Arrow Lake 이상)는 i915가 아니라 xe 드라이버로 잡힙니다. 이 경우도 처리하도록 코드가 되어 있습니다.
4. 주의: `hook.sh`에는 노트북 eDP 패널을 전제로 한 색 보정 패치(i915 gamma, colorspace)가 들어 있습니다.
   외부 HDMI 모니터에서 색이 이상하면 `drmhwc` 로그부터 확인하세요 (AGENTS.md의 함정 항목).

### B. AMD Ryzen 5 5600G 노드

5600G의 iGPU는 Cezanne Vega 7이고, 장치 id는 `1002:1638`, HDMI 오디오는 `1002:1637`입니다.

1. **iGPU 패스스루는 까다롭습니다.** 미리 알아야 할 점은 다음과 같습니다.
   - BIOS 설정
     - IOMMU를 켭니다 (SVM도 함께).
     - iGPU를 "Forced"로 켭니다.
     - 호스트가 iGPU로 부팅하지 않게 합니다. 가능하면 BMC나 다른 GPU를 기본 출력으로 씁니다.
     - UMA 프레임 버퍼를 2GB 정도로 설정합니다.
   - **vBIOS ROM 파일이 필요합니다.** APU는 vBIOS가 메인보드 UEFI 안에 들어 있습니다. VFCT ACPI 테이블에서 뽑거나
     메인보드 BIOS 파일에서 추출한 뒤 `/usr/share/kvm/vbios_1638.bin`으로 넣습니다.
   - VM 설정 예시
     ```
     hostpci0: 0000:<bus>:00.0,pcie=1,x-vga=1,romfile=vbios_1638.bin
     hostpci1: 0000:<bus>:00.1,pcie=1
     vga: none
     ```
     `<bus>`는 보통 `07`이나 `08`입니다. `lspci -nn | grep 1638`로 확인하세요.
   - **리셋 버그가 있습니다.** VM을 껐다 켜면 GPU가 초기화되지 않아 검은 화면이 될 수 있습니다.
     `vendor-reset`(dkms)은 Vega 10/20, Navi 위주라서 Cezanne APU는 지원이 불확실합니다.
     재부팅이 필요하면 VM이 아니라 **노드 전체를 재부팅하는 것**을 기본 절차로 잡으세요.
   - 호스트 amdgpu를 블랙리스트에 넣고, `vfio-pci ids=1002:1638,1002:1637`를 initramfs에서 일찍 바인딩합니다.
   - 같은 IOMMU 그룹에 USB 컨트롤러 같은 장치가 묶여 있을 수 있습니다. `pcie_acs_override`는 보안 격리를 깨므로 최후의 수단입니다.
2. **게스트 쪽 동작**
   - amdgpu가 바인드되면 `hook.sh`가 소프트웨어 GPU 모드로 들어갑니다. 이때 gralloc을 amdgpu 백엔드로 패치하고, Vulkan은
     스틱에 `vulkan.radv.so`가 있으면 RADV, 없으면 SwiftShader를 씁니다.
   - **RADV는 지금까지 Ryzen 3 3350U(Raven)에서만 시도됐고, 결과가 완전하지 않습니다** (HANDOFF 2026-10-19~20).
     앱이 검은 화면으로 나오면 `GPU_VULKAN=swiftshader`로 바꿔 보세요.
   - amdgpu 펌웨어(`amdgpu/green_sardine_*.bin`, Cezanne 계열)가 스틱의 `gbos/firmware`에 있어야 합니다.
     `tools/fetch_firmware.sh`는 모듈이 요구하는 펌웨어(MODULE_FIRMWARE)를 전부 받으므로 포함될 것입니다.
     첫 부팅에서 `stage0-dmesg.txt`에 펌웨어 로드 실패가 없는지 확인하세요.
3. **AMD에서 ISA 에뮬레이션.** HANDOFF에 "AMD-specific MSR/CPUID 경로는 시험 안 됨"이라는 기록이 있습니다.
   5600G 실기가 아니라 VM이고 `cpu: host`를 쓰므로, 게스트에는 AMD CPUID가 그대로 보입니다.
   첫 부팅에서 `stage0-dmesg.txt`의 isa_emu 메시지와 SIGILL을 확인하세요.

### C. GPU 없이 (virtio-gpu, 두 노드 공통 대안)

```
vga: virtio
```

- 새 커널의 `virtio_gpu`가 바인드되면 `hook.sh`가 SwiftShader 모드로 들어갑니다 (테스트로 확인함).
- **gralloc (조사 결과, 2026-11-25)**
  - Google 빌드의 minigbm에는 `virtio_gpu` 백엔드가 **들어 있습니다** (바이너리 문자열과 디스어셈블로 확인).
    3D(virgl)가 없으면 2D 분기로 들어가서 dumb buffer를 씁니다. 3D 지원 여부(params[3D])를 검사하는 위치는 `0x11c53`입니다.
  - 2D 모드에서 SCANOUT 조합이 붙는 포맷은 XRGB8888뿐입니다. 하지만 2D 전용 resolve 함수(`0x13f78`)가
    **XRGB8888이 아닌 포맷은 SCANOUT 플래그를 떼고**(`and $~1`, `cmp $'XR24'` → `cmove`) 할당합니다.
    그래서 Android의 XBGR8888 버퍼도 dumb buffer로 **정상 할당됩니다.** gralloc은 수정할 필요가 없습니다.
- **커널 plane 포맷**: upstream `virtio_gpu`(v6.18)의 primary plane은 XRGB8888만 받지만, 우리가 빌드하는
  **AOSP android17-6.18 트리에는 이미 XBGR8888/ABGR8888을 포함한 8개 포맷이 들어 있습니다** (`virtio_gpu_formats[]`와
  `virtio_gpu_translate_format`, 2026-11-26 aosp-mirror 1afe39edb에서 확인). 그래서 커널 수정은 필요 없습니다.
  - `kernel/isa_emu_patch/virtio_gpu_xbgr.sh`는 이 트리에서 "already in this tree"를 출력하고 아무것도 바꾸지 않습니다.
    upstream 모양의 트리에서만 포맷을 추가합니다.
- **빨강·파랑 뒤바뀜 (PVE 9.2.3에서 확인, 커널 #68에서 해결)**: dumb buffer는 항상 `B8G8R8X8` 호스트 리소스로 만들어지고, blob이 아닌
  scanout은 framebuffer 포맷을 전달하지 않아 XB24 화면의 R/B가 바뀝니다. `kernel/isa_emu_patch/virtio_gpu_dumb_xbgr.sh`가
  `virtio_gpu.dumb_xbgr`를 추가하고 `hook.sh`가 켭니다(`VIRTIO_XBGR=0`이면 안 함).
  - virtio_gpu의 DRM 카드는 PCI 부모 아래에 등록되어 `card*/device/driver`가 `virtio-pci`입니다. 그래서 virtio 버스를 보고 판별합니다.
  - 저장소의 EFI(#68)와 모듈 릴리스 r7에 들어 있습니다. 예전 `usb/modules`(r6)가 남아 있으면 지우고 빌드하세요. `build.sh`는 커널 릴리스 이름만 비교해 다시 받지 않습니다.
- **커서 plane**: 문제없습니다.
  - virtio 커서 plane은 ARGB8888의 64x64 버퍼만 받습니다.
  - 그런데 Intel이 아닌 소프트웨어 렌더링 모드에서는 `hook.sh`가 `ro.vendor.hwc.use_overlay_planes=false`를 설정합니다.
    그러면 drm_hwcomposer가 primary plane만 쓰기 때문에 커서 plane에는 아무것도 올리지 않습니다.
  - 그 대가로 마우스 커서도 SwiftShader가 CPU로 매 프레임 합성합니다. 코어가 부족하면 커서가 끊기거나 늦게 따라올 수 있습니다 (HANDOFF 2026-11-04의 Intel 사례와 같은 현상).
  - 커서 plane을 쓰게 하려면 Android 커서 버퍼가 ARGB8888이어야 합니다. 하지만 RGBA_8888은 gralloc에서 XB24로 매핑되므로
    지금 구조로는 바로 쓸 수 없습니다. 필요해지면 그때 따로 다룰 문제입니다.
- **drm_hwcomposer의 plane/파이프라인 검사** (upstream drm_hwcomposer 소스와 v6.18 `virtio_gpu` 기준 분석.
  Google 바이너리는 디스어셈블하지 않았으므로 첫 부팅 로그로 확인해야 합니다)
  - 백엔드: 드라이버 이름이 `i915`/`xe`가 아니므로 `generic`이 선택됩니다. overlay가 꺼져 있어 사실상 `client`처럼 동작합니다 (Ryzen과 같은 경로).
  - `COLOR_PIPELINE`: virtio plane에는 이 속성이 없습니다. 소프트웨어 모드에서 `hook.sh`가 `vendor.hwc.drm.enable_color_pipeline=false`를
    쓰므로 plane이 거부되지 않습니다 (HANDOFF 2026-10-19 Ryzen 3 3350U 사례). 이 줄이 빠지면 `Rejecting` → null display(검은 화면)가 됩니다.
  - `zpos`, `alpha`, `pixel blend mode`, `rotation`: virtio plane에는 하나도 없습니다. 모두 선택 속성이고, 합성된 client layer는
    회전 없음, 불투명, blend none/premult라서 검사를 통과합니다.
  - 포맷: plane의 format 목록에 XB24가 있어야 합니다. AOSP 트리에는 이미 들어 있습니다 (위 참고).
  - modifier: minigbm dumb buffer는 LINEAR(0)이라 drm_hwcomposer가 `DRM_MODE_FB_MODIFIERS` 없이 `drmModeAddFB2`를 부릅니다.
    `virtio_gpu`는 modifier를 지원하지 않으므로 이 경로여야 합니다. `could not create drm fb -22`가 보이면 kmsg에서 원인 줄을 확인하세요.
  - 커서 plane: 커널 6.8부터 `virtio_gpu`는 `DRIVER_CURSOR_HOTSPOT` 드라이버라, `DRM_CLIENT_CAP_CURSOR_PLANE_HOTSPOT`을 켜지 않은
    atomic 클라이언트에게는 커서 plane이 **아예 보이지 않습니다.** overlay 설정과 무관하게 커서는 CPU 합성입니다.
  - vblank: `virtio_gpu`는 `drm_vblank_init`을 하지 않아 `drmWaitVBlank`가 실패합니다 (`-EOPNOTSUPP`).
    AOSP `external/drm_hwcomposer` main의 `VSyncWorker::ThreadFn`(2026-11-26 확인)은 `-EINTR`이 아닌 실패를 모두
    `SyntheticWaitVBlank`로 넘깁니다. 이 함수는 모드의 refresh 주기(`SetVsyncPeriodNs`)에 맞춰 `clock_nanosleep`으로 다음
    vsync 시각까지 자고 그 시각을 SurfaceFlinger에 콜백합니다. **로그를 남기지 않으니** 오류 줄이 없는 게 정상입니다.
    Google의 `hwc3-service.drm`은 이 AOSP 코드로 빌드된 것으로 보이지만 바이너리는 확인하지 않았습니다 (vendor 이미지가 로컬에 없음).
    페이지 플립 완료 이벤트는 `virtio_gpu`가 atomic flush에서 직접 보내므로 vblank 없이도 present fence가 진행됩니다.
    화면이 첫 프레임에서 멈추면 `dumpsys SurfaceFlinger`의 vsync 항목과 `display.txt`의 fb 번호 변화를 먼저 보세요.
  - 모니터 1개, CRTC 1개, primary plane 1개라 `Primary plane for CRTC not found`는 나오지 않아야 합니다.
- 첫 부팅에서는 logcat의 `drmhwc`(`Found Backend`, `Attaching connector Virtual-1`, `Rejecting`, `vblank`,
  `could not create drm fb`), `minigbm` 줄과 `display.txt`의 plane/fb 상태를 확인하세요.
  `log.tag.drmhwc=WARN`이 정보 줄을 숨기므로 첫 부팅은 `gbos.cfg`에 `DRMHWC_VERBOSE=1`을 넣으세요.
- `vga: std`(bochs)나 `qxl`은 쓰지 마세요. minigbm에 해당 백엔드가 없습니다.
- CPU 렌더링이라 느립니다. `gbos.cfg`에 `RESOLUTION=1280x720`처럼 작은 해상도를 넣고, 코어를 넉넉히 주세요 (6 이상).
- **Venus (호스트 GPU로 Vulkan 실행, VA102E에서 동작 확인 2026-12-04)**: 게스트 커널이 `[drm] features: +virgl ... +resource_blob +host_visible`을
  보고하면 `hook.sh`가 SwiftShader 대신 `usb/patched/vulkan.venus.so`(`tools/venus-android/build.sh`, Mesa Venus, Docker 없이 NDK로 빌드)를 붙입니다.
  `GPU_VULKAN=swiftshader`로 끕니다. 화면 출력, `screencap`, `screenrecord`(가상 디스플레이 → MediaCodec)까지 확인했습니다.
  - **노드 준비** (재부팅 불필요, VM만 다시 시작)
    1. `apt install mesa-vulkan-drivers virgl-server` (RADV와 `/usr/libexec/virgl_render_server`; 없으면 Venus가 호스트 GPU를 못 찾거나 blob 생성이 실패)
    2. `bash -c "$(curl -fsSL .../tools/pve_virgl_venus.sh)"`: virglrenderer(Debian과 같은 버전)를 패치해 다시 빌드하고 시스템 라이브러리를 바꿉니다.
       원본은 `/var/lib/gbos86-virgl-backup/`, 되돌리기는 같은 명령에 `_ --revert`. apt가 virglrenderer를 업그레이드하면 다시 실행해야 합니다.
       로드된 빌드는 `journalctl | grep gbos86-virgl: build`로 확인합니다.
    3. `qm set VMID --vga virtio-gl --args "<기존 args> -global virtio-vga-gl.blob=true -global virtio-vga-gl.venus=true -global virtio-vga-gl.hostmem=4G -object memory-backend-memfd,id=gbmem,size=<memory>M,share=on -machine memory-backend=gbmem"`
       되돌리기: `qm set VMID --vga virtio` (그러면 SwiftShader).
  - **virglrenderer 패치가 하는 일** (각각 실제로 겪은 증상)
    - `-Dminigbm_allocation=true` + QEMU의 외부 EGL 경로에서도 gbm을 엶: 안 하면 gralloc 버퍼를 dma-buf로 내보낼 수 없어 `invalid res_id`, 검은 화면.
    - 모든 2D 리소스를 linear gbm BO로: 텍스처/CPU용 버퍼도 Venus가 가져가야 하고, 게스트 gralloc은 linear로 기술합니다.
    - gbm 플래그를 Mesa가 아는 것만 남김: virglrenderer의 `GBM_BO_USE_TEXTURING`(1<<5)은 Mesa에서 PROTECTED라 생성 실패, CURSOR는 64x64만 됨(21x21 포인터 실패).
    - CPU 전용 YUV(NV12) 리소스는 게스트 메모리에만: 소프트웨어 인코더 작업 버퍼, 없으면 `Unknown format is 166`으로 screenrecord가 빈 파일.
    - gbm BO를 GL이 아니라 BO에서 직접 읽음, 컨텍스트에 붙지 않은 리소스를 첫 전송 때 붙임(게스트 커널의 context_init 경로가 건너뜀):
      없으면 screencap과 screenrecord가 검은 화면.
  - **게스트 Mesa 패치** (`tools/venus-android/patch_mesa.py`): Google minigbm이 주는 stride(1, size 0)를 AHB 픽셀 stride로 다시 계산,
    linear rowPitch를 256바이트로 정렬(RADV), 가져오기 실패 후 NULL 참조 방지.
  - **Venus 부팅 설정**: SurfaceFlinger 레이어 캐싱 끔(`debug.sf.enable_layer_caching=0`, 화면이 바뀔 때마다 버퍼 재할당이 초당 10여 회;
    `VENUS_LAYER_CACHING=1`로 유지). `VENUS_LOGCAT=1`이면 logcat을 `logs/boot-N/logcat.txt`에 남깁니다.
  - **영상 인코딩은 여전히 CPU(소프트웨어)**입니다. virgl 영상 경로(VA-API)로 VCN H.264 인코딩(1080p 약 100fps)까지는 시험했지만,
    헤더 전달 문제와 그 수정 후 노드 QEMU가 무한 반복에 빠지는 문제가 남아 되돌렸습니다(커밋 3c7efb7).

### VM 안에서 쓰는 것 (hook.sh, 하이퍼바이저일 때만)

- **입력** (`gbos_vminput`, `VM_INPUT=0`이면 안 함): QEMU 태블릿(이름에 QEMU) → 터치스크린, 콘솔 키보드 → uinput 키보드.
  다른 앱이 만든 절대 좌표 마우스는 건드리지 않습니다. 원격 데스크톱 앱이 커서를 보이게 하려면 uinput 마우스 장치로 입력해야 합니다
  (직접 주입한 이벤트나 터치에는 Android가 커서를 그리지 않음).
- **adb over TCP 5555** (`VM_ADB=0`이면 안 함): Googlebook OS는 adbd를 `tcp:localhost:5555`에만 열어서, `service.adb.listen_addrs=tcp:5555`로
  바꾸고 다시 시작합니다. 키 인증은 유지되므로 처음 연결할 때 VM 화면에서 허용해야 합니다. 결과는 `logs/boot-N/adb.txt`.
- **소리** (`VM_AUDIO_PCH=0`이면 안 함): QEMU HDA 카드 id가 `Intel_1`이면 데스크톱 오디오 HAL이 "internal card not found"로 출력 장치를 만들지 않아
  부팅 초기에 카드 id를 `PCH`로 바꿉니다. 그러면 Speaker 출력이 생깁니다. PVE `audio0`가 `driver=none`이라 노드로는 나가지 않고,
  원격 앱이 캡처해야 들립니다(재생 캡처는 `ROUTE_FLAG_LOOP_BACK_RENDER` 정책 mix 권장, 녹음 시작 후 시작된 재생만 옮겨 감).
- **배터리** (`VM_BATTERY=0`이면 안 함): 배터리가 없으면 부팅마다 100%, AC 연결로 표시합니다.
- **화면 크기** (`VM_SIZE=0` 끔, `VM_SIZE=WxH@DPI` 지정): GPU 패스스루면 2420x1668@280, virtio-gpu면 1210x834@140.
  종류가 바뀔 때만 적용하므로 손으로 바꾼 크기는 유지됩니다.

### 노드에서 쓰는 도구

- `pve_install.sh --update VMID`: 설치된 VM 디스크(SATA, NVMe, Ceph RBD)의 GBOSSYS에 저장소의 스크립트·바이너리를 복사합니다(Google 이미지 재다운로드 없음).
  VM을 끄고, 바꾸기 전 파일은 `gbos/.pre-update/`에 둡니다.
- `pve_gbos_logs.sh VMID [패턴]`: 꺼진 VM의 마지막 부팅 로그(크래시, 그래픽, 부팅 진행, adb.txt)와 노드의 QEMU/virgl 로그를 읽기 전용으로 요약합니다.

## 4. 설치와 디스크 (가장 주의할 부분)

- 설치기(`install.sh`) 기준
  - 설치 대상: `nvmeXnY`, eMMC, 그리고 sysfs 경로가 libata `ataN`을 거치는 `sdX`(SATA)뿐입니다.
  - **virtio-blk(`vdX`)와 virtio-scsi(`sdX`, virtio 경로)는 절대 대상이 되지 않습니다.**
- 그래서 대상 디스크는 아래 중 하나로 붙입니다.
  - **SATA**: `sata0: ...` (PVE GUI에서 Bus를 "SATA"로). QEMU에서 SATA 설치가 테스트된 적이 있습니다. 권장합니다.
  - **NVMe**: PVE GUI에는 없어서 `args:`로 직접 붙여야 합니다.
    ```
    args: -drive file=/dev/zvol/rpool/data/vm-<vmid>-disk-1,if=none,id=nvm0,format=raw -device nvme,drive=nvm0,serial=GBOSVM0001
    ```
    `serial=`을 꼭 지정하세요. 설치기는 **디스크 시리얼을 직접 입력해야** 지웁니다. 시리얼이 비어 있거나 PVE가 정한
    긴 값이면 입력하기 번거롭습니다. SATA라면 `sata0: ...,serial=GBOSVM0001`처럼 지정할 수 있습니다.
- **디스크는 하나만 붙이세요.** 내부 디스크가 둘 이상이면 설치기가 거부합니다 (`INSTALL_DISK=`로 지정하는 방법도 있습니다).
- **설치 이미지는 물리 USB를 쓰지 않고, 이미지 파일을 QEMU의 가상 USB 저장장치로 붙입니다.**
  - 스틱을 판별하는 로직은 USB 경로를 전제로 하고, 부팅 메뉴의 Update와 로그 저장도 같은 스틱을 씁니다.
  - 빌드한 `.img`를 노드에 raw 파일로 복사한 뒤
    `args: -device qemu-xhci,id=gbxhci -drive file=<raw>,if=none,id=gbstick,format=raw -device usb-storage,bus=gbxhci.0,drive=gbstick,removable=on,bootindex=900`
    처럼 붙입니다. `tools/pve_create_vm.sh`가 이렇게 설정합니다.
  - 이 raw 파일은 PVE가 관리하는 디스크가 아니므로 백업이나 스냅샷에 포함되지 않습니다. VM을 지우면 `/var/lib/vz/images/<VMID>/`를 직접 정리하세요.
  - 로그를 볼 때는 VM을 끈 상태에서 `losetup -fP --show <raw>`로 연결한 뒤 FAT 파티션을 마운트하고, 다 보면 `losetup -d`로 해제합니다.
  - SATA로 붙이면 설치 대상과 헷갈립니다. 시리얼을 입력하는 단계에서만 막히므로 실수할 여지가 있습니다.
- **설치하지 않고 바로 쓰려면** looper 이미지(`./build.sh --looper`)를 같은 방식(가상 USB)으로 붙여 바로 부팅합니다.
  SATA나 virtio로 붙였을 때의 동작은 미검증입니다. 가상 USB는 디스크 속도가 느리니 `/data` 사용량이 많으면 설치형을 권장합니다.
- 부팅 순서: 설치 대상 디스크가 1번(`boot: order=sata0`, NVMe는 `bootindex=1`), 이미지는 `bootindex=900`입니다.
  빈 디스크는 OVMF가 건너뛰므로 첫 부팅만 설치기로 갑니다. 설치된 디스크가 있는데 설치기(Update 등)를 띄우려면 OVMF 부팅 메뉴(ESC)에서 USB를 고르세요.
- 설치기 목록에는 이미지(가상 USB)도 나옵니다. 듀얼부트용으로 스틱의 빈 공간에 설치하는 기능 때문이고, 스틱 전체를 지우는 클린 설치는
  설치기가 막습니다. 질문 없이 진행하려면 이미지의 `gbos.cfg`에 `INSTALL_DISK=sda`(NVMe는 `nvme0n1`)를 넣으세요.
- 백업과 스냅샷
  - 패스스루 VM은 RAM 상태를 포함하는 스냅샷이 안 됩니다. 디스크 스냅샷은 VM을 끈 상태에서만 하세요.
  - `/data`는 Android FBE(파일 단위 암호화)로 암호화됩니다. 디스크를 다른 VM에 붙여도 내용은 못 읽습니다.

## 5. 그 밖에 주의할 점

- **Trusty, 중첩 가상화**
  - 기본값(`TRUSTY_VM=0`)이면 Trusty VM을 띄우지 않고 소프트 Gatekeeper를 씁니다. 그래서 중첩 KVM은 필수가 아닙니다.
  - `TRUSTY_VM=1`이나 Android "Linux 터미널"(AVF)을 쓰려면 게스트 안에 `/dev/kvm`이 있어야 합니다.
    호스트에서 `kvm_intel nested=1` 또는 `kvm_amd nested=1`을 켜고 `cpu: host`를 씁니다. 그래도 매우 느릴 수 있습니다.
- **배터리, 조명, 센서, 지문 HAL**: VM에는 해당 장치가 없습니다. 대부분 없으면 조용히 넘어가지만, 부팅이
  "Waited one second for ..."에서 멈춘다면 해당 서비스를 `hook.sh`에서 숨겨야 합니다 (AGENTS.md).
  `gbos.cfg`에서 `SENSOR_HAL=0`, `FINGERPRINT=0`, `ADAPTIVE_BRIGHTNESS=0`으로 미리 꺼 두는 것을 권장합니다.
- **화면 밀도**: `DENSITY=auto`는 해상도와 EDID 크기로 계산합니다. 외부 모니터나 가상 디스플레이에서는 EDID 크기가
  부정확할 수 있으니, 이상하면 `DENSITY=` 값을 직접 지정하세요.
- **시간**: 게스트 RTC는 PVE 기본값(UTC)이면 됩니다. 처음 Google 로그인할 때 시간이 많이 틀리면 TLS가 실패합니다.
- **Play Protect와 기기 인증**: 실기와 같은 수준입니다. VM이라서 따로 달라지는 점은 확인하지 않았습니다.
- **라이브 마이그레이션, HA**: 패스스루나 `cpu: host`를 쓰면 불가능합니다. HA 그룹에서 빼고 노드에 고정하세요.
- **로그 회수**: 노트북 워크플로와 같습니다. USB(이미지)로 부팅해서 **1 (Update)** 를 고르면 설치된 디스크의 마지막 3회
  부팅 로그가 `gbos/logs/boot-N/nvme-logs/`로 복사됩니다. VM을 끈 뒤 이미지를 호스트에서 마운트해 읽으면 됩니다
  (FAT 로그 읽기 주의사항은 AGENTS.md 참고). 이미지를 마운트한 상태에서 VM을 켜면 안 됩니다.

## 6. 첫 부팅 체크리스트

1. `kmsg.log`에서 `Linux version ... #N`을 보고, VIRTIO가 들어간 새 커널인지 확인합니다.
2. `hwdetect.txt`에서 GPU, 디스크, NIC가 잡혔는지 봅니다.
3. `stage0-dmesg.txt`에서 확인할 것
   - `hook: software rendering: ...` 줄 (A노드는 off, B·C노드는 on이어야 함)
   - `NOT patched` 또는 `PATCH-STATUS`
4. logcat의 `drmhwc`, `gralloc`, `minigbm` 오류 (특히 C 경로)
5. 결과를 이 문서와 `HANDOFF.md`에 기록합니다.
