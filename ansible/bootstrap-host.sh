#!/bin/bash
# 새로 만든 VM 에 Ansible 이 접속할 수 있게 준비한다 (WSL 에서 실행)
#   1) Windows 와 WSL 의 known_hosts 에서 같은 IP 의 예전 키를 지운다
#   2) Windows ssh(템플릿에 들어 있는 관리자 키)로 접속해 지문을 확인하고 Ansible 공개키를 덧붙인다
#   3) WSL 에서 Ansible 키로 접속되는지 확인한다
# 지문 확인: 지문을 물으면 VM 콘솔에서 본
#   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
# 값과 같을 때만 yes 를 입력한다 (Windows 한 번, WSL 한 번)
set -euo pipefail
IP=${1:?"사용법: $0 <관리망 IP>   예: $0 192.168.20.12"}
PUB="$HOME/.ssh/ansible_ed25519.pub"
KEY="$HOME/.ssh/ansible_ed25519"
[ -f "$PUB" ] || { echo "$PUB 가 없습니다. WSL 에서 실행하세요." >&2; exit 1; }
command -v ssh.exe >/dev/null || { echo "ssh.exe 를 찾을 수 없습니다. WSL 에서 실행하세요." >&2; exit 1; }

echo "[$(date +%T)] 시작: $IP"
ssh-keygen.exe -R "$IP" >/dev/null 2>&1 || true
ssh-keygen -R "$IP" >/dev/null 2>&1 || true

echo "[$(date +%T)] Windows 에서 첫 접속 (지문 확인)"
ssh.exe "opsadmin@$IP" hostname

echo "[$(date +%T)] Ansible 공개키 등록"
cat "$PUB" | ssh.exe "opsadmin@$IP" 'umask 077; mkdir -p ~/.ssh; echo >> ~/.ssh/authorized_keys; cat >> ~/.ssh/authorized_keys'

echo "[$(date +%T)] WSL 에서 Ansible 키로 접속 (지문 확인)"
ssh -i "$KEY" "opsadmin@$IP" hostname
echo "[$(date +%T)] 완료"
