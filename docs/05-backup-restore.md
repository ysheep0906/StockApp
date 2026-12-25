# 05. 백업과 복구

## 목적

- **다시 만들 수 없는 것**만 백업한다: DB 데이터, 계정 권한, 비밀값·설정, 서버 구성 정보 (코드와 화면 빌드 결과물은 git으로 다시 만들 수 있음)
- 원본 서버가 침해돼도 백업은 지켜지게 한다
- 백업이 "돌았다"가 아니라 **복구할 수 있다**를 시험으로 증명한다

## 구성

```
web, db  ──(16:00/16:05 백업)──▶ /var/backups/stockapp  (최근 3개, root + bkpull 그룹 읽기)
                                       ▲
backup ──(16:30, 부팅 15분 뒤 pull)───┘ → /backup/stockapp/{db,web}  (해시 검증, 최근 30개)
   └─ 지표(textfile) ─▶ mon Prometheus ─▶ 경보 ─▶ Discord
```

| 항목 | 내용 |
|---|---|
| 원본 백업 | `stockapp-backup db\|web` (`/usr/local/sbin`), systemd timer db 16:00 / web 16:05, `Persistent=true` |
| 가져오기 | `stockapp-pull` (backup 서버, `bkpull` 계정), 16:30 + 부팅 15분 뒤 |
| 보관 | 원본 최근 3개(며칠 꺼져도 따라잡을 여유), backup 서버 최근 **30개**(개수 기준) |
| 감시 | 검증된 최근 백업이 26시간 초과, 가져오기·검증 실패, 지표 없음 → Discord |
| 재구축 | Ansible `ansible/db.yml`: db 서버 구성 전체 + 승인해야만 도는 데이터 복구 (아래 [서버 재구축 자동화](#서버-재구축-자동화-ansible)) |

### 백업 내용

| 파일 | db | web | 내용 |
|---|---|---|---|
| `stockapp.sql.gz` | O | | `mariadb-dump --single-transaction` (서비스를 멈추지 않고 한 시점의 일관된 덤프) |
| `grants.sql` | O | | 앱 계정과 권한 (덤프에 포함되지 않음, 비밀번호 해시 포함) |
| `config.tar.gz` | O | O | db: MariaDB 설정·systemd 드롭인 / web: `/etc/stockapp`(비밀값), Nginx·systemd 설정, 운영 스크립트 |
| `release.txt` | | O | 운영 중인 백엔드·프론트엔드 릴리스 |
| `system.tar.gz` | O | O | 고정 IP, 방화벽, fstab·LVM 메타데이터, sshd·sudoers, systemd 유닛, `/usr/local` 스크립트 |
| `system-info.txt` | O | O | 파일로 남지 않는 상태: IP, 디스크·LVM, 방화벽 존, SELinux 로컬 변경, DNF 모듈, 켜 둔 서비스 |
| `packages.txt` | O | O | 설치 패키지 이름 목록 |
| `SHA256SUMS` | O | O | 전송 후 손상 확인용 |

`system.*`, `packages.txt`는 서버 상실 복구 시험(아래 B)에서 빈틈을 발견하고 추가했다.

### 백업 스크립트가 지키는 것

| 장치 | 이유 |
|---|---|
| `set -o pipefail` + 덤프 마지막 줄 `-- Dump completed` 확인 + `gzip -t` | 덤프가 실패해도 `gzip`이 성공하면 파이프 전체가 성공으로 보이는 문제 방지 |
| 임시 폴더에서 만든 뒤 완성되면 `mv` | 반쪽짜리 백업이 정상 백업처럼 보이지 않게. 가져가는 쪽도 `.tmp.*`는 제외 |
| `flock` | 수동 실행과 자동 실행이 겹치지 않게 |
| 서버 이름과 역할이 다르면 거부 | web에서 db 백업을 실행한 실수가 실제로 있었음 |
| 완성된 뒤에만 `bkpull` 그룹 읽기 허용 | 만드는 중인 백업을 가져가지 못하게 |

### 가져오기 경로의 보안 (pull 방식)

원본 서버는 backup 서버에 접속할 권한이 없다. 원본이 랜섬웨어에 감염돼도 백업을 지울 수 없다.

backup 서버의 키가 유출되는 경우를 대비해 세 겹으로 제한했다.

```
# 원본 서버 /home/bkpull/.ssh/authorized_keys
restrict,from="192.168.20.14",command="/usr/local/bin/bkpull-rsync" ssh-ed25519 AAAA... bkpull@backup
```

| 제한 | 효과 |
|---|---|
| `from=` | backup 서버의 관리망 IP가 아니면 접속 거부 |
| `restrict` + `command=` | 셸, 포트 포워딩 금지. `bkpull-rsync`가 "백업 폴더를 읽어 가는 rsync"(`--server --sender`)만 허용하고 나머지는 기록 후 거부 |
| 계정 권한 | `bkpull`은 백업 폴더 읽기만 가능 |

시험: 셸 명령, 비밀값 폴더(`/etc/stockapp`) 읽기, 원본 서버로 쓰기 → 모두 거부, `journalctl -t bkpull-rsync`에 기록됨

### 가져온 백업 검증과 보관

- rsync는 기본적으로 **크기와 수정 시각만** 비교한다. 그래서 새로 들어온 백업만 `sha256sum -c`로 검증하고 `.verified` 표시
- 보관은 "30일 지난 것 삭제"가 아니라 **최근 30개 유지**: 백업이 조용히 멈춘 채 30일이 지나면 기간 기준은 남은 백업까지 지운다
- 지표: `stockapp_backup_last_verified_timestamp_seconds`, `stockapp_backup_pull_success`, `stockapp_backup_count` 등 (node_exporter textfile collector)

### 경보 (`configs/mon/prometheus/rules/backup.yml`)

| 경보 | 조건 | 왜 |
|---|---|---|
| BackupTooOld | 검증된 최근 백업이 26시간 초과, 30분 지속 | 백업이 **아예 안 돈** 경우까지 감지 (실패 알림은 실행돼야 보낼 수 있음) |
| BackupPullFailed | 가져오기 또는 해시 검증 실패, 5분 지속 | |
| BackupMetricMissing | 지표 자체가 없음, 30분 지속 | 지표가 사라지면 위 경보들도 조용히 꺼지기 때문 |

## 시험 결과

### 백업 동작

| 시험 | 결과 |
|---|---|
| DB를 멈추고 백업 | `BACKUP_FAILED`, 종료 코드 1, 임시 폴더 남지 않음, 기존 백업 유지 |
| 겹쳐 실행 | `BACKUP_SKIPPED`, 종료 코드 0 |
| 보관 개수 | 원본 4번째 실행에서 가장 오래된 백업 삭제, 3개 유지 |
| 변조 감지 | 크기·수정 시각을 유지한 1바이트 변조 → `VERIFY_FAILED` → Discord `BackupPullFailed` 발생(11/13 13:27) → 망가진 파일을 지우고 다시 가져온 뒤 해결 알림(13:32) |

### 복구 시험

| 시나리오 | 감지 | 복구 작업 | **RTO** | 데이터 |
|---|---|---|---|---|
| A. `DROP DATABASE` (운영자 실수) | 2분 4초 | 1분 51초 | **4분 3초** | 손실 0 (시험 직전 백업 기준) |
| B. db 서버 상실 (새 VM 재구축, 수동) | 2분 16초 | 17분 19초 | **19분 35초** | 9개 테이블 19,307행, 행 수·체크섬 **일치** |
| B2. db 서버 상실 (새 VM 재구축, **Ansible**) | 1분 44초 | 6분 4초 | **7분 48초** | 9개 테이블, 행 수·체크섬 **일치** |

시나리오 A (2026-11-14, 장이 쉬는 주말):

| 시점 | 시각 | 구간 |
|---|---|---|
| T0 DB 삭제 | 15:59:41 | |
| T1 Discord 경보 도착 | 16:01:45 | 감지 2분 4초 |
| T2 복구 시작 | 16:01:53 | |
| T3 DB 복구 완료 | 16:03:31 | DB 복구 1분 38초 |
| T4 서비스 정상 | 16:03:44 | 서비스 정상까지 13초 |

데이터 손실 0은 시험 직전에 최신 백업을 만든 조건의 값이다. 실제 운영의 RPO는 하루 1회 백업 기준 최대 하루치.

시나리오 B의 구간별 시간 (`timeline-6-3b.txt`):

| 시점 | 시각 | 구간 |
|---|---|---|
| T0 db 상실 (VM 끄기) | 21:03:02 | |
| T1 Discord 경보 도착 | 21:05:18 | 감지 2분 16초 |
| T2 새 VM 접속 가능 | 21:10:54 | VM 복제·네트워크 5분 36초 |
| T3 DB 복구 완료 | 21:22:11 | 디스크·LVM·MariaDB 설치·복구 11분 17초 |
| T4 서비스 정상 (health 200) | 21:22:37 | 서비스 확인 26초 |

복구 대상 데이터 (사고 직전 `restore-before.txt`, 테이블 / 행 수):

| 테이블 | 행 수 | 테이블 | 행 수 |
|---|---|---|---|
| alert_log | 1 | sessions | 12 |
| collection_gaps | 96 | stocks | 4,022 |
| disclosures | 112 | users | 1 |
| job_runs | 2,669 | watchlist | 2 |
| price_minute | 12,392 | **합계** | **19,307** |

비교 방법: 사고 직전과 복구 후에 테이블마다 `COUNT(*)`와 `CHECKSUM TABLE`을 기록하고 `diff`

**B에서 발견한 것: 백업에 없어서 문서와 기억에 의존한 것**
방화벽 규칙(3306 rich rule), 디스크·LVM 구성, MariaDB 모듈 버전, 모니터링 에이전트, 백업 계정·키·타이머
→ 시스템 구성 정보를 백업 대상에 추가 (`system.tar.gz`, `system-info.txt`, `packages.txt`)
→ 이후 서버 구성 자체를 Ansible로 코드화하고 같은 시나리오로 재시험 (아래 B2)

A와 B를 비교하면 데이터 복구 자체는 2분이 안 걸렸고, B의 RTO 대부분(11분)은 **서버를 다시 만드는 시간**이었다. 특히 패키지 설치는 인터넷과 저장소가 필요해서, 저장소 장애 시 복구가 멈출 수 있는 단계다.

시나리오 B2 (2026-12-25, Ansible 재구축, `docs/evidence/timeline-b2-ansible.txt`):

B와 같은 조건으로 db VM을 끄고, 경보를 받은 뒤 새 VM을 만들었다. 서버 구성과 복구는 Ansible로 했다. 시험 직전에 백업을 새로 만들어 backup 서버로 가져왔고, 장이 닫힌 시간이라 시험 중 DB에 쓰는 작업은 없었다.

| 시점 | 시각 | 구간 |
|---|---|---|
| T0 db 상실 (VM 끄기) | 23:24:54 | |
| T1 Discord 경보 도착 | 23:26:38 | 감지 1분 44초 |
| 부트스트랩 완료 (Ansible 접속 가능) | 23:30:57 | VM 복제·디스크 추가·이름과 IP 설정·부트스트랩 4분 19초 |
| T2a Ansible 시작 | 23:31:10 | 명령 입력 14초 |
| T2b 서버 구성 완료 | 23:32:16 | 디스크·LVM·MariaDB·방화벽·계정·node_exporter·백업 구성 1분 6초 |
| T3 DB 복구 완료 | 23:32:30 | 백업 선택·전송·해시 재검증·복원 14초 |
| T4 서비스 정상 (health 200) | 23:32:42 | 서비스 확인 11초 |

T2a, T2b, T3은 `ansible.log`의 작업 시각, T4는 1초마다 health를 확인한 시각이다.

| 구간 | B (수동) | B2 (Ansible) |
|---|---|---|
| 감지 | 2분 16초 | 1분 44초 |
| 새 VM 준비 | 5분 36초 | 4분 19초 (부트스트랩 포함) |
| **서버 구성 + 데이터 복구** | **11분 17초** | **1분 34초** |
| 서비스 확인 | 26초 | 11초 |
| **RTO** | **19분 35초** | **7분 48초** |

결과 해석

- 줄어든 시간의 대부분은 **서버 구성과 데이터 복구 구간(11분 17초 → 1분 34초, 86% 감소)**이다. 사람이 문서를 보며 하던 일을 코드가 대신한 부분이라 반복해도 비슷하게 나온다
- 새 VM 준비는 사람이 하는 일이라 숙련도 영향이 크다. B2는 같은 날 1회차를 중단한 뒤의 두 번째 시도라 익숙해진 효과가 섞여 있다
- 감지 시간의 차이는 경보 수집 주기에 따른 것이고 Ansible과는 관계없다
- 이제 RTO의 대부분은 감지(1분 44초)와 VM 준비(4분 19초)다

복구 후 확인

| 확인 | 결과 |
|---|---|
| 사고 직전과 복구 후의 테이블별 행 수·체크섬 (`db-snapshot.yml` → `diff`) | 일치 |
| DB 계정 | 이전 서버와 같음 (`mariadb.sys`, `mysql`, `root`, `stockapp@192.168.10.11`) |
| 새 db에서 백업 → backup 서버가 가져오기 | 성공 (bkpull 키, 백업 스크립트, known_hosts 확인) |
| mon의 진단 수집 경로 | 정상 (opsdiag 키, sudoers, known_hosts 확인) |
| 재구축한 서버에 `ansible-playbook db.yml --check` | `changed=0` |

1회차(같은 날 22:58)는 Ansible이 새 db에 처음 접속할 때 호스트 키 불일치로 멈춰 중단하고 되돌렸다(아래 트러블슈팅). 시험이 끝난 뒤에는 원래 db VM으로 되돌렸다.

## 서버 재구축 자동화 (Ansible)

B 시험의 11분 17초는 문서를 보며 손으로 서버를 다시 만든 시간이었다. 그래서 db 서버의 구성을 Ansible로 코드화했다. 컨트롤 노드는 호스트 PC의 WSL이다. 관리자 키가 원래 있는 곳이라 키를 새로 맡길 서버가 생기지 않고, 서버를 잃어도 재구축 도구는 남는다.

**기준은 문서가 아니라 운영 중인 서버**: `configs/db/db-state-dump.sh`로 지금 db의 설정을 읽기만 해서 뽑고(`db-state.txt`, 비밀값은 가림), 설정 파일은 `fetch`로 그대로 가져왔다. 다 쓴 코드는 운영 중인 db에 `--check --diff`를 돌려 **`changed=0`**을 확인한 뒤, 실제로 실행해도 `changed=0`이고 MariaDB가 재시작되지 않는 것(시작 시각 그대로)까지 확인했다.

| 역할 | 하는 일 | 안전장치 |
|---|---|---|
| `db_storage` | 데이터 디스크 → VG → LV → XFS → 마운트 → SELinux 라벨 | 기존 파일시스템은 다시 만들지 않음, LV는 줄이지 않음(XFS 축소 불가), 디스크가 없으면 중단 |
| `mariadb` | 10.11 모듈 설치, 설정 2개, 마운트 의존 drop-in, 기동 | 이미 설치돼 있으면 설치를 건너뜀(의도하지 않은 업그레이드 방지), 설정이 바뀔 때만 재시작 |
| `db_firewall` | public: 3306은 web만 / mgmt: SSH, 9100은 mon만 | NIC와 존 연결이 기대와 다르면 중단 |
| `db_accounts` | 서비스 계정(UID 고정), 제한 SSH 키, sudoers | 공개키 형식을 확인한 뒤에만 키 배치(`exclusive`), sudoers는 `visudo` 검사 후 배치 |
| `node_exporter` | 1.12.1 설치, 유닛 | 공식 체크섬으로 검증, 설치 후 실행 파일 해시 확인 |
| `db_ops` | 백업·진단 스크립트, 백업 폴더, 백업 타이머 | 서버에 손대기 전에 스크립트 해시를 기대값과 비교 |
| `db_restore` | 검증된 백업 → 운영자 PC 경유 → 해시 재검증 → 복원 | `-e restore=yes`일 때만, **DB가 비어 있을 때만**, 임시 복사본은 성공·실패와 상관없이 삭제 |
| (두 번째 플레이) | backup·mon의 known_hosts에 새 db 호스트 키 반영 | 사람이 지문을 확인한 키를 Ansible이 인증된 경로로 읽어 배포 |

- **복구는 일부러 사람이 승인해야만 돈다.** 설정은 언제 돌려도 같은 상태가 되지만, 복원은 기존 데이터를 덮어쓴다. 덮어쓰기 확인은 데이터를 넣기 직전에 둬서, 그 앞 단계(백업 선택, 전송, 해시 재검증)는 운영 중인 db에서도 시험할 수 있게 했다. 실제로 운영 db에 돌려 "테이블 9개가 있어 복구를 중단"과 임시 복사본 삭제를 확인했다
- **backup과 db 사이의 권한은 그대로 둔다.** 복구 데이터는 운영자 PC를 거쳐 옮긴다(pull 방식 보안 유지)
- 새 VM에 Ansible이 접속하려면 공개키가 필요하다. 이번에는 템플릿을 다시 봉인하는 위험을 피하려고 부트스트랩 스크립트(`ansible/bootstrap-host.sh`, 약 30초)로 처리했다

## 복구 절차

### A. 데이터만 손상됐을 때

1. 영향 확인: `curl http://192.168.10.11/api/health` (503)
2. backup 서버에서 검증된 최신 백업 찾기: `ls -1d /backup/stockapp/db/db-*/.verified | sort | tail -n 1`
3. db로 전송 (운영자 PC 경유, backup → db 직접 접속 권한은 없음): `scp -3 -r backup:restore/<백업> db:restore/`
4. **해시 검증 후에만** 복구: `sha256sum -c SHA256SUMS` → `zcat stockapp.sql.gz | sudo mariadb`
5. 확인: health 200, 행 수·체크섬 비교, 화면 확인
6. 정리: 양쪽의 임시 복사본 삭제 (비밀번호 해시 포함)

Ansible로도 같은 일을 할 수 있다: `ansible-playbook db.yml -K -e restore=yes` (DB가 비어 있을 때만 복원하고, 임시 복사본은 자동으로 지움)

### B. 서버를 새로 만들 때 (Ansible)

1. 템플릿 전체 복제, 데이터 디스크 10GB(NVMe) 추가, 콘솔에서 호스트 이름·IP 설정 ([02-vm-template](02-vm-template.md)), 호스트 키 지문 확인: `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`
2. WSL에서 `./bootstrap-host.sh 192.168.20.12`: Windows·WSL의 예전 호스트 키 삭제 → 지문 비교 → Ansible 공개키 등록. **플레이북보다 먼저** 실행한다
3. `ansible-playbook db.yml -K -e restore=yes`: 서버 구성 → 검증된 최신 백업으로 복원 → backup·mon의 known_hosts 갱신
4. 확인: health 200, `db-snapshot.yml`로 사고 전후 `diff`, 새 db에서 백업 → 가져오기 성공, `ansible-playbook db.yml -K --check`에서 `changed=0`
5. Windows의 VM 시작·종료 스크립트에서 db 경로를 새 VM으로 바꾼다 (그대로 두면 다음 로그인 때 예전 db가 켜짐)

예전 서버로 되돌릴 때는 VM만이 아니라 db에 접속하는 모든 곳(Windows, WSL, backup, mon)의 호스트 키도 되돌린다: 부트스트랩 → `ansible-playbook db.yml -K --limit backup,mon`

### B-수동. Ansible을 쓸 수 없을 때

1. 템플릿 전체 복제, 데이터 디스크 10GB 추가, 호스트 이름·IP 설정 ([02-vm-template](02-vm-template.md))
2. 백업의 `system-info.txt`로 원래 구성 확인
3. LVM, fstab, 마운트 (`findmnt --verify` 후 마운트)
4. `dnf module enable mariadb:10.11` → 설치 → 데이터 폴더 소유자와 SELinux 라벨 복원
5. `config.tar.gz` 풀기 → `daemon-reload` → MariaDB 기동
6. 덤프 복구 → `grants.sql` 적용 → 계정 확인
7. 방화벽 복원
8. 서비스 확인 (A의 5번)
9. **잊기 쉬운 것**: node_exporter, `bkpull` 계정·키·`bkpull-rsync`, 백업 스크립트·타이머, `opsdiag` 계정, backup·mon 서버의 known_hosts 갱신 → 가져오기 성공 확인

## 스냅샷을 백업으로 쓰지 않는 이유

| | VM 스냅샷 | 파일 백업 (현재 방식) |
|---|---|---|
| 복구 속도 | 매우 빠름 | 느림 (B 기준 약 20분) |
| 저장 위치 | 원본 VM과 같은 디스크 | 별도 서버 |
| 원본 디스크 고장 | 함께 사라짐 | 남아 있음 |
| 일부만 복구 | 불가 (VM 전체가 과거로) | 테이블·파일 단위 가능 |
| DB 일관성 | 실행 중 스냅샷은 불완전할 수 있음 | 단일 트랜잭션 덤프 |

스냅샷은 위험한 작업 직전의 임시 안전망으로만 쓰고 작업 후 지운다.

## 위험 요소와 개선안

- 백업이 **같은 PC 안**에 있다. PC 디스크 고장이나 PC 전체 랜섬웨어에는 대응하지 못함 → 암호화 후 원격 보관(S3 등)
- backup 서버의 LV가 디스크 2개에 걸쳐 있어 하나만 고장 나도 전체를 잃을 수 있음 ([03](03-storage-lvm.md))
- 백업에 비밀값이 들어 있어 backup 서버 키가 유출되면 **읽기 유출**은 남는 위험 → 백업 암호화, 키 교체 절차
- 복구 절차 B는 db 서버 구성을 Ansible로 코드화해 자동화함(B2, 재구축·복구 11분 17초 → 1분 34초). 남은 시간의 대부분은 감지와 VM 준비 → 템플릿에 Ansible 공개키 넣기, VM 복제 스크립트화
- web·mon·backup 서버는 아직 Ansible로 옮기지 않았다
- 같은 스크립트가 `configs/`와 `ansible/roles/*/files/` 두 곳에 있다. 해시를 고정해 어긋나면 배포 전에 멈추게 했지만, 장기적으로는 Ansible 쪽 하나로 합쳐야 한다

## 트러블슈팅

| 증상 | 원인 (찾은 방법) | 해결과 재발 방지 |
|---|---|---|
| 긴 스크립트를 터미널에 붙여넣었더니 파일이 깨짐, `sudo` 비밀번호 칸에 다음 줄이 들어감 | 긴 heredoc 붙여넣기가 잘리고 섞임 (`bash -n`, `wc -l`) | 스크립트는 저장소에서 관리하고 scp + 해시 확인, 여러 줄 sudo 전에 `sudo -v` |
| `sudo stockapp-backup` → `command not found` | sudo는 `secure_path`에 있는 경로만 찾고 `/usr/local/sbin`이 없음 | 항상 전체 경로로 실행 (cron·systemd도 마찬가지) |
| `sudo ls /var/backups/stockapp/db-*` → No such file | `*`는 sudo 실행 **전에** 내 권한으로 펼쳐지는데 그 폴더를 못 읽음 | `sudo bash -c '...'`로 펼치기까지 root가 하게 |
| 가져오기 `change_dir ... Permission denied` | 폴더 그룹 권한이 bkpull이 아님 (`namei -l`로 경로 단계별 확인) | `chgrp`/`chmod g+rX` |
| 권한을 고쳤는데 이틀 뒤 다시 거부 | 서버에 **예전 스크립트**가 남아 실행될 때마다 `chmod 700` (설치된 파일 해시가 저장소와 다름) | 재설치, "전송 전·설치 전·설치 후 해시 확인 + 실행 결과 모양 확인" 배포 절차 |
| PC를 늦게 켠 날 백업이 빠짐 | cron은 놓친 작업을 실행하지 않음 | systemd timer `Persistent=true`, `After=mariadb.service` |
| web에서 db 백업 유닛을 실수로 실행 | 여러 줄 붙여넣기에서 서버별로 바꿀 부분을 놓침 | 스크립트에 "서버 이름과 역할이 다르면 거부" 추가 |
| 저장소의 스크립트가 예전 버전 | 브라우저가 같은 이름 파일을 `(1)`로 저장 | 배포 전 해시 확인으로 발견 |
| 운영 db에 Ansible check를 돌리자 MariaDB 설치 작업만 `changed` | 그 작업만 `--check -v`로 보니 10.11.18 → 10.11.19 **업그레이드 예정**. 모듈 프로필 설치(`@mariadb:10.11/server`)는 저장소의 최신판으로 맞춤 | 이미 설치돼 있으면 설치를 건너뛰게 하고 패치는 별도 절차로 분리. check의 `changed`는 오탐으로 넘기지 않고 `-v`로 확인 |
| Ansible용 공개키 파일이 빈 채로 만들어짐 | 여러 줄을 붙여넣자 `-K`의 비밀번호 입력이 다음 줄을 먹어 fetch가 실패했고, `sed ... > 파일`이 빈 파일을 먼저 만듦. 그대로 돌렸다면 `exclusive`가 백업·진단용 키를 지울 수 있었음 | 비밀번호를 묻는 명령은 한 줄씩 실행, 키를 지우는 작업 앞에 공개키 형식 확인(assert) 추가 |
| 재시험 1회차: Ansible이 새 db 접속을 거부 (`REMOTE HOST IDENTIFICATION HAS CHANGED`) | WSL의 known_hosts에 예전 db의 키(ECDSA)가 남아 있었음 | 부트스트랩(예전 키 삭제 → 지문 확인 → 키 등록)을 플레이북보다 먼저 실행하도록 절차에 고정 |
| 예전 db로 되돌린 뒤 백업 가져오기 실패 (`Host key verification failed`) | backup의 known_hosts가 1회차 때 새 VM의 키로 바뀌어 있었음. 같은 주소의 RSA·ECDSA 키도 따로 남아 있었음 (`ssh-keygen -l -F`로 확인) | VM만이 아니라 접속하는 모든 곳의 호스트 키도 되돌림. 플레이북은 db 키가 "새 키 한 줄"이 아니면 종류와 상관없이 전부 지우고 새 키만 넣도록 수정 |
