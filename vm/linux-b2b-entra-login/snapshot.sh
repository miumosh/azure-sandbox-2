#!/usr/bin/env bash
# VM の OS 側で Entra ログイン関連の状態を採取する (ローカル管理者 azureuser で鍵ログイン)
#   ./snapshot.sh <label>   -> out/<label>.txt
set -euo pipefail
cd "$(dirname "$0")"
LABEL=${1:?label}
IP=$(terraform output -raw public_ip)
mkdir -p out
ssh -i ./id_vm -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=./out/known_hosts azureuser@"$IP" 'bash -s' > "out/${LABEL}.txt" 2>&1 <<'REMOTE'
echo "## dpkg (aad*)";            dpkg -l | awk '/aad/{print $1,$2,$3}' || true
echo "## nsswitch passwd/group";  grep -E '^(passwd|group|shadow):' /etc/nsswitch.conf
echo "## sshd AuthorizedKeysCommand"; sudo grep -rn -iE 'AuthorizedKeysCommand|aad' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/ 2>/dev/null || echo "(none)"
echo "## pam aad";                sudo grep -rln aad /etc/pam.d/ 2>/dev/null || echo "(none)"
echo "## sudoers aad";            sudo grep -rln -i aad /etc/sudoers /etc/sudoers.d/ 2>/dev/null || echo "(none)"
echo "## /etc/aad*";              ls -la /etc/aad* 2>/dev/null || echo "(none)"
echo "## /home";                  ls -la /home
echo "## extension dirs";         sudo ls /var/lib/waagent/ | grep -i -E 'ActiveDirectory|aad' || echo "(none)"
echo "## IMDS identity";          curl -s -H Metadata:true "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://management.azure.com/" | head -c 120; echo
REMOTE
cat "out/${LABEL}.txt"
