# PVE-GoogleBookOS

[English](README.md) | **한국어**

Google의 **Googlebook OS**(Android 데스크톱, `lapis` 빌드)를 **Proxmox VE 가상머신**에서 돌리기 위한 프로젝트.
일반 x86 노트북용 gbOS86에서 출발했으며, 노트북 부팅 코드도 그대로 포함합니다.

Google과 무관한 독립 프로젝트입니다. OS 이미지는 저장소에 없고, 빌드할 때 Google의 공개 복구 이미지를 내려받아야합니다.
`usb/patched/`와 `usb/libkm_compat.so`는 Google 라이브러리를 수정한 파일이며 Google의 조건이 적용됩니다.

## 현재 상태 (2026-12-03, 커널 #68, 모듈 r7)

| 항목 | 상태 |
|---|---|
| PVE 9.2.3 라이브 부팅 (`vga: virtio`) | 확인 |
| 웹 콘솔 색상 | 확인 (빨강·파랑 뒤바뀜 해결) |
| 화면 자동 꺼짐 방지 | 확인 |
| 웹 콘솔 마우스 | 동작하지만 상대 좌표 (커서가 어긋남) |
| 화면 속도 | CPU 렌더링이라 느림 |
| 가상 디스크에 설치 후 부팅 | QEMU에서만 확인, 실제 PVE는 미확인 |
| Intel·AMD GPU 패스스루, GVT-g | 미확인 |
| 실제 노트북에서 커널 #68 | 미확인 (이전 커널 결과: [노트북 목록](docs/details.md#tested-laptops)) |

## 필요한 것

- **PVE 노드:** AVX2를 지원하는 CPU, UEFI(OVMF), Secure Boot 끔, VM 메모리 8 GB 이상
- **노드 디스크:** `/root`와 `/var/lib/vz`에 이미지와 그 복사본을 합쳐 **약 14 GB**, VM 디스크용 저장소 64 GB
- **빌드 컴퓨터:** macOS 또는 Linux, Docker, Python 3, 여유 공간 약 35 GB

## 설치

### 1. 이미지 빌드

```sh
git clone https://github.com/nveloper/PVE-GoogleBookOS && cd PVE-GoogleBookOS
./build.sh --standard
```

결과는 `dist/gbOS86-YYYYMMDD.img`입니다.

- 지문 HAL 단계에서 `gbos-erofs`, `gbos-kbuild`, `gbos-ksrc`가 없다며 멈추면 `GBOS_FINGERPRINT=0 ./build.sh --standard`로 이 단계를 건너뛰고 저장소에 있는 파일을 씁니다(Latitude 7320에서만 필요합니다). 빌드하려면 먼저 준비하세요. 내려받는 양이 수 GB입니다.
  ```sh
  docker build -t gbos-erofs tools/erofs-docker
  docker build -t gbos-kbuild kernel/docker
  sh kernel/fetch_kernel_sources.sh
  ```
- macOS에서 colima를 쓰고 저장소가 홈 폴더 밖에 있으면 `colima start --mount 경로:w`로 공유해야 합니다.
- 예전 `usb/modules`가 있으면 지우고 빌드하세요. 커널과 모듈은 같은 빌드여야 합니다.

### 2. PVE로 복사 (빌드 컴퓨터)

```sh
scp dist/gbOS86-YYYYMMDD.img tools/pve_create_vm.sh root@노드IP:/root/
```

### 3. VM 만들고 켜기 (PVE 노드)

```sh
bash /root/pve_create_vm.sh --vmid 212 --gpu virtio --image /root/gbOS86-YYYYMMDD.img
qm start 212
```

웹 UI의 **Console**에서 라이브(1) 또는 설치(2)를 고릅니다. 라이브는 끄면 데이터가 사라집니다.
설치할 때 묻는 시리얼은 `GBOSVM212`(VM 번호에 따라 다름)입니다.

### 4. 설치한 뒤 이미지 떼기

VM을 끄고 실행합니다.

```sh
bash /root/pve_create_vm.sh --vmid 212 --detach-stick
```

## VM 설정 (`gbos.cfg`)

| 설정 | 뜻 |
|---|---|
| `VIRTIO_XBGR=0` | virtio 화면의 색 순서 보정을 끔 |
| `VM_SCREEN_OFF=1` | Android의 화면 자동 꺼짐을 그대로 둠 |
| `VM_SUSPEND=1` | VM 절전 허용 |
| `RESOLUTION=1280x720` | 해상도를 낮춰 CPU 부담을 줄임 |

## 주의

- 설치는 대상 디스크를 **전부 지울 수 있습니다.** 실제 PC에서는 라이브로 먼저 확인하세요.
- SELinux는 permissive이고 보안 서비스는 소프트웨어 대체품입니다. 안전한 기기로 여기지 마세요.

## 문서

| 문서 | 내용 |
|---|---|
| [docs/proxmox-ve.md](docs/proxmox-ve.md) | PVE 설정, GPU 패스스루, 문제 해결 |
| [docs/details.md](docs/details.md) | 동작 원리, 노트북, 디스크 설치, 처음부터 빌드 |
| [docs/system-update.md](docs/system-update.md) | 시스템 업데이트 |
| [porting.md](porting.md) | 새 Google 빌드로 옮기기 |
| [HANDOFF.md](HANDOFF.md) | 작업 기록 |

## 출처

[gbos-x86](https://github.com/linuxkid473/gbos-x86)(gbOS86)에서 파생했습니다.
