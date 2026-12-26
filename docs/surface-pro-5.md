# Surface Pro 5 (2017, 모델 1796) 지원 조사

작성: 2026-12-26. **조사 단계 문서입니다. 아직 커널도 이미지도 만들지 않았고, 실기에서 확인한 것은 없습니다.**

대상은 LTE가 없는 Surface Pro 5세대입니다. DMI 제품명은 그냥 `Surface Pro`이고 SKU가 `Surface_Pro_1796`(LTE는 `Surface_Pro_1807`)이므로,
기기 판별은 반드시 **SKU**로 해야 합니다.

## 결론

- 필요한 드라이버는 모두 있습니다. 메인라인에 있거나 [linux-surface](https://github.com/linux-surface/linux-surface)의 6.18용 패치에 있고, 이 프로젝트 커널(6.18.21) 위에서 컴파일됩니다.
- 지금 배포 중인 커널 #68로는 터치, 카메라, 배터리 표시, 볼륨 버튼이 동작할 수 없습니다. 해당 옵션이 꺼져 있습니다.
- 절전은 커널 문제 이전에 `usb/surface/sleep-guard.sh`가 막습니다. Surface Laptop 7용인데 제품명에 `Surface`가 들어가면 모두 실행됩니다.
- 난이도: 터치·배터리·버튼은 낮음, 절전은 중간(실기에서 반복 시험 필요), 카메라는 높음(Android 쪽 연결이 필요).

## 근거의 종류

| 표시 | 뜻 |
|---|---|
| **[펌웨어]** | [linux-surface/acpidumps](https://github.com/linux-surface/acpidumps)의 `surface_pro_5` 실기 ACPI 덤프에서 읽음 |
| **[소스]** | 이 저장소, 또는 고정된 커널 소스(`3938c8d`)와 배포 커널 #68의 내장 설정에서 확인 |
| **[컴파일]** | 아래 "패치 적용 시험"에서 확인 |
| **[문헌]** | linux-surface 위키·이슈의 사용자 보고. 일반 리눅스 기준이며 이 OS에서 확인한 것이 아님 |

## 기능별 상태

| 기능 | 하드웨어 | 현재 (#68) | 필요한 작업 | 일반 리눅스에서 [문헌] |
|---|---|---|---|---|
| CPU | Core m3-7Y30 / i5-7300U / i7-7660U | 될 것으로 봄. 같은 m3-7Y30을 쓰는 Fujitsu V727이 부팅함 | 없음 | - |
| 화면 | 2736x1824, 3:2, 267 PPI, i915 | 될 것으로 봄. DMC 펌웨어 `kbl_dmc`가 묶음에 있음 | 자동 배율(240 dpi) 확인 | 됨 |
| 터치, 펜 | IPTS (MEI `8086:9d3e`), HID `1B96:001F` | **안 됨**: 드라이버 없음 | `HID_IPTS` 패치 + IOMMU 예외 + iptsd | 됨 |
| 후면 카메라 | OV8865, CSI 링크 0, 4레인, VCM(초점) 있음 | **안 됨** | IPU3 드라이버 + 브리지 | 됨 |
| 전면 카메라 | OV5693, CSI 링크 1, 2레인 | **안 됨** | 위와 같음 | 됨 (어둡다는 보고) |
| IR 카메라 | OV7251, CSI 링크 2, 1레인 | 안 됨 | 이번 범위에서 제외 | 안 됨 |
| 절전 | S0ix(s2idle) 전용 기기 | **안 됨**: sleep-guard가 막음 | 아래 "절전" | 됨 |
| Wi-Fi | Marvell 88W8897 (PCIe `11ab:2b38`) | **안 됨**: 드라이버는 있으나 펌웨어가 묶음에 없음 | `mrvl/pcie8897_uapsta.bin` + 패치 | 됨 |
| 블루투스 | 같은 칩, USB | Wi-Fi 펌웨어가 올라와야 동작 | 위와 같음 | 됨 (BLE 주의) |
| 배터리, 충전 | SAM 경유 ACPI | **안 됨**: `SURFACE_ACPI_NOTIFY` 꺼짐 | 옵션 켜기 | 됨 |
| 전원·볼륨 버튼 | `MSHW0040` | **안 됨**: `INPUT_SOC_BUTTON_ARRAY` 꺼짐 | 옵션 켜기 | 됨 |
| 커버 여닫기로 깨우기 | GPE 0x4F | 안 됨: `SURFACE_GPE` 꺼짐 | 옵션 켜기. 아래 주의 참고 | 됨 |
| Type Cover | USB HID | 키보드·터치패드는 될 것으로 봄 | 태블릿 모드·백라이트 패치 | 됨 |
| 가속도, 자이로, 조도 | Intel ISH (`8086:9d35`) | 커널 드라이버는 있음 | 센서 HAL을 SP5에도 켜고 축 방향 보정 | 됨 |
| 소리 | HDA | 될 것으로 봄. SP4 보고에는 마이크만 확인 | 실기 확인 | 됨 |

## 터치

1. `patches/6.18/0005-ipts.patch`가 `CONFIG_HID_IPTS`와 IOMMU 예외를 추가합니다. 이 커널은 `INTEL_IOMMU_DEFAULT_ON=y`라서 예외가 없으면 DMAR 오류가 납니다.
2. 드라이버는 원시 정전 데이터만 넘깁니다. 멀티터치로 바꾸는 것은 사용자 공간의 iptsd입니다.
3. 이 저장소가 이미 쓰는 `alex-lentz/iptsd` 포크에 SP5 설정(`surface-pro-5.conf`: `1B96:001F`, 25.98 x 17.32 cm, X/Y 반전)이 들어 있습니다.
4. `usb/surface/iptsd-run.sh`는 Laptop 7의 터치패드(`045E:0C9F`)만 찾습니다. SP5의 터치스크린도 찾게 하고, 설정 파일을 기기별로 나눠야 합니다.
   프리셋은 `/usr/share`에서 읽으므로 Android에서는 `IPTSD_CONFIG_FILE`로 넘기는 파일에 SP5 값을 직접 적어야 합니다.
5. iptsd 바이너리는 커밋되지 않고 `build.sh`가 받거나 빌드하지도 않습니다. `tools/build_surface_tools.sh`를 따로 돌려야 하므로, SP5 이미지에서는 빠지지 않게 묶어야 합니다.
6. 실기 확인: 절전에서 깨어난 뒤 터치가 돌아오는지. `iptsd-run.sh`는 iptsd가 죽으면 다시 띄우도록 되어 있습니다.

## 카메라

**하드웨어 [펌웨어].** 세 센서 모두 전원 제어 칩이 `INT3472` "discrete" 방식입니다(CLDB 종류 1). TPS68470이 아니므로 Latitude 7320용 PMIC 패치와는 무관합니다.
GPIO는 후면이 클럭 139, 리셋 133, 표시등 151이고 전면이 클럭 140, 리셋 132, 표시등 150입니다. 메인 클럭은 19.2 MHz입니다.

**알려진 드라이버 문제 [문헌]와 이 커널의 상태 [소스]**

| 문제 | 이 커널 6.18.21 |
|---|---|
| 6.19부터 `dw9719`(초점 모터)의 id 테이블이 빠져 카메라가 하나도 안 잡힘 | **해당 없음.** 테이블이 있음 |
| `ov8865`·`ov5693`이 해상도 변경을 센서에 쓰지 않아 최대 해상도 외에는 한 장 뒤 멈춤 | **해당됨.** 모드 설정이 전원 켤 때만 호출됨. 스트림 시작 때 다시 쓰는 작은 패치 필요 |
| 후면 화면이 뒤집힘(펌웨어의 회전값이 틀림) | 브리지에서 보정. 방향은 실기로 확인 |
| 후면 표시등으로 적힌 GPIO 151이 실제로는 전원이라는 보고(최근 커널에서는 불필요하다고 함) | 실기 확인. 후면만 인식되지 않으면 첫 번째 의심 대상 |

**Android로 넘기는 방법.** Google 이미지에는 IPU3용 카메라 드라이버가 없습니다. 두 길이 있습니다.

- **A. 기존 Latitude 7320 브리지 재사용 (권장).** `kernel/ipu6-loopback.c` + `kernel/ipu6-gpu` + `kernel/libcamera-gbos`는 실기에서 사진과 영상까지 확인된 경로입니다.
  바꿀 것은 입력부입니다. IPU3 수신기는 25픽셀을 32바이트에 묶은 형식(`ip3b` 등)을 다중 평면 버퍼로 주므로 풀어 주는 단계, 센서 설정, 색 보정값이 필요합니다.
  Latitude 전면과 달리 두 센서 모두 일반 Bayer라 색 처리는 더 단순합니다. ImgU 펌웨어도 필요 없습니다.
- **B. IPU3의 하드웨어 이미지 처리기(ImgU) 사용.** libcamera의 ipu3 처리기를 Google HAL용 플러그인으로 빌드합니다. CPU·GPU 부담은 작지만 연결이 어렵습니다. A에서 속도가 부족할 때의 다음 단계입니다.

위험: 팬 없는 m3의 GPU로 1080p 변환이 30fps를 따라갈지 모릅니다(Latitude 7320의 Iris Xe에서 프레임당 약 20 ms). 720p로 시작하는 것이 안전합니다.

## 절전

펌웨어에 `Low Power S0 Idle`이 켜져 있습니다 [펌웨어]. 이 기기의 절전은 s2idle이고, 전력을 아끼려면 S0ix까지 내려가야 합니다.

1. **`sleep-guard.sh`를 SP5에서 실행하지 않기.** `gbos_nos2idle` 웨이크락을 잡아 절전을 계속 막습니다. 켜는 조건은 `usb/hook.sh`의 `grep -qi 'Surface'`입니다.
   같은 조건으로 `surface-camera.sh`(Laptop 7의 IPU7용)도 시작되는데, IPU3 드라이버를 켜면 `/dev/media0`이 생겨 실제로 동작하고 `cameraserver`를 죽입니다. 둘 다 기기별로 나눠야 합니다.
2. **Wi-Fi 패치(`0003-mwifiex.patch`).** 칩이 고정 LTR 값을 보고해 S0ix 진입을 막습니다. SP5는 SKU로 이 패치의 대상에 들어 있습니다.
3. **`INTEL_PMC_CORE`.** `configure_whl.py`가 요청하지만 배포 커널에는 없습니다. 의존하는 `INTEL_VSEC`과 `INTEL_PMT_TELEMETRY`가 꺼져 있어 조용히 빠졌습니다.
   이것이 있어야 `slp_s0_residency_usec`로 S0ix 진입 여부를 측정할 수 있습니다. SP5만이 아니라 다른 Intel 노트북에도 해당합니다.
4. **커버.** `surface_gpe`가 있어야 커버로 깨어나지만, SP4·SP5에서 커버를 닫을 때도 깨어난다는 보고가 있습니다. 끌 수 있는 설정을 함께 둡니다.
5. **블루투스.** Marvell 펌웨어 버그로 BLE 기기(Surface Pen 포함)가 페어링되어 있기만 해도 S0ix에 못 들어간다고 합니다. 소프트웨어로 고칠 수 없습니다.

## 기본형(4GB)에서의 메모리

가장 낮은 구성은 m3 / 4GB / 128GB입니다. 저장소의 시험 목록에 RAM이 적힌 기기는 모두 8GB 이상이고, `usb/hook.sh`와 `usb/optimize.sh`가 zram과 스왑을 끕니다.
4GB에서는 앱이 자주 종료될 수 있으므로, 메모리가 작을 때 zram을 켜는 조건을 추가하는 것이 좋습니다.

## 패치 적용 시험

이 프로젝트의 패치를 먼저 적용한 커널 소스에 linux-surface `b9c7ea7`의 6.18 패치 16개를 순서대로 적용했습니다(KernelSU 제외).

- 12개는 그대로 적용됩니다.
- 4개(`0005-ipts`, `0010-surface-typecover`, `0013-cameras`, `0016-hid-surface`)는 `iommu.c`, `hid-multitouch.c`, `tps68470.c`의 일부가 맞지 않았습니다.
  앞의 두 파일은 AOSP 트리와의 문맥 차이라 손으로 맞췄고, `tps68470.c`는 SP5가 쓰지 않는 부분입니다.
- 맞춘 트리에서 배포 커널 설정에 SP5 옵션을 더해 관련 드라이버 디렉터리를 clang 18로 컴파일했고 오류가 없었습니다.
- **하지 않은 것:** 전체 커널 빌드·링크, 프로젝트 표준 컴파일러(clang-r584948b) 사용, QEMU 부팅, 실기 부팅.

SP5에 필요한 것은 `0003`, `0005`, `0010`, `0013`이고, 나머지는 다른 기기용이라 가져오지 않는 편이 안전합니다.

추가할 설정: `HID_IPTS`, `SURFACE_ACPI_NOTIFY`, `SURFACE_GPE`, `INPUT_SOC_BUTTON_ARRAY`, `SENSORS_SURFACE_TEMP`, `STAGING_MEDIA`, `VIDEO_IPU3_CIO2`, `VIDEO_IPU3_IMGU`(B안),
`VIDEO_OV5693`, `VIDEO_OV8865`, `VIDEO_DW9719`, `INTEL_VSEC`, `INTEL_PMT_TELEMETRY`, `INTEL_PMC_CORE`.

추가할 펌웨어(linux-firmware에 있음): `mrvl/pcie8897_uapsta.bin`, B안에서는 `intel/ipu3-fw.bin`(원본 이름 `irci_irci_ecr-master_20161208_0213_20170112_1500.bin`).

## 진행 순서 제안

| 단계 | 내용 | 실기에서 확인할 것 |
|---|---|---|
| 1 | 커널 패치·설정·펌웨어, SKU로 기기 판별, sleep-guard와 카메라 서비스 분리, iptsd의 SP5 설정 | 부팅, 화면, Wi-Fi, 터치, 배터리, 버튼 |
| 2 | 절전: S0ix 측정, 커버 동작, 절전 뒤 Wi-Fi·터치 복귀 | 절전과 깨우기 반복, 배터리 소모 |
| 3 | 카메라: 센서 인식, 원본 프레임 수신, 브리지와 HAL 연결 | 후면 먼저, 다음 전면. 색과 방향 |
| 4 | 자동 회전, 자동 밝기, 태블릿 모드, 4GB용 zram | 화면 방향, 화상 키보드 |

각 단계의 결과는 스틱의 `gbos/logs/boot-N/` 로그로 판단합니다. 커널과 모듈은 이 저장소에서 빌드하고, 최종 이미지는 Google OS가 들어가 공유할 수 없으므로 사용자가 `./build.sh`로 만듭니다.

## 참고

- linux-surface 위키: [지원표](https://github.com/linux-surface/linux-surface/wiki/Supported-Devices-and-Features), [Surface Pro 5](https://github.com/linux-surface/linux-surface/wiki/Surface-Pro-5), [카메라](https://github.com/linux-surface/linux-surface/wiki/Camera-Support), [Marvell 88W8897](https://github.com/linux-surface/linux-surface/wiki/Marvell-88W8897-quirks)
- 카메라 해상도 문제의 측정과 수정: [EberhartLeberhart/surface-kamera-treiber](https://github.com/EberhartLeberhart/surface-kamera-treiber)
- 사양: [Microsoft 지원 문서](https://support.microsoft.com/en-US/Surface/models/surface-pro-5th-gen-specs-and-features), [AnandTech 리뷰](https://anandtech.com/show/11538)
