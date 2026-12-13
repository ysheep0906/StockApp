# 04. 배포: 앱 서버, DB, 리버스 프록시

## 목적

- 코드를 바꿀 때마다 같은 절차로, **실패하면 자동으로 이전 버전으로 돌아가게** 배포한다
- 앱이 뚫리더라도 할 수 있는 일을 최소로 제한한다 (systemd 격리, 최소 권한 DB 계정, SELinux 유지)

## 구성

```
브라우저 ─▶ Nginx (web:80)
             ├─ /        → /var/www/stockapp/current  (React 빌드 결과, SPA)
             └─ /api/    → 127.0.0.1:8000  stockapp-api (FastAPI, uvicorn)
                                            └─▶ MariaDB (db:3306, web 에서만 허용)
수집 작업 (stockapp-job@*.timer) ─▶ KIS · DART · Claude ─▶ MariaDB
```

| 구성 요소 | 위치 |
|---|---|
| 백엔드 릴리스 | `/opt/stockapp/releases/<시각>/`, 운영 버전은 `/opt/stockapp/current` 링크 |
| 프론트엔드 릴리스 | `/var/www/stockapp/releases/<시각>/`, `/var/www/stockapp/current` 링크 |
| 비밀값 | `/etc/stockapp/stockapp.env` (저장소에는 값이 빈 `.example`만) |
| 배포 스크립트 | `/usr/local/bin/stockapp-deploy` (서버), `scripts/deploy-backend.ps1` (Windows) |

## 배포 절차: 릴리스 폴더와 자동 롤백

1. Windows에서 커밋한 코드를 서버로 올려 새 릴리스 폴더에 풂
2. 새 릴리스에 Python 3.12 가상환경을 만들고 `requirements.txt` 설치
3. `current` 링크를 새 릴리스로 바꾸고 `stockapp-api` 재시작
4. health 확인 (`/api/health`가 정상인지)
5. **실패하면 `current`를 이전 릴리스로 되돌리고 재시작** (자동 롤백)

링크만 바꾸는 방식이라 이전 버전으로 돌아가는 데 몇 초면 되고, 예전 릴리스는 몇 개 남겨 둔다.

## systemd

### 앱 서비스 (`stockapp-api.service`)

| 설정 | 이유 |
|---|---|
| 전용 계정으로 실행, `127.0.0.1`에서만 요청을 받음 | root 권한 불필요, 앱은 외부에 직접 노출하지 않고 Nginx 뒤에서만 |
| `EnvironmentFile=/etc/stockapp/stockapp.env` | 비밀값을 코드와 저장소에서 분리 |
| `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`, `StateDirectory=` | 시스템 전체를 읽기 전용으로, 쓰기는 상태 폴더만 |
| `NoNewPrivileges=yes` | 실행 중 권한 상승 차단 |
| `python -m uvicorn` | 가상환경의 Python으로 실행됨을 보장 (아래 트러블슈팅) |

### 수집 작업 (`stockapp-job@.service` 템플릿 + 타이머)

- 작업마다 서비스 파일을 따로 만들지 않고 템플릿 하나로 (`stockapp-job@collect`, `@backfill`, `@collect-disclosures`, `@summarize-disclosures`, `@sync-stocks` 등)
- `OnFailure=`로 실패하면 Discord ops-report 채널에 알림 (`stockapp-notify-failure@`), 같은 작업은 30분에 한 번만 (장애 중 알림 폭주 방지)
- 타이머: `AccuracySec=1s` (1분 간격 수집이 몇십 초씩 밀리지 않게), `Persistent=true` (꺼져 있던 시간의 실행을 부팅 후 따라잡기)
- 템플릿 유닛은 **존재하지 않는 인스턴스 이름도** 실행된다. 이름 오류는 앱의 `argparse`가 거부해서 실패로 드러남 (실제로 `summarize_disclosures`처럼 밑줄로 잘못 실행해 확인)

## Nginx

| 설정 | 내용 |
|---|---|
| 리버스 프록시 | `/api/` → `127.0.0.1:8000`, `X-Forwarded-For` 전달 (앱이 실제 접속 IP를 알게) |
| SPA | `try_files $uri /index.html` (새로고침해도 화면 경로 유지) |
| 로그인 요청 제한 | `limit_req` 접속 IP별 분당 5회, burst 5, 초과 시 429. 제한에 걸린 요청은 앱 로그에 남지 않음을 확인 (앱·DB까지 도달하지 않음) |
| 보안 헤더 | 클릭재킹·MIME 스니핑 방지 등 |
| SELinux | `httpd_can_network_connect` on (`setenforce 0` 대신 필요한 권한만 허용) |

## MariaDB (db)

| 설정 | 이유 |
|---|---|
| 10.11 (DNF 모듈) | 버전 고정 |
| root는 unix_socket 인증 | 서버에 sudo로 들어온 관리자만 root로 접속, 원격 root 불가 |
| 앱 계정 `stockapp@192.168.10.11` | **web에서만**, stockapp DB에 필요한 권한만 |
| `innodb_buffer_pool_size = 512M` | RAM 2GB 서버 기준 |
| `skip-name-resolve` | 접속마다 DNS 조회를 하지 않음 (지연·DNS 장애 영향 제거) |
| `RequiresMountsFor=/var/lib/mysql` | 데이터 디스크가 마운트된 뒤에만 시작 ([03](03-storage-lvm.md)) |
| 방화벽 | 3306은 web에서만 ([01](01-network.md)) |

## 확인 방법

```bash
readlink -f /opt/stockapp/current
systemctl status stockapp-api --no-pager
curl -s http://127.0.0.1/api/health
systemctl list-timers 'stockapp-*' --no-pager
systemd-analyze security stockapp-api.service --no-pager | tail -n 1
getsebool httpd_can_network_connect
```

## 트러블슈팅

| 증상 | 원인 (찾은 방법) | 해결과 재발 방지 |
|---|---|---|
| 앱이 운영 서버와 다른 Python 버전으로 실행됨 | `uvicorn` 명령이 전역 3.13 설치본으로 해석됨 (traceback 경로) | 3.12 가상환경 재생성, `python -m uvicorn`으로 통일, 시작 시 버전 검사 |
| Nginx 502 | SELinux가 Nginx의 127.0.0.1:8000 연결을 차단 (`ausearch`, `audit2why`) | `setsebool -P httpd_can_network_connect on` (SELinux는 끄지 않음) |
| 로그인 500, DB `1045 Access denied` | 환경 파일의 DB 비밀번호가 실제와 다름 | 비밀번호 재설정 후 환경 파일 수정 |
| 정상·틀린 로그인 모두 약 3초 뒤 500 | traceback이 `pymysql.connect`의 `No route to host`. 방화벽 거부는 즉시 실패, 서버가 꺼져 있으면 ARP 응답이 없어 약 3초 뒤 실패하는 차이로 구분 (`ip neigh`가 FAILED, db VM 꺼짐) | db 기동, DB 연결 실패는 500 대신 **503 + `DB_UNAVAILABLE` 로그**로 응답, VM 시작 순서 고정. 사람이 발견하기 전에 감시가 알려야 한다는 결론으로 모니터링 구축 |
| 자동 수집 첫날(11/6) 15:40 누락 재수집 실패 | KIS `EGW00201` 호출 한도 초과. 0.6초 간격 설정에서 약 0.65초 간격에 걸림 (실제 한도가 더 엄격) | 간격 1.2초(설정 값이라 배포 없이 적용), 1초·2초 백오프로 최대 2회 재시도, 분할 호출 중 받은 데이터는 저장하고 재수집을 멱등하게 |
| `requirements.txt`에 관계없는 패키지가 잔뜩 들어감 | 개발 PC 전역 환경에서 `pip freeze` | 직접 쓰는 패키지만 적는 `requirements.in` → 깨끗한 가상환경에서 `requirements.txt` 생성 |
| 수정한 코드가 서버에 반영되지 않음 | 파일 저장 누락 (`git diff --stat`로 확인) | 커밋 → 배포 스크립트로만 반영 |

## 배운 점

TODO
