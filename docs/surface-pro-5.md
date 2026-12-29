# Surface Pro 5 (2017, 모델 1796) 지원

작성: 2026-12-26, 고침: 2026-12-29. **1~4단계(커널과 터치, 절전, 카메라, 자동 회전과 태블릿 모드)를 구현했습니다. 실기에서 확인한 것은 아직 없습니다.**
절전, 카메라, 자동 회전은 가상 머신과 흉내 낸 하드웨어로만 시험했으므로, 실기 로그를 보고 조정해야 할 수 있습니다.

대상은 **기본형(Core m3-7Y30, RAM 4GB, LTE 없음)**입니다. DMI 제품명은 그냥 `Surface Pro`이고 SKU가 `Surface_Pro_1796`(LTE는 `Surface_Pro_1807`)이므로,
기기 판별은 반드시 **SKU**로 해야 합니다.

## 결론

- 필요한 드라이버는 모두 있습니다. 메인라인에 있거나 [linux-surface](https://github.com/linux-surface/linux-surface)의 6.18용 패치에 있습니다.
- **배포 중인 커널 #68로는 안 됩니다.** 터치, 카메라, 배터리 표시, 볼륨 버튼에 필요한 옵션이 꺼져 있습니다. 이 브랜치의 커널을 빌드해야 합니다(아래 "빌드").
- 커널은 패치 `0007`이 들어간 소스로 빌드한 것이어야 합니다(시험한 것은 #72). 그 전에 만든 #70은 적외선 카메라의 드라이버가 빠져 있어 카메라가 하나도 잡히지 않습니다(아래 "카메라").

## 바뀐 것

| 무엇 | 어디 |
|---|---|
| 커널 패치 7개: Wi-Fi 절전, 터치, Type Cover, IPU3 카메라, 센서 해상도, Wi-Fi 이름, 센서별 카메라 등록 | [`kernel/surface_patch/`](../kernel/surface_patch/README.md) |
| 커널 설정: 터치, 배터리(SAN), 버튼, 커버, 온도, IPU3 카메라, S0ix 측정 | `kernel/configure_whl.py` |
| Wi-Fi와 IPU3 펌웨어(커밋과 sha256 고정) | `build.sh`의 `SURFACE_FW` |
| 터치 도구 iptsd를 `build.sh`가 직접 빌드 | `tools/build_surface_tools.sh` |
| SP5 터치스크린 인식과 설정 | `usb/surface/iptsd-run.sh`, `iptsd-surface-pro-5.conf` |
| RAM 4GB 이하에서 압축 스왑(zram) 켬(`ZRAM`으로 변경 가능) | `usb/hook.sh`의 `gbos_zram_swap` |
| sleep-guard를 SP5에서 실행하지 않음(`SLEEP_GUARD`로 변경 가능), Laptop 7용 카메라 서비스는 Laptop 7에서만 실행 | `usb/hook.sh`의 `gbos_surface_services` |
| 절전 기록: 잠든 시간, S0ix 시간, 깨운 원인, 배터리 소모 | `usb/surface/sleep-log.sh` |
| 카메라: 전면(OV5693)과 후면(OV8865)을 Android 카메라로 연결 | `kernel/ipu3-input.c`, `kernel/ipu6-loopback.c`, `usb/installer/bin/ipu6-camera-bridge.sh`, `usb/installer/bin/ipu3/` |
| 자동 회전: 센서 드라이버(Sensors HAL)가 SP5를 알아보게 하고 SP5용으로 빌드 | `sensors/trogdor/`, `usb/surface/android.hardware.sensors@2.1-trogdor-subhal.so`, `usb/sensor_vendor_overlay.sh` |
| 태블릿 모드: 커버를 떼거나 뒤로 접으면 Android에 알리는 스위치 | `tabletsw/tablet-switch.c`, `usb/tablet_mode.sh`, `usb/hook.sh`의 `gbos_tablet_mode_config` |

다른 기기에 대한 영향: 자동 회전과 태블릿 모드의 변경은 SP5의 SKU에서만 켜지고, Latitude 7320의 동작은 그대로입니다. zram은 RAM이 4GB 이하인 모든 기기에서 켜집니다. Pro 4/5/6, Book, Laptop 1/2는 같은 부품의 드라이버를 함께 얻습니다. sleep-guard는 SP5 외의 Surface에서는 예전처럼 실행됩니다.

## 빌드

```sh
docker build --platform linux/amd64 -t gbos-kbuild kernel/docker   # 빌드 환경 (한 번만)
sh kernel/fetch_kernel_sources.sh   # 커널 소스와 컴파일러 (한 번만)
sh kernel/build_kernel.sh           # usb/out/BOOTX64.EFI 와 usb/modules/
GBOS_FINGERPRINT=0 ./build.sh --looper --data-size 16  # 데이터가 USB에 저장되는 이미지 (32GB 이상 USB). Google OS를 내려받는다
```

- **4GB 기본형을 USB로 시험할 때는 `--looper`를 씁니다.** 설치용 이미지(`--standard`)의 라이브 모드는 `/data` 전체를 메모리에 두므로 4GB에서는 메모리가 부족해지기 쉽습니다.
- `GBOS_FINGERPRINT=0`은 Latitude 7320용 지문 모듈을 새로 빌드하지 않고 저장소에 있는 파일을 씁니다(SP5에서는 쓰이지 않음). 이 옵션이 없으면 `gbos-erofs` 도커 이미지 등이 없을 때 그 단계에서 빌드가 멈춥니다.
- 이미지 조립에도 도커가 필요합니다. 빈 디스크 공간은 약 35GB가 필요합니다.
- gitlab.com이 요청이 많다며 막으면(429) 빌드가 이유를 알리고 끝납니다. 잠시 뒤 다시 실행하면 받은 것은 두고 이어서 합니다.
- `--standard`는 내장 디스크에 설치할 때 씁니다. 설치한 뒤에는 데이터가 디스크에 저장됩니다.
- 옵션 없이 실행하면 빌드하는 PC에 맞춘 이미지가 기본값이므로, 다른 PC에서 만들 때는 둘 중 하나를 꼭 붙여야 합니다.

**커널을 먼저 빌드해야 합니다.** `usb/modules/`가 없으면 `build.sh`는 배포된 커널 #68용 모듈을 받는데, 그 조합에는 SP5 드라이버가 없습니다.

## 근거의 종류

| 표시 | 뜻 |
|---|---|
| **[펌웨어]** | [linux-surface/acpidumps](https://github.com/linux-surface/acpidumps)의 `surface_pro_5` 실기 ACPI 덤프에서 읽음 |
| **[소스]** | 이 저장소, 또는 고정된 커널 소스(`3938c8d`)와 배포 커널 #68의 내장 설정에서 확인 |
| **[문헌]** | linux-surface 위키·이슈의 사용자 보고. 일반 리눅스 기준이며 이 OS에서 확인한 것이 아님 |

## 기능별 상태

| 기능 | 하드웨어 | 배포 커널 #68 | 이 브랜치 | 일반 리눅스에서 [문헌] |
|---|---|---|---|---|
| CPU | Core m3-7Y30 / i5-7300U / i7-7660U | 될 것으로 봄. 같은 m3-7Y30을 쓰는 Fujitsu V727이 부팅함 | 변경 없음 | - |
| 화면 | 2736x1824, 3:2, 267 PPI, i915 | 될 것으로 봄. DMC 펌웨어 `kbl_dmc`가 묶음에 있음 | 변경 없음. 자동 배율(240 dpi)은 실기 확인 | 됨 |
| 터치, 펜 | IPTS (MEI `8086:9d3e`), HID `1B96:001F` | **안 됨**: 드라이버 없음 | 드라이버, IOMMU 예외, iptsd 추가 | 됨 |
| 후면 카메라 | OV8865, CSI 링크 0, 4레인, VCM(초점) 있음 | **안 됨** | 커널 드라이버와 브리지 추가. 1280x720, 자동 초점 | 됨 |
| 전면 카메라 | OV5693, CSI 링크 1, 2레인 | **안 됨** | 위와 같음 | 됨 (어둡다는 보고) |
| IR 카메라 | OV7251, CSI 링크 2, 1레인 | 안 됨 | 쓰지 않음. 다른 카메라를 위해 드라이버만 넣음 | 안 됨 |
| 절전 | S0ix(s2idle) 전용 기기 | **안 됨**: sleep-guard가 막음 | 막던 것을 제거하고 기록을 추가. S0ix 도달은 실기 확인 | 됨 |
| Wi-Fi | Marvell 88W8897 (PCIe `11ab:2b38`) | **안 됨**: 드라이버는 있으나 펌웨어가 묶음에 없음 | 펌웨어, 패치, `wlan0` 이름 추가 | 됨 |
| 블루투스 | 같은 칩, USB | Wi-Fi 펌웨어가 올라와야 동작 | 위와 같음 | 됨 (BLE 주의) |
| 배터리, 충전 | SAM 경유 ACPI | **안 됨**: `SURFACE_ACPI_NOTIFY` 꺼짐 | 옵션 켬 | 됨 |
| 전원·볼륨 버튼 | `MSHW0040` | **안 됨**: `INPUT_SOC_BUTTON_ARRAY` 꺼짐 | 옵션 켬 | 됨 |
| 커버 여닫기로 깨우기 | GPE 0x4F | 안 됨: `SURFACE_GPE` 꺼짐 | 옵션 켬. 아래 주의 참고 | 됨 |
| Type Cover | USB HID | 키보드·터치패드는 될 것으로 봄 | 태블릿 모드·백라이트 패치, 커버를 보고 태블릿 모드를 바꾸는 프로그램 | 됨 |
| 가속도, 자이로, 조도 | Intel ISH (`8086:9d35`) | 커널 드라이버는 있으나 Android가 쓰지 못함 | 센서 HAL을 SP5에도 켬. 축 방향은 실기 확인. 자동 밝기는 켜지 않음 | 됨 |
| 소리 | HDA | 될 것으로 봄. SP4 보고에는 마이크만 확인 | 변경 없음. 실기 확인 | 됨 |

## 터치

1. `0002-ipts.patch`가 `CONFIG_HID_IPTS`와 IOMMU 예외를 추가합니다. 이 커널은 `INTEL_IOMMU_DEFAULT_ON=y`라서 예외가 없으면 DMAR 오류가 납니다.
2. 드라이버는 원시 정전 데이터만 넘깁니다. 멀티터치로 바꾸는 것은 사용자 공간의 iptsd입니다. 이 저장소가 이미 쓰는 `alex-lentz/iptsd` 포크를 그대로 씁니다.
3. `iptsd-run.sh`가 HID `1B96:001F`를 찾아 SP5 설정(25.98 x 17.32 cm, X/Y 반전)으로 iptsd를 띄웁니다. 설정값은 iptsd의 `surface-pro-5.conf` 프리셋과 같습니다.
4. 절전에 들어가면 터치 장치가 사라졌다가 깨어날 때 다시 생깁니다. 스크립트가 이를 기다렸다가 iptsd를 다시 띄웁니다. 실기에서 얼마나 걸리는지 확인해야 합니다.
5. 로그: `gbos/logs/boot-N/iptsd.txt`.

## 카메라

**하드웨어 [펌웨어].** 세 센서 모두 전원 제어 칩이 `INT3472` "discrete" 방식입니다(CLDB 종류 1). TPS68470이 아니므로 Latitude 7320용 PMIC 패치와는 무관합니다.
GPIO는 후면이 클럭 139, 리셋 133, 표시등 151이고 전면이 클럭 140, 리셋 132, 표시등 150입니다. 메인 클럭은 19.2 MHz입니다.

**알려진 드라이버 문제 [문헌]와 이 커널의 상태 [소스]**

| 문제 | 이 커널 6.18.21 |
|---|---|
| 6.19부터 `dw9719`(초점 모터)의 id 테이블이 빠져 카메라가 하나도 안 잡힘 | **해당 없음.** 테이블이 있음 |
| `ov8865`·`ov5693`이 해상도 변경을 센서에 쓰지 않아 최대 해상도 외에는 한 장 뒤 멈춤 | **해당됨.** 모드 설정이 전원 켤 때만 호출됨. `0005`가 스트림 시작 때 다시 쓰도록 고침 |
| 펌웨어에 적힌 센서(전면, 후면, IR)의 드라이버가 **모두** 있어야 카메라가 하나라도 잡힘 | **해당됨.** 커널 #70에는 IR(OV7251) 드라이버가 없었음. #72에 드라이버를 넣고, `0007`로 센서마다 따로 등록되게 고침 |
| 펌웨어는 두 센서가 모두 180° 돌아가 있다고 하지만 실제와 다름 | 같은 기종의 실측 보고를 따라 후면은 상하만 뒤집고 전면은 그대로 둠. 실기 확인 |
| 후면 표시등으로 적힌 GPIO 151이 실제로는 전원이라는 보고(최근 커널에서는 불필요하다고 함) | 실기 확인. 후면만 인식되지 않으면 첫 번째 의심 대상 |

**Android로 넘기는 방법.** Google 이미지에는 IPU3용 카메라 드라이버가 없습니다. 그래서 Latitude 7320에서 쓰는 브리지에 IPU3 입력부를 더했습니다.

1. `ipu3-cio2`가 센서의 원본 프레임을 받습니다. 센서는 2x2로 묶은 모드(전면 1296x972, 후면 1632x1224)로 동작합니다.
2. 브리지(`installer/bin/ipu3/ipu6-loopback`)가 프레임을 풀어 노출, 흰색 균형, 초점(후면)을 맞추고 1280x720 영상으로 바꿉니다. GPU로 변환하고, GPU를 쓸 수 없으면 CPU로 합니다.
3. 결과는 가상 카메라(전면 `/dev/video64`, 후면 `/dev/video65`)로 나가고 Android의 USB 카메라 HAL이 이를 읽습니다.
4. 마지막 앱이 카메라를 닫고 5초가 지나면 센서를 끕니다. 카메라 표시등이 꺼지고 절전에 들어갈 수 있습니다.

색 보정값은 이 센서용으로 측정한 것이 없어 일반값을 씁니다. IPU3의 하드웨어 이미지 처리기(ImgU)는 쓰지 않습니다. 속도가 부족하면 그것이 다음 방법입니다.

**설정(`gbos.cfg`).** `./build.sh`로 만든 이미지에서는 카메라가 켜져 있습니다. 저장소의 기본값은 꺼짐(`CAMERA_BRIDGE=0`)입니다.

| 설정 | 뜻 |
|---|---|
| `CAMERA_BRIDGE` | `1` 켬, `0` 끔 |
| `CAMERA_REAR=0` | 전면만 사용 |
| `CAMERA_FRONT_ROTATION`, `CAMERA_REAR_ROTATION` | 방향이 틀릴 때: `0` 그대로, `180` 반 바퀴, `flip` 상하만, `mirror` 좌우만. 기본값은 전면 `0`, 후면 `flip` |
| `CAMERA_IDLE_STOP` | 앱이 닫힌 뒤 센서를 끌 때까지의 초(기본 5, `0`은 끄지 않음) |

**실기에서만 알 수 있는 것.** 센서가 실제로 잡히는지, 방향과 색, 초점 범위, 팬 없는 m3에서의 속도와 발열입니다.
로그는 `gbos/logs/boot-N/`의 `camera-bridge-setup.txt`, `camera-bridge-runtime.txt`(전면), `camera-bridge-rear-runtime.txt`(후면), `camera.txt`(센서 인식)입니다. 전면이 잡히지 않으면 후면도 시작하지 않습니다.

## 절전

펌웨어에 `Low Power S0 Idle`이 켜져 있습니다 [펌웨어]. 이 기기의 절전은 s2idle이고, 전력을 아끼려면 S0ix까지 내려가야 합니다.

1. **`sleep-guard.sh`.** Laptop 7용이며 `gbos_nos2idle` 웨이크락을 잡아 절전을 계속 막습니다. 예전에는 제품명에 `Surface`가 있으면 모두 실행했습니다. 이제 SP5에서는 실행하지 않습니다.
   절전에서 깨어나지 못하면 `gbos.cfg`에 `SLEEP_GUARD=1`을 넣어 되돌릴 수 있습니다.
2. **Wi-Fi 패치(`0001-mwifiex.patch`).** 칩이 고정 LTR 값을 보고해 S0ix 진입을 막습니다. SP5는 SKU로 이 패치의 대상에 들어 있습니다.
3. **`INTEL_PMC_CORE`.** 배포 커널에는 없습니다. `configure_whl.py`가 요청했지만 의존하는 `INTEL_VSEC`이 꺼져 있어 조용히 빠졌습니다. 이제 켜집니다.
   이것이 있어야 `slp_s0_residency_usec`로 S0ix 진입 여부를 측정할 수 있습니다. SP5만이 아니라 다른 Intel 노트북에도 해당합니다.
4. **커버.** `surface_gpe`가 있어야 커버로 깨어나지만, SP4·SP5에서 커버를 닫을 때도 깨어난다는 보고가 있습니다. 그러면 `/lib/modules`에서 이 모듈만 빼고 시험합니다.
5. **카메라.** 앱이 카메라를 닫으면 5초 뒤 센서가 꺼지므로 절전을 막지 않습니다.
6. **블루투스.** Marvell 펌웨어 버그로 BLE 기기(Surface Pen 포함)가 페어링되어 있기만 해도 S0ix에 못 들어간다고 합니다. 소프트웨어로 고칠 수 없습니다.

**절전 기록.** `gbos/logs/boot-N/sleep.txt`에 화면이 꺼질 때마다 다음이 남습니다. 기록만 하고 절전 동작은 바꾸지 않습니다.

| 기록 | 뜻 |
|---|---|
| `slept 600 s in 1 suspend(s), of that 590 s in S0ix` | 정상. 깊은 절전까지 내려감 |
| `slept 600 s ..., of that 0 s in S0ix` | 잠들었지만 어떤 부품이 켜져 있어 배터리가 빨리 닳음. 원인을 찾을 자료가 `sleep-s0ix.txt`에 한 번 저장됨 |
| `suspend failed ...: device '...'` | 그 장치의 드라이버가 절전을 거부함 |
| `awake for 60 s with the screen off` | 화면은 꺼졌지만 잠들지 않음. 아래에 막고 있는 것이 적힘 |
| `screen on after ...` | 합계, 배터리 변화와 평균 소모, 깨어난 뒤 Wi-Fi와 터치가 돌아왔는지 |
| 기록이 `screen off`나 `slept`로 끝남 | 깨어나지 못함. `SLEEP_GUARD=1`로 절전을 막을 수 있음 |

**시험 방법.** 배터리로 10분 이상 화면을 끈 뒤 켜서 `sleep.txt`를 봅니다. 전원 버튼, 커버 열기로 각각 깨워 봅니다.

## 자동 회전과 태블릿 모드

| 상태 | Android | 화면 방향 | 화상 키보드 |
|---|---|---|---|
| 커버를 펴서 붙임 | 노트북 | 가로로 고정 | 물리 키보드가 있으므로 나오지 않음 |
| 커버를 뗌 | 태블릿 | 기울이는 대로 회전 | 글 입력 칸을 누르면 나옴 |
| 커버를 뒤로 접음 | 태블릿 | 기울이는 대로 회전 | 나옴 |
| 커버를 닫음 | 덮개 닫힘 | - | - |

"커버를 펴면 가로 고정, 태블릿이면 회전"은 Google이 노트북용으로 정한 동작이며 그대로 두었습니다. 자동 회전 설정은 Google의 기본값이 꺼짐이라 **처음 한 번만** 켭니다. 그 뒤에 빠른 설정에서 끄면 꺼진 채로 있습니다.

1. **센서.** 커널은 ISH의 센서를 HID 센서로 내놓지만 Google의 드라이버는 이를 모릅니다. Latitude 7320에서 자동 회전이 확인된 드라이버를 SP5도 알아보게 했습니다.
2. **커버.** SP5에는 태블릿 모드 스위치가 Type Cover 안에만 있어서, 커버를 떼면 스위치도 사라져 Android는 노트북으로 압니다. `tablet-switch`가 커버의 유무와 접힘을 보고 가상 스위치를 만들어 알려 줍니다.
   커버 자체의 스위치는 닫을 때도 "태블릿"이라고 하므로 Android가 무시하게 했습니다.
3. **다시 붙일 때.** Google의 코드는 노트북 상태에서 방향을 가로로 고정하지만, 세로로 서 있던 화면을 다시 돌리지는 않습니다. `tablet_mode.sh`가 돌리게 합니다.
4. **지연.** 커버를 떼면 2초 뒤, 뒤로 접으면 0.7초 뒤에 바뀝니다. 절전에서 깨어날 때 커버가 잠깐 끊겼다 붙는 것을 "뗌"으로 보지 않기 위해서입니다. 다시 붙이면 거의 바로 바뀝니다.

뒤로 접은 것은 `045e:09c0` 커버(2017년형)에서만 알 수 있습니다. 다른 Type Cover는 붙임과 뗌만 구별합니다.

**설정(`gbos.cfg`).**

| 설정 | 뜻 |
|---|---|
| `SENSOR_ROTATION=90`, `180`, `270` | 화면이 엉뚱한 방향으로 돌 때: 기기를 바로 세웠을 때 화면이 시계 방향으로 몇 도 돌아가 있는지 |
| `ROTATION_ALWAYS=1` | 커버가 붙어 있어도 회전 |
| `TABLET_KEYBOARD=0` | 뒤로 접었을 때 화상 키보드를 켜지 않음 |
| `TABLET_MODE=0` | 태블릿 모드 기능을 끔 |
| `SENSOR_HAL=0` | 자동 회전을 끔 |

**실기에서만 알 수 있는 것.** 센서가 실제로 잡히는지, 회전 방향이 맞는지, 가지고 있는 커버의 이름과 접힘 값이 예상과 같은지입니다.
로그는 `gbos/logs/boot-N/`의 `tablet-switch.txt`(커버를 어떻게 보았는지), `tablet-mode.txt`(Android의 상태), `sensors.txt`, `sensor-trial.txt`(센서)입니다.

자동 밝기는 켜지 않았습니다. Latitude 7320용 밝기 곡선은 그 화면에 맞춘 값이라 SP5에는 새로 정해야 합니다.

## 기본형(4GB)에서의 메모리

저장소의 시험 목록에 RAM이 적힌 기기는 모두 8GB 이상이고, 4GB에서 이 OS가 쓸 만한지는 알려진 바가 없습니다.

- `usb/hook.sh`는 Google의 메모리 관리 서비스(`mmd`: zram 24GB, 디스크 스왑 8GB)를 빼기 때문에, 원래는 스왑이 전혀 없었습니다.
- 이제 RAM이 4GB 이하이면 부팅 초기에 RAM의 75%(약 2.9GB) 크기로 zram을 켭니다. 압축은 CPU 부담이 가장 작은 lz4이고, 디스크에는 쓰지 않습니다.
- `gbos.cfg`의 `ZRAM`으로 바꿀 수 있습니다: `auto`(기본), `0`(끔), `10`~`200`(RAM 대비 %).
- 로그: `hook: zram swap: ...` (`gbos/logs/boot-N/kmsg.log`).

## 확인한 것과 확인하지 못한 것

터치, zram, `./build.sh` 전체는 커널 #70으로 시험했습니다. #72는 카메라 관련 두 가지(`0007` 패치, OV7251 드라이버)만 다릅니다.

| 항목 | 결과 |
|---|---|
| 패치 적용 | 프로젝트 패치를 적용한 소스에 모두 적용됨. 다시 실행해도 안전하고, 실패하면 원래대로 되돌림 |
| 전체 커널 빌드 | `kernel/build_kernel.sh`로 끝까지 빌드됨. 프로젝트 컴파일러(clang-r584948b) 사용, 모듈 464개. 새로 넣거나 고친 드라이버의 컴파일 경고 없음. 배포 커널과 설정을 비교하면 추가한 옵션과 그 의존 항목만 다름 |
| QEMU 부팅 | 커널 #72로 `run_isa_qemu.py` 통과(`ISA_EMU_TEST_PASS`) |
| 새 모듈 적재 | SP5용 드라이버(카메라 센서 3개 포함)와 i915, Wi-Fi, 블루투스 모듈이 커널 #72의 QEMU에서 모두 적재됨. `surface_gpe`는 DMI를 SP5로 흉내 냈을 때 적재됨. **실제 하드웨어와 붙는지는 확인하지 못함** |
| 터치 | 가상의 `1B96:001F` 장치를 QEMU에 만들어 실제 `iptsd-run.sh`와 iptsd로 시험. 두 손가락이 동시에 잡히고, 좌표가 SP5 설정대로 반전되며, 떼면 사라짐. 새 커널에서 32회 중 31회 통과. 1회는 시험 프로그램이 장치를 기다리지 않고 바로 끝났으며, 같은 조건으로 재현되지 않아 원인을 모름 |
| 카메라 | 흉내 낸 IPU3 수신기와 센서 2개를 QEMU에 만들어(`tools/fake_ipu3.c`) 실제 커널, 실행 스크립트, 브리지(CPU)로 시험(`tools/test_ipu3_bridge_qemu.py`). 두 카메라의 색과 방향이 맞고, 밝기가 안정되며, 후면이 초점 위치를 찾고, 쓰지 않으면 센서가 꺼지고, 모든 장치를 절전시켰다가 깨운 뒤에도 두 카메라가 다시 나옴. GPU 변환은 소프트웨어 Vulkan에서 CPU 변환과 같은 결과(`tools/test_ipu6_gpu.sh`). **실제 센서의 색, 방향, 초점 범위, 속도는 확인하지 못함** |
| 절전 | 가상 머신의 모든 장치(흉내 낸 카메라 포함)가 절전과 복귀를 마침(커널의 `pm_test`). SP5의 실제 장치는 아님. 기록 스크립트는 흉내 낸 값(`tools/test_sleep_log.sh`)과 커널 #72에서 시험. **S0ix 도달과 실제로 깨어나는지는 확인하지 못함** |
| 자동 회전과 태블릿 모드 | 흉내 낸 커버, 덮개, 센서 허브를 QEMU에 만들어(`tools/fake_surface_hid.c`) 커널 #72의 실제 드라이버로 시험(`tools/test_surface_tablet_qemu.py`). 커버를 붙이기, 접기, 펴기, 닫기, 천천히 열기, 떼기, 접은 채로 붙이기, 잠깐 끊김에서 모두 맞는 상태가 나옴. 가속도, 자이로, 조도 센서가 센서 드라이버가 기대하는 형식으로 나오고 10Hz로 돎. **실제 커버와 센서, 회전 방향은 확인하지 못함** |
| zram | 새 커널로 QEMU에서 시험. 4GB에서 2,879MB가 켜지고 `switch_root` 뒤에도 유지됨. 8GB에서는 켜지지 않음. RAM을 1GB로 줄여 메모리를 채우면 zram 없이는 커널이 멈추고, 있으면 파일이 모두 온전함. **실제로 앱을 쓸 때의 체감은 확인하지 못함** |
| 스크립트 | `tools/test_iptsd_run.sh`, `tools/test_surface_services.sh`, `tools/test_zram_swap.sh`, `tools/test_ipu6_camera_bridge.sh`, `tools/test_ipu3_input.sh`, `tools/test_ipu6_loopback.sh`, `tools/test_sleep_log.sh`, `tools/test_tablet_switch.sh`, `tools/test_tablet_mode.sh`, `tools/test_sensor_hal_enable.sh` 통과 |
| `./build.sh` 전체 | 새로 받은 브랜치와 커널 빌드 결과물로 `GBOS_FINGERPRINT=0 ./build.sh --looper --data-size 16`을 끝까지 실행해 이미지(26.4GB)를 만듦. 이미지 조립용 컨테이너는 Alpine 대신 Ubuntu의 같은 도구를 사용 |
| 이미지 부팅 | QEMU 10.2(UEFI, RAM 4GB, SP5의 DMI, KVM 없음)에서 Android 부팅 완료(`sys.boot_completed=1`)까지 확인. `/data`는 USB의 `GBOS_DATA`, zram 스왑 2.9GB 유지, 메모리 부족이나 충돌 기록 없음, 터치 서비스가 시작되어 장치를 기다림. 화면은 가상 GPU로 그린 것이라 Intel 그래픽은 확인하지 못함. Ubuntu 24.04의 QEMU 8.2에서는 Android `init`이 SIGSEGV로 죽지만, 배포 커널 #68도 똑같으므로 이 변경과 무관함(`docs/proxmox-ve.md`에 적힌 에뮬레이션 문제) |
| Android의 카메라 인식 | 같은 이미지에 커널 #72, 새 스크립트, 흉내 낸 센서를 넣고 부팅. Android의 카메라 목록(`dumpsys media.camera`)에 전면(Front)과 후면(Back)이 모두 나오고, 쓰지 않으면 센서가 꺼지며, 절전 기록이 시작됨. 에뮬레이션이 느려 화면 처리가 60초 넘게 막히면서 `system_server`가 한 번 다시 시작한 부팅이 있었음(기록에 카메라 관련 흔적 없음). **카메라 앱으로 촬영하는 것은 확인하지 못함** |
| Android의 회전과 태블릿 모드 | 같은 방법으로 흉내 낸 커버, 덮개, 센서를 붙여 부팅. Android의 센서 목록에 가속도, 자이로, 조도가 나옴. 커버를 펴서 붙이면 노트북 상태로 가로 고정, 떼거나 뒤로 접으면 태블릿 상태로 기울이는 대로 회전, 세로에서 다시 붙이면 가로로 돌아옴, 닫으면 덮개 닫힘. 화상 키보드 설정은 뒤로 접었을 때만 켜짐. 자동 회전을 끄거나 방향을 잠그면 그대로 따름. 네 방향 모두 돌고, `SENSOR_ROTATION=180`이면 모두 반대로 돎(90과 270은 단위 시험만). 화면이 느리게 그려져(소프트웨어) 회전에 걸리는 시간은 확인하지 못함. 처음 부팅에서는 과부하로 `system_server`가 두 번 다시 시작했고, 시험용으로 감시 시간을 늘린 뒤에는 없었음 |
| 실기 | **하지 않음.** 부팅, Wi-Fi, 배터리, 버튼, 카메라 센서 인식, 절전은 실기에서만 확인할 수 있음 |

## 진행 순서

| 단계 | 내용 | 실기에서 확인할 것 |
|---|---|---|
| 1 (구현함, 실기 확인 전) | 커널 패치·설정·펌웨어, SKU로 기기 판별, sleep-guard와 카메라 서비스 분리, iptsd의 SP5 설정, 4GB용 zram | 부팅, 화면, Wi-Fi, 터치, 배터리, 버튼 |
| 2 (구현함, 실기 확인 전) | 절전: S0ix 기록, 커버 동작, 절전 뒤 Wi-Fi·터치 복귀 | 절전과 깨우기 반복, 배터리 소모 |
| 3 (구현함, 실기 확인 전) | 카메라: 센서 인식, 원본 프레임 수신, 브리지와 HAL 연결 | 전면 먼저, 다음 후면. 색, 방향, 초점, 속도 |
| 4 (구현함, 실기 확인 전) | 자동 회전, 태블릿 모드 | 네 방향으로 돌려 보기, 커버를 떼고 접고 닫기, 화상 키보드, 깨어날 때 화면이 깜박이지 않는지 |
| 남은 것 | 자동 밝기 | 밝기 곡선 |

각 단계의 결과는 스틱의 `gbos/logs/boot-N/` 로그로 판단합니다. 커널과 모듈은 이 저장소에서 빌드하고, 최종 이미지는 Google OS가 들어가 공유할 수 없으므로 사용자가 `./build.sh`로 만듭니다.

## 참고

- linux-surface 위키: [지원표](https://github.com/linux-surface/linux-surface/wiki/Supported-Devices-and-Features), [Surface Pro 5](https://github.com/linux-surface/linux-surface/wiki/Surface-Pro-5), [카메라](https://github.com/linux-surface/linux-surface/wiki/Camera-Support), [Marvell 88W8897](https://github.com/linux-surface/linux-surface/wiki/Marvell-88W8897-quirks)
- 카메라 해상도 문제의 측정과 수정: [EberhartLeberhart/surface-kamera-treiber](https://github.com/EberhartLeberhart/surface-kamera-treiber)
- 사양: [Microsoft 지원 문서](https://support.microsoft.com/en-US/Surface/models/surface-pro-5th-gen-specs-and-features), [AnandTech 리뷰](https://anandtech.com/show/11538)
