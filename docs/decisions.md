# 경보 규칙

| 경보 | 조건 | 지속 시간 | 등급 |
|---|---|---|---|
| 서버 응답 없음 | `node_exporter` 수집 실패 | 1분 | critical |
| 서비스 헬스체크 실패 | `/api/health`가 200 + `"status":"ok"`가 아님 | 1분 | critical |
| 디스크 위험 | 사용률 90% 이상 | 5분 | critical |
| 디스크 주의 | 사용률 80% 이상 90% 미만 | 15분 | warning |
| 메모리 부족 위험 | 사용률 90% 이상 | 5분 | warning |
| CPU 과부하 | 사용률 90% 이상 | 10분 | warning |
| 시계 오차 | 0.5초 초과 | 5분 | warning |
| 상시 서비스 실패 | `nginx`, `mariadb`, `stockapp-api` 등이 failed 상태 | 1분 | warning |