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
| B. db 서버 상실 (새 VM 재구축) | 2분 16초 | 17분 19초 | **19분 35초** | 9개 테이블 19,307행, 행 수·체크섬 **일치** |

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

A와 B를 비교하면 데이터 복구 자체는 2분이 안 걸렸고, B의 RTO 대부분(11분)은 **서버를 다시 만드는 시간**이었다. 특히 패키지 설치는 인터넷과 저장소가 필요해서, 저장소 장애 시 복구가 멈출 수 있는 단계다.

## 복구 절차

### A. 데이터만 손상됐을 때

1. 영향 확인: `curl http://192.168.10.11/api/health` (503)
2. backup 서버에서 검증된 최신 백업 찾기: `ls -1d /backup/stockapp/db/db-*/.verified | sort | tail -n 1`
3. db로 전송 (운영자 PC 경유, backup → db 직접 접속 권한은 없음): `scp -3 -r backup:restore/<백업> db:restore/`
4. **해시 검증 후에만** 복구: `sha256sum -c SHA256SUMS` → `zcat stockapp.sql.gz | sudo mariadb`
5. 확인: health 200, 행 수·체크섬 비교, 화면 확인
6. 정리: 양쪽의 임시 복사본 삭제 (비밀번호 해시 포함)

### B. 서버를 새로 만들 때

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
- 복구 절차 B 자동화(가장 오래 걸린 11분 구간), 근본적으로는 구성 관리 도구(Ansible)로 서버 구성을 코드화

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
