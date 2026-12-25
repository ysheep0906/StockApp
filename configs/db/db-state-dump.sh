#!/bin/bash
# db 서버의 현재 설정을 "읽기만" 해서 출력한다 (Ansible 플레이북 작성용, 아무것도 바꾸지 않음)
# 실행: sudo bash db-state-dump.sh > db-state.txt 2>&1
# 비밀값: 비밀번호·키·토큰 줄은 값을 가리고, SSH 공개키 본문은 생략한다
#         DB 사용자는 이름·호스트·인증 방식만 출력한다 (해시 없음)
export PATH=/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin

mask() { sed -E 's/((pass(word)?|secret|token|key)[A-Za-z_-]*[[:space:]]*[=:][[:space:]]*).*/\1<가림>/I'; }
sec()  { printf '\n===== %s =====\n' "$1"; }
body() { grep -v -E '^[[:space:]]*(#|;|$)' "$1" | mask; }

sec "기본"
hostnamectl --static; cat /etc/rocky-release; uname -r; getenforce

sec "네트워크"
ip -br addr
nmcli -t -f NAME,DEVICE,TYPE con show --active

sec "디스크"
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT

sec "LVM"
pvs; vgs; lvs -o lv_name,vg_name,lv_size,lv_path

sec "fstab"
body /etc/fstab

sec "마운트와 SELinux 라벨"
findmnt /var/lib/mysql
ls -ldZ /var/lib/mysql /var/backups/stockapp 2>&1

sec "MariaDB 패키지"
rpm -qa | grep -i -E 'mariadb|galera' | sort

sec "dnf 저장소와 모듈"
dnf -q repolist 2>/dev/null
ls /etc/yum.repos.d/
dnf -q module list --enabled 2>/dev/null

sec "MariaDB 설정 (/etc/my.cnf.d)"
ls -l /etc/my.cnf.d/
for f in /etc/my.cnf.d/*.cnf; do echo "-- $f"; body "$f"; done

sec "mariadb 추가 설정 (drop-in)"
ls -l /etc/systemd/system/mariadb.service.d/ 2>&1
for f in /etc/systemd/system/mariadb.service.d/*.conf; do [ -f "$f" ] && { echo "-- $f"; body "$f"; }; done

sec "직접 만든 systemd 유닛"
for u in /etc/systemd/system/*.service /etc/systemd/system/*.timer; do
  [ -f "$u" ] && { echo "-- $u"; body "$u"; }
done

sec "exporter 유닛"
for u in $(systemctl list-unit-files --no-pager --no-legend --type=service | awk '/exporter/{print $1}'); do
  echo "-- $u"; systemctl cat "$u" | grep -v -E '^[[:space:]]*(#|$)' | mask
done

sec "켜진 서비스"
systemctl list-unit-files --state=enabled --no-pager --no-legend --type=service

sec "타이머"
systemctl list-timers --all --no-pager

sec "방화벽"
echo "기본 존: $(firewall-cmd --get-default-zone)"
firewall-cmd --get-active-zones
for z in $(firewall-cmd --get-active-zones | grep -v '^[[:space:]]'); do
  echo "-- zone $z"; firewall-cmd --zone="$z" --list-all
done

sec "SELinux 로컬 변경"
if command -v semanage >/dev/null; then
  echo "[boolean]"; semanage boolean -l -C
  echo "[fcontext]"; semanage fcontext -l -C
  echo "[port]"; semanage port -l -C
else
  echo "(semanage 없음)"
fi

sec "계정 (일반 계정과 서비스 계정)"
getent passwd | awk -F: '($3>=1000 && $3<65534) || $1 ~ /bkpull|opsdiag|node|prom/ {print $1, "uid="$3, "gid="$4, $6, $7}'

sec "그룹"
getent group | awk -F: '($3>=1000 && $3<65534) || $1 ~ /bkpull|opsdiag|wheel/ {print $1, "gid="$3, "members="$4}'

sec "authorized_keys (옵션만, 키 본문 생략)"
find / -xdev -path '*/.ssh/authorized_keys' 2>/dev/null | while read -r f; do
  echo "-- $f"
  stat -c '%A %U:%G %n' "$(dirname "$f")" "$f"
  sed -E 's/(ssh-ed25519|ssh-rsa|ecdsa-sha2-[a-z0-9]+|sk-[A-Za-z0-9@.-]+) [A-Za-z0-9+\/=]+/\1 <키 생략>/' "$f"
done

sec "sudoers.d"
ls -l /etc/sudoers.d/
for f in /etc/sudoers.d/*; do echo "-- $f"; body "$f"; done

sec "sshd 주요 설정"
sshd -T 2>/dev/null | grep -E '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers|allowgroups|listenaddress) '
ls -l /etc/ssh/sshd_config.d/

sec "설치한 스크립트 (해시는 저장소 파일과 비교용)"
ls -l /usr/local/sbin /usr/local/bin
sha256sum /usr/local/sbin/* /usr/local/bin/* 2>/dev/null

sec "백업 폴더"
ls -ld /var/backups /var/backups/stockapp
ls -l /var/backups/stockapp | tail -n 5

sec "chrony"
body /etc/chrony.conf

sec "DB 사용자 (해시 제외)"
DBC=$(command -v mariadb || command -v mysql)
"$DBC" -N -e "SELECT user, host, plugin FROM mysql.user ORDER BY user, host"

sec "DB별 테이블 수"
"$DBC" -N -e "SELECT table_schema, COUNT(*) FROM information_schema.tables GROUP BY table_schema"

sec "끝"