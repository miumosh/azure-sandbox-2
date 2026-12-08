#!/usr/bin/env bash
# Member (既定の az ログイン) とゲスト (AZURE_CONFIG_DIR を分けた az ログイン) で az ssh vm を試す
#   GUEST_AZ_DIR: ゲストで az login 済みの設定ディレクトリ
set -uo pipefail
cd "$(dirname "$0")"
RG=${RG:-rg-linux-b2b-entra}
VM=${VM:-vm-linux-b2b-entra}
GUEST_AZ_DIR=${GUEST_AZ_DIR:?guest az config dir}
CMD='echo "OK whoami=$(whoami)"'
try() {
  local who=$1; shift
  local r
  r=$(env "$@" timeout 120 az ssh vm -g "$RG" -n "$VM" -- \
        -o UserKnownHostsFile=./out/known_hosts -o StrictHostKeyChecking=accept-new -o BatchMode=yes "$CMD" 2>&1 |
      grep -v -E '^WARNING: On May|^OpenSSH|Transferred|Bytes per' | tr '\n' ' ' | cut -c1-600)
  echo "[$(date -u +%T)] [$who] $r"
}
try member  -u AZURE_CONFIG_DIR
try guest   AZURE_CONFIG_DIR="$GUEST_AZ_DIR"
