# 07. AI 일일 점검 보고서

## 목적

SE가 매일 아침 하는 점검(서버 상태, 실패한 작업, 백업, 경보 이력)을 자동으로 모으고, 사람이 읽기 좋은 보고서로 Discord에 보낸다.

## 설계 원칙

| 원칙 | 이유 |
|---|---|
| **판정은 규칙이, 설명은 AI가** | 같은 입력에 항상 같은 판정이 나와야 운영 기준이 된다. AI는 우선순위와 확인 방법만 정리 |
| **데이터가 없으면 "확인불가"** | 쿼리가 틀리거나 수집기가 꺼졌을 때 "정상"으로 보이면 점검 도구가 장애를 숨긴다 |
| AI가 실패해도 보고서는 나간다 | 키 만료, 시간 초과, 과부하에도 규칙 결과는 전송하고 실패 사유를 표시 |
| AI에게는 정리된 지표만 | 로그 원문을 넣지 않아 인젝션 여지를 줄임 (로그는 [08](08-incident-analysis.md)에서 방어책과 함께) |
| 전용 계정, 전용 키, 전용 채널 | `opscheck` 계정, mon 전용 Claude 키(비용 분리), 경보와 분리된 보고서 채널(매일 오는 보고서에 진짜 경보가 묻히지 않게) |

## 구성 (mon)

| 파일 | 역할 |
|---|---|
| `/usr/local/bin/stockapp-daily-check` | Prometheus 지표 8개 항목을 규칙으로 판정, JSON 출력. AI 없음, Python 표준 라이브러리만 사용 |
| `/usr/local/bin/stockapp-daily-report` | 점검 실행 → Claude 요약 → 안전 검사 → Discord 전송 → 토큰 기록 |
| `stockapp-daily-report.service` / `.timer` | 평일 08:30, 꺼져 있었으면 부팅 10분 뒤 (Prometheus 데이터가 쌓일 때까지 대기) |
| `/etc/stockapp-ops/ops.env` | Claude 키 (root:opscheck 0640) |
| `/etc/stockapp-ops/discord_report_webhook` | 보고서 채널 웹훅 (root:opscheck 0640) |
| `/var/lib/stockapp-ops/usage.jsonl` | 실행마다 토큰 사용량 |
| `/var/lib/stockapp-ops/blocked/` | 안전 검사로 뺀 AI 요약 원문 (오탐 판단용) |

## 점검 항목과 기준

| 항목 | 출처 | 주의 | 위험 |
|---|---|---|---|
| 서버 수집 상태 | `up` | - | 하나라도 0 |
| 디스크 사용률 | node_exporter | 80% 이상 | 90% 이상 |
| 메모리 여유 | node_exporter | 15% 미만 | 5% 미만 |
| 실패한 서비스 | node_exporter systemd | - | 1개 이상 |
| 웹 서비스 응답 | blackbox | 500ms 이상 | 실패 |
| 백업 | 백업 지표 | 26시간 초과 | 50시간 초과 또는 가져오기 실패 |
| 경보 | `ALERTS` | 지난 24시간 발생 후 해결 | 발생 중 |
| Claude API 키 | 모델 목록 조회 (토큰 안 씀) | - | 인증 실패 |

결과가 비어도 정상인 항목(실패한 서비스)은 systemd 지표 자체가 있는지 따로 확인한다. 지표가 없으면 확인불가.

## 보고서 형식

```
⚠️ [stockapp 일일 점검] 12/12(토) 17:07 · 종합: 주의
위험 0 · 주의 1 · 확인불가 0 · 정상 7

AI 요약              ← 오늘 먼저 볼 것, 확인 명령 (AI)
점검 결과            ← 나쁜 것부터, 정상이 아닌 항목만 상세 (코드)
판정은 규칙 기준, AI 요약은 참고용 · 모델 · 토큰
```

머리말(종합 판정)과 점검 결과는 **코드가** 쓴다. AI가 무엇을 쓰든 종합 판정은 바뀌지 않는다.

## AI 요약 안전 검사

AI에게 "보기만 하는 명령만 쓰라"고 규칙을 줬지만 프롬프트는 지켜지지 않을 수 있어서, 출력을 코드로 한 번 더 검사한다. 걸리면 **요약 전체**를 빼고 보낸다(문장 일부만 지우면 의미가 바뀔 수 있음).

| 구분 | 예 | 막는 위치 |
|---|---|---|
| 명령 형태가 분명한 패턴 | `systemctl restart`, `rm -r`, `DROP DATABASE`, `dnf install`, `kill -9` | 문장 어디든 |
| 일반 단어 | `reboot`, `shutdown`, `chmod`, `kill` | 명령 안(백틱, `sudo`로 시작하는 줄)에서만 |

처음에는 단어만 보고 막아서 "재부팅(reboot)됐을 가능성 — 확인: `last reboot`" 같은 정상 설명까지 막았다. 차단 사유가 기록되지 않아 오탐인지도 알 수 없었다 → 두 단계로 나누고 차단 사유와 원문을 남기게 바꿨다.

## 시험

| 시험 | 결과 |
|---|---|
| Prometheus 연결 불가 (`--prom` 없는 주소) | 모든 항목 확인불가, 종합 주의, 종료 코드 1 |
| web에서 유닛 하나를 일부러 실패시킴 | 🚨 실패한 서비스 1개, 종료 코드 2 |
| **잘못된 키로 실행 (12/3 사고 재현)** | 🚨 Claude API 키 인증 실패(HTTP 401), AI 요약 실패 표시, 규칙 결과는 정상 전송 |
| AI 없이 실행 (`--no-ai`) | 규칙 결과만 전송 |

## 비용

```bash
sudo python3 -c '
import json, collections
t = collections.defaultdict(lambda: [0, 0, 0, 0])
for line in open("/var/lib/stockapp-ops/usage.jsonl"):
    r = json.loads(line); m = r["ts"][:7]
    t[m][0] += 1; t[m][1] += r.get("input_tokens", 0)
    t[m][2] += r.get("output_tokens", 0); t[m][3] += r.get("thinking_tokens", 0)
for m, (n, i, o, th) in sorted(t.items()):
    print(f"{m}: 실행 {n}회, 입력 {i}, 출력 {o} (thinking {th})")'
```

비용 = 입력 토큰 × 입력 단가 + 출력 토큰 × 출력 단가 (thinking 토큰은 출력으로 과금). 단가는 Anthropic 공식 가격 페이지 기준, 콘솔 청구액과 대조.

## 서비스 격리

```
User=opscheck, NoNewPrivileges, CapabilityBoundingSet= (모두 제거),
ProtectSystem=strict (쓰기는 StateDirectory 만), PrivateDevices, ProtectKernel*,
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX, SystemCallFilter=@system-service ...
```

`systemd-analyze security`: 7.8 (EXPOSED) → **1.2 (OK)**

AI와 연결된 프로그램일수록 할 수 있는 일을 좁혀 둔다. 출력 검사(위험 명령 차단)와 실행 환경 격리를 둘 다 둔 이유.

## 한계

- "지난 24시간 경보"는 PC가 꺼져 있던 시간의 데이터가 없어서, 사실상 전날 PC가 켜져 있던 시간
- 수집 작업의 "돌았지만 일부만 성공" 같은 결과는 아직 보지 못함 (운영 현황 API 연동은 후속 과제)

## 트러블슈팅

| 증상 | 원인 (찾은 방법) | 해결 |
|---|---|---|
| AI 요약이 비어 있는데 성공으로 처리됨 | 응답의 usage에서 `thinking_tokens`가 출력 한도 전부를 차지 (모델이 기본으로 생각부터 함) + 코드가 빈 답에 안내문을 붙여 "내용 있음"으로 오판 | 빈 응답은 실패로 처리, thinking 토큰도 기록, thinking 설정과 출력 한도는 `ops.env`에서 조정 |
| 첫 자동 실행에서 AI 요약이 차단됨 | 단어만 보는 검사 규칙의 오탐 (위 안전 검사 참고) | 검사 규칙 분리, 차단 사유·원문 기록 |
| 서버의 스크립트를 직접 고쳐 저장소와 달라짐 | 설정 드리프트 | 조정 가능한 값은 코드가 아니라 `ops.env`로 |

## 배운 점

TODO
