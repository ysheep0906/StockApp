# 06. 모니터링과 경보

## 목적

- 장애를 **사용자보다 먼저** 알아챈다 (서버, 서비스, 배치 작업, 백업)
- 경보는 Discord로 받되, 같은 장애로 알림이 쏟아지지 않게 묶고 억제한다

## 구성 (mon 서버)

| 구성 요소 | 역할 |
|---|---|
| Prometheus | 지표 수집(pull)과 경보 규칙 판정 |
| node_exporter (모든 서버) | CPU, 메모리, 디스크, 네트워크, **systemd 유닛 상태**(`--collector.systemd`). backup 서버는 textfile collector로 백업 지표도 내보냄 |
| blackbox_exporter | 바깥에서 웹 서비스를 실제로 호출해 확인 (`/api/health`) |
| Alertmanager | 경보 묶기, 반복 간격, 억제(inhibit), 무음(silence), Discord 전송 |
| Grafana | 대시보드 (데이터 소스는 provisioning 파일로 코드화) |

Prometheus가 관리망으로 15초마다 **가져가는(pull)** 방식이라, 대상 서버가 죽으면 "수집 실패(`up == 0`)" 자체가 경보가 된다.

### 수집 대상

| job | instance | 내용 |
|---|---|---|
| node | web:9100, db:9100, mon:9100, backup:9100 | 서버 지표 |
| blackbox_http | http://web-svc/api/health | 웹 서비스 외부 확인 |
| prometheus | localhost:9090 | 자기 자신 |

blackbox 대상은 relabel로 instance 라벨에 URL을 남겨서, 경보에서 어떤 주소가 실패했는지 바로 보이게 했다.

### health 확인 기준

blackbox 모듈 `http_health`는 상태 코드 200만으로 성공 처리하지 않고, **응답 본문에 `"status":"ok"`가 있는지**(`fail_if_body_not_matches_regexp`)까지 확인한다. 앱이 200을 주면서 내용은 오류인 경우를 잡기 위해서다. 앱의 `/api/health`는 DB 연결까지 확인하고, DB가 안 되면 503을 반환한다.

## 경보 규칙

지속 시간(`for`)을 두어 일시적인 흔들림에는 울리지 않게 하고(경보 피로 방지), 심각할수록 짧게 설정했다.

| 경보 | 조건 | 지속 | 등급 |
|---|---|---|---|
| InstanceDown | node_exporter 수집 실패 | 1분 | critical |
| ServiceHealthFailed | `/api/health`가 200이 아니거나 본문에 `"status":"ok"` 없음 | 1분 | critical |
| DiskUsageCritical | 디스크 사용률 90% 이상 | 5분 | critical |
| DiskUsageWarning | 디스크 사용률 80% 이상 90% 미만 | 15분 | warning |
| MemoryHigh | 메모리 사용률 90% 이상 | 5분 | warning |
| CpuHigh | CPU 사용률 90% 이상 | 10분 | warning |
| ClockSkew | 시계 오차 0.5초 초과 | 5분 | warning |
| SystemdServiceFailed | failed 상태의 systemd 유닛 | 1분 | warning |
| BackupTooOld | 검증된 최근 백업이 26시간 초과 | 30분 | warning |
| BackupPullFailed | 백업 가져오기 또는 해시 검증 실패 | 5분 | warning |
| BackupMetricMissing | 백업 지표 자체가 없음 | 30분 | warning |

**역할 분담**: 배치 작업 실패는 systemd `OnFailure=` 알림(Discord ops-report 채널, 같은 작업은 30분에 한 번만)이, 상시 서비스와 인프라 상태는 Alertmanager가 맡도록 나눠 같은 실패가 두 번 알려지지 않게 했다.

### Alertmanager

- Discord 웹훅 주소는 설정 파일에 쓰지 않고 `webhook_url_file`로 **별도 파일**(`/etc/alertmanager/discord_webhook`, 권한 제한)에서 읽는다. 저장소에는 `.example`만 둔다
- 같은 장애의 경보를 묶어서(group) 한 번에 보내고, 해결 전까지 정해진 간격으로만 다시 보낸다(repeat)
- 억제(inhibit): 서버 자체가 죽었으면 그 서버의 warning 등급 경보는 숨긴다 (원인 하나에 경보가 줄줄이 오는 것 방지)
- 계획된 작업(장애 시험 등) 전에는 `amtool silence add`로 무음 설정, 끝나면 해제
- 웹 화면은 외부에 열지 않고 SSH 터널로만 접속한다

## Grafana 대시보드

서버별 패널은 USE 방법(Utilization 사용률, Saturation 포화, Errors 오류)으로 구성했다.

| 패널 | 용도 |
|---|---|
| CPU, 메모리, 디스크 사용률 | 사용률·포화 |
| 실패한 systemd 유닛 수 | 배치 작업 실패를 숫자로 바로 보기 |
| 웹 응답 시간 | 기준선 500ms (단위를 ms로 표시) |

실패 유닛 패널은 자동 운영 첫날(11/6) 누락 재수집 작업이 실패한 것을 바로 보여 줬다.

## 측정값

| 항목 | 값 |
|---|---|
| db 서버 상실 → Discord 경보 | 2분 16초 (복구 시험 B) |
| DB 삭제 → Discord 경보 | 2분 4초 (복구 시험 A) |

## 한계

- 모니터링 서버가 하나라 mon이 죽으면 경보도 멈춘다 (감시자를 감시하지 못함). 실무에서는 외부 heartbeat(경보가 일정 시간 안 오면 알림)나 이중화로 보완
- 수집 작업이 "돌았지만 결과가 전부 실패"인 경우는 프로세스가 정상 종료하면 실패 유닛으로 잡히지 않는다. API 키 만료 사고(12/3)가 이 경우였고, 아침 보고서의 API 키 점검으로 보완했다 ([07](07-daily-report.md))

## 트러블슈팅

| 증상 | 원인 | 해결 |
|---|---|---|
| Grafana 임계값에 0.5(초)가 입력되지 않음 | 소수 입력 문제 | 단위를 ms로 바꾸고 500으로 설정 |
| 매일 아침 mon이 먼저 떠서 "응답 없음" 경보가 잘못 울릴 수 있음 | VM 시작 순서 | 시작 db → web → backup → mon, 종료는 역순 (앞 VM의 SSH 응답을 확인한 뒤 다음 VM 시작) |

## 배운 점

TODO
