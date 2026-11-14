## 수집 누락 재수집
- 자동: 평일 15:40 backfill 실행 (배포 후 systemd timer)
- 수동: python -m collector.run backfill [--date YYYY-MM-DD]
- 주의: KIS 당일 분봉 API는 당일만 제공. 당일 재수집을 놓치면 이 방법으로는 복구 불가
- 개선 과제: 과거 분봉 API(FHKST03010230, 1회 120건, 최대 1년 보관)를 쓰면 과거 일자 복구 가능 (미구현)
- 알려진 한계: 거래가 없던 분은 분봉이 없어 복구 실패로 남을 수 있음 / 공휴일 판단 미구현

## 디스크 사용률 기준
- 정상: 80% 미만
- 주의: 80% 이상 90% 미만 → 원인 확인, 정리 또는 확장 계획
- 위험: 90% 이상 → 즉시 조치 (정리 또는 확장)

## 작업 스케줄 관리
- 목록과 다음 실행: systemctl list-timers 'stockapp-*'
- 즉시 실행: sudo systemctl start stockapp-job@<명령>.service
- 실패 목록: systemctl --failed / 실패 후 정리: sudo systemctl reset-failed
- 일시 중지: sudo systemctl stop stockapp-<이름>.timer (재개: start)

## 휴장일 관리
- backend/holidays.txt 에 추가 → 커밋 → 배포 → stockapp-api 재시작
- 매년 12월에 다음 해 KRX 휴장일 공지 확인
- 알려진 한계: 수능일 등 개장·마감 시간 변경일은 미반영 (그날 수집 시간대가 실제와 어긋남)

## VM 운영 주의
- 메모리가 부족해도 VM 은 Suspend 하지 말고 정상 종료 (재개 시 시계가 크게 뒤처짐)
- 스냅샷 복원 후에는 chronyc tracking 으로 시계 확인, 필요하면 sudo chronyc makestep

## 호스트 PC 종료
- scripts/stop-vms.ps1 [-ShutdownHost] 로 mon → backup → web → db 순서 정상 종료
- mon 을 먼저 끄는 이유: 다른 서버 종료 중 잘못된 경보 방지
- 3분 안에 안 꺼지면 강제 종료 여부를 묻는다. 강제 종료했다면 다음 부팅 후 DB 상태 확인
- 장중(평일 09:00~15:40)에는 실행 전 확인 질문
- 전제: 4대 모두 open-vm-tools 실행 중