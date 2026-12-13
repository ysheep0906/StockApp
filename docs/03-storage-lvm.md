# 03. 스토리지: 데이터 디스크 분리와 LVM 무중단 확장

## 목적

- OS 디스크와 데이터 디스크를 분리해서, 데이터가 가득 차도 OS(로그, 원격 접속)는 살아 있게 한다
- LVM으로 구성해서 서비스를 멈추지 않고 용량을 늘릴 수 있게 한다

## 구성

| 서버 | 데이터 디스크 | VG | LV | 마운트 | fstab 옵션 |
|---|---|---|---|---|---|
| web | 10GB (nvme0n2) | vg_data | lv_www | /var/www | defaults |
| db | 10GB (nvme0n2) | vg_data | lv_mysql | /var/lib/mysql | defaults |
| backup | 30GB (nvme0n2) + 20GB (nvme0n3) | vg_data | lv_backup | /backup | defaults,nodev,nosuid,noexec |

- LV는 처음에 VG의 80%만 할당 (XFS는 축소할 수 없음 → 작게 시작해서 필요할 때 확장)
- fstab에는 바뀔 수 있는 장치 이름 대신 LVM 경로를 쓰고, 재부팅 전에 `findmnt --verify`로 검증
- 새로 마운트한 경로는 `restorecon`으로 SELinux 라벨 복원
- MariaDB는 데이터 디스크가 마운트된 뒤에만 시작하도록 systemd 드롭인에 `RequiresMountsFor=/var/lib/mysql` (마운트 실패 시 빈 OS 디스크에 새 DB를 만드는 사고 방지)
- backup은 실행 금지 옵션(noexec 등): 여러 서버의 데이터가 모이는 곳이라 악성 파일이 섞여도 실행되지 않게

## 구성 절차 (web 예시)

```bash
lsblk                                            # 새 디스크가 nvme0n2 이고 비어 있는지 먼저 확인
sudo pvcreate /dev/nvme0n2
sudo vgcreate vg_data /dev/nvme0n2
sudo lvcreate -n lv_www -l 80%VG vg_data
sudo mkfs.xfs /dev/vg_data/lv_www
echo '/dev/vg_data/lv_www /var/www xfs defaults 0 0' | sudo tee -a /etc/fstab
sudo findmnt --verify
sudo systemctl daemon-reload && sudo mount /var/www
sudo restorecon -Rv /var/www
```

## 확장 실습 결과

| 단계 | 서버 | 크기 | 사용률 | VG 여유 |
|---|---|---|---|---|
| 확장 전 | web | 8.0G (VG의 80%) | - | 약 2.0G (VG 10G − LV 8G) |
| VG 여유로 +1GB 후 (2026-12-13 측정) | web | 9.0G | 2% | 1.00G |

web의 확장 후 크기 9.0G는 장애 분석 시험(2026-12-13)의 `df` 결과(`/dev/mapper/vg_data-lv_www xfs 9.0G`)로도 확인된다.

측정 방법

- 크기, 사용률: `df -h <마운트 위치>`의 `Size`, `Use%`
- VG 여유: `sudo vgs`의 `VFree`

### 확장 명령

```bash
sudo lvextend -r -L +1G /dev/vg_data/lv_www      # -r: LV 와 파일시스템(XFS)을 함께 늘림
```

`-r`이 없으면 LV만 늘고 파일시스템은 그대로라 `df`의 크기가 변하지 않는다.

### 무중단 확인

- 확장하는 동안 다른 세션에서 1초마다 `/var/www`에 시각을 기록
- 기록 사이 간격이 2초를 넘는 곳을 `awk`로 검사 → **끊긴 구간 없음**
- 결과 캡처: `images/03-lvm-no-downtime.png`

```bash
# 세션 1: 1초마다 기록
while true; do date +%s.%N | sudo tee -a /var/www/write-test.log >/dev/null; sleep 1; done
# 세션 2: 확장 후, 간격 검사
awk 'NR>1 && $1-prev>2 {print "끊김:", prev, "→", $1} {prev=$1}' /var/www/write-test.log
```

### 운영 기준 (런북에도 기록)

| 상태 | 디스크 사용률 | 조치 |
|---|---|---|
| 정상 | 80% 미만 | - |
| 주의 | 80% 이상 90% 미만 | 원인 확인, 정리 또는 확장 계획 |
| 위험 | 90% 이상 | 즉시 정리 또는 확장 |

같은 기준을 아침 점검 보고서([07](07-daily-report.md))의 디스크 판정에 그대로 쓴다.

## 위험 요소와 한계

- backup의 LV가 디스크 2개에 걸쳐 있어, 하나만 고장 나도 LV 전체를 잃을 수 있음 (중복 없음)
  - 실무 대응: RAID 또는 저장소 수준 복제 + 별도 백업
- 디스크 추가는 VMware에서 VM을 끈 상태로 함 (확장 자체는 무중단)
- web의 VG 여유는 약 1GB뿐이라, 큰 확장이 필요하면 디스크 추가가 먼저다. 장애 분석 시험에서 AI가 VG 여유를 모른 채 `+2G` 확장을 제안한 적이 있어 진단 수집 항목에 `vgs`를 추가했다 ([08](08-incident-analysis.md))

## 트러블슈팅

- 디스크 이름이 `sdb`가 아닌 `nvme0n2`로 표시됨: VM 디스크 종류가 NVMe라서 이름 규칙이 다름 (`nvme0n1`=OS, `n2`부터 추가 디스크)

## 배운 점

TODO
