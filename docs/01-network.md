# 01. 네트워크: 서비스망과 관리망 분리

## 목적

- 서비스 트래픽(웹 요청, DB 접속, 외부 API)과 관리 트래픽(SSH)을 **다른 네트워크로 분리**한다
- SSH는 관리망에서만 받아서, 서비스망이 노출되더라도 원격 접속 경로는 열리지 않게 한다
- 모든 서버에 고정 IP를 준다 (DHCP를 끄고, IP가 바뀌어 모니터링·방화벽 규칙이 깨지는 일을 막는다)

## 구성

| 네트워크 | VMware | 대역 | 게이트웨이·DNS | DHCP | 용도 |
|---|---|---|---|---|---|
| 서비스망 | VMnet8 (NAT) | 192.168.10.0/24 | 192.168.10.2 | 끔 | 웹, DB 접속, 인터넷(KIS·DART·Claude·Discord) |
| 관리망 | VMnet1 (Host-only) | 192.168.20.0/24 | 없음 | 끔 | SSH, 서버 간 관리 접속(백업 가져오기, 진단 수집) |

| 서버 | 서비스망 | 관리망 |
|---|---|---|
| Windows 호스트 | 192.168.10.1 | 192.168.20.1 |
| web | 192.168.10.11 | 192.168.20.11 |
| db | 192.168.10.12 | 192.168.20.12 |
| mon | 192.168.10.13 | 192.168.20.13 |
| backup | 192.168.10.14 | 192.168.20.14 |

## 설정

### VMware (Virtual Network Editor)

- VMnet8: Subnet 192.168.10.0/24, NAT 게이트웨이 192.168.10.2, **Use local DHCP 해제**
- VMnet1: Subnet 192.168.20.0/24, **Use local DHCP 해제**
- 각 VM에 네트워크 어댑터 2개: 1번 VMnet8, 2번 VMnet1

### 서버 (NetworkManager)

연결 이름을 역할대로 `svc`, `mgmt`로 둔다. 인터페이스는 `ens160`(1번 어댑터, VMnet8), `ens192`(2번 어댑터, VMnet1)이다 (`nmcli -g NAME,DEVICE con show`로 확인).

```bash
sudo nmcli con add type ethernet ifname ens160 con-name svc \
  ipv4.method manual ipv4.addresses 192.168.10.11/24 \
  ipv4.gateway 192.168.10.2 ipv4.dns 192.168.10.2
sudo nmcli con add type ethernet ifname ens192 con-name mgmt \
  ipv4.method manual ipv4.addresses 192.168.20.11/24 \
  ipv4.never-default yes
sudo nmcli con up svc && sudo nmcli con up mgmt
```

- `mgmt`에 `ipv4.never-default yes`: 관리망에는 게이트웨이가 없다. 기본 경로(default route)가 두 개 생기면 인터넷으로 나가는 패킷이 관리망으로 빠질 수 있어서, 기본 경로는 서비스망 하나로 고정한다

### 방화벽 (firewalld 존)

| 존 | 연결 | 허용 |
|---|---|---|
| mgmt | 관리망 인터페이스 | ssh (관리망 대역만) |
| public | 서비스망 인터페이스 | web: http / db: 3306은 **web(192.168.10.11)에서만** (rich rule) / 그 외 서버: 없음 |

```bash
# db 예시: 3306 은 web 에서만
sudo firewall-cmd --permanent --zone=public \
  --add-rich-rule='rule family="ipv4" source address="192.168.10.11/32" port port="3306" protocol="tcp" accept'
sudo firewall-cmd --reload
```

이후 단계에서 관리망 SSH를 쓰는 계정이 추가될 때(백업 가져오기 `bkpull`, 진단 수집 `opsdiag`) 접속 출발지를 `from=`으로 다시 한 번 제한했다.

## 확인 방법

```bash
ip -br addr
ip route                         # default 는 svc(192.168.10.2) 하나만
ping -c 2 192.168.10.2           # 서비스망 게이트웨이
ping -c 2 8.8.8.8 && curl -sI https://api.anthropic.com | head -n 1   # 인터넷
sudo firewall-cmd --get-active-zones
sudo firewall-cmd --list-all --zone=mgmt
```

Windows에서: `ssh opsadmin@192.168.20.11` (관리망으로만 접속), 브라우저 `http://192.168.10.11` (서비스망)

## 설계 결정

- **SSH 접근 제한을 `ListenAddress` 대신 firewalld 존으로**: `ListenAddress`는 IP에 묶여서 템플릿 복제 후 IP를 바꿀 때마다 수정해야 하고, 부팅 시 네트워크보다 sshd가 먼저 뜨면 주소를 못 잡아 기동에 실패할 수 있다. 존은 인터페이스 단위라 이런 문제가 없다

## 트러블슈팅

| 증상 | 원인 | 해결 |
|---|---|---|
| web 앱이 DB 접속 시 약 3초 뒤 `No route to host` | db VM이 꺼져 있었음. 같은 대역의 꺼진 호스트는 ARP 응답이 없어 몇 초 기다린 뒤 실패 | VM 시작 순서를 db → web → backup → mon으로 고정 (`scripts/start-vms.ps1`) |

## 배운 점

TODO
