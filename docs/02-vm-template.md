# 02. 서버 기본 설정: 템플릿 VM과 복제

## 목적

- 4대 서버의 기본 설정(보안, 시간, 원격 접속)을 **한 번만 만들고 복제**해서, 서버마다 설정이 달라지는 일을 줄인다
- 복제할 때 서버마다 달라야 하는 값(호스트 이름, IP, machine-id, SSH 호스트 키)은 반드시 새로 만든다

## 템플릿에 넣은 것

| 항목 | 설정 | 이유 |
|---|---|---|
| OS | Rocky Linux 9 Minimal | 필요한 것만 설치 (공격 표면 축소) |
| 관리 계정 | `opsadmin` (wheel 그룹, sudo) | root로 직접 작업하지 않음 |
| SELinux | Enforcing 유지 | 끄지 않고 boolean·라벨로 해결하는 것을 원칙으로 함 |
| 시간 동기화 | chrony, `makestep 1.0 -1` | 로그·경보·백업 시각이 서버끼리 맞아야 장애 분석이 가능. VM 일시 정지 뒤 큰 시간 차이도 바로 보정 |
| VMware 연동 | open-vm-tools | 호스트에서 정상 종료(soft stop) 요청, IP 확인 |
| SSH | ed25519 키 인증만, root 원격 로그인 금지 | 비밀번호 대입 공격 차단 |
| 방화벽 | firewalld, 존 분리 ([01-network](01-network.md)) | |

### SSH 설정

설정은 기본 파일을 고치지 않고 **드롭인 파일**에 둔다.

```
# /etc/ssh/sshd_config.d/00-hardening.conf
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
MaxAuthTries 3
LoginGraceTime 30
```

- sshd는 같은 항목이 여러 번 나오면 **먼저 읽은 값**이 적용된다. 파일 이름을 `00-`으로 시작해서 Rocky 기본 드롭인(`50-redhat.conf`)보다 먼저 읽히게 했다
- `MaxAuthTries 3`, `LoginGraceTime 30`: 한 접속에서 인증 시도 3회, 로그인 대기 30초로 제한 (대입 공격과 연결 점유 완화)
- 바꾼 뒤에는 `sudo sshd -t`로 문법을 검사하고 `sudo systemctl reload sshd` (접속을 끊지 않고 반영). **반영 전에 새 세션으로 키 접속이 되는지 확인**한 뒤 기존 세션을 닫는다

## 복제 절차

### 1. 템플릿 봉인 (복제 전, 템플릿에서)

```bash
sudo truncate -s 0 /etc/machine-id            # 첫 부팅 때 새로 생성됨
sudo rm -f /etc/ssh/ssh_host_*                # 첫 부팅 때 sshd 가 새로 생성
sudo poweroff
```

- machine-id가 같으면 journal, DHCP, systemd 등에서 서버들이 같은 기계로 취급될 수 있다
- SSH 호스트 키가 같으면 한 서버의 키가 유출될 때 모든 서버를 사칭할 수 있다

VMware에서 템플릿 스냅샷을 만들어 둔다.

### 2. 복제 (VMware)

Manage → Clone → **Create a full clone** (연결 복제는 템플릿 디스크에 의존해서 템플릿을 지우거나 바꾸면 깨짐)

### 3. 복제 후 (새 서버에서, VM 콘솔)

```bash
sudo hostnamectl set-hostname web
sudo nmcli con mod svc  ipv4.addresses 192.168.10.11/24
sudo nmcli con mod mgmt ipv4.addresses 192.168.20.11/24
sudo nmcli con up svc && sudo nmcli con up mgmt
cat /etc/machine-id                            # 다른 서버와 다른 값인지
sudo ls /etc/ssh/ssh_host_*                    # 새로 생성됐는지
```

Windows에서 처음 접속할 때 지문을 확인한다. 같은 IP에 서버를 새로 만들었다면 `REMOTE HOST IDENTIFICATION HAS CHANGED` 경고가 정상이고, `ssh-keygen -R <IP>`로 예전 키를 지운다. **예고 없이** 이 경고가 나오면 중간자 공격을 의심해야 한다.

## 서버 기본 점검 목록

새 서버를 만들거나 복구한 뒤 확인한다.

```bash
hostnamectl --static
ip -br addr && ip route
chronyc tracking | grep -E 'Reference|System time'
getenforce
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication)'
sudo firewall-cmd --get-active-zones
systemctl is-active vmtoolsd chronyd firewalld sshd
systemctl --failed
```

## 트러블슈팅

| 증상 | 원인 | 해결과 재발 방지 |
|---|---|---|
| `chronyc: command not found` | 설치 때 Network Time을 꺼서 chrony가 설치되지 않음 | chrony 설치·활성화, 위 점검 목록에 추가 |
| 서버 시간이 1시간 어긋남 | VM을 일시 정지(Suspend)했다가 재개 | `chronyc makestep`, `makestep 1.0 -1`로 큰 차이도 즉시 보정, VM은 일시 정지하지 않고 정상 종료 |
| VM 종료 스크립트가 "Tools 상태 unknown"으로 정상 종료를 못 함 | open-vm-tools 미설치 | open-vm-tools 설치 (`scripts/stop-vms.ps1`은 Tools가 없으면 강제 종료하지 않고 알림) |

## 배운 점

TODO
