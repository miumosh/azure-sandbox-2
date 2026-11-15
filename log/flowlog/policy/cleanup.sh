#!/usr/bin/env bash
# setup.sh で作ったものをすべて削除する
#   フローログ (NetworkWatcherRG 側) / ポリシー割り当て / MI のロール割り当て (サブスクリプション・NetworkWatcherRG) / RG
set -euo pipefail
cd "$(dirname "$0")"
source .state
RG="rg-flowlog-pol-${SUFFIX}"
ASSIGN="flowlog-ta-${SUFFIX}"
RG_ID=$(az group show -n "$RG" --query id -o tsv)
PID=$(az policy assignment show -n "$ASSIGN" --scope "$RG_ID" --query identity.principalId -o tsv 2>/dev/null || true)

# ポリシー由来のフローログ (名前は <vnet>-<rg>-flowlog)
for fl in $(az network watcher flow-log list -l japaneast --query "[?contains(targetResourceId,'${RG}')].name" -o tsv); do
  echo "delete flow log: $fl"; az network watcher flow-log delete -l japaneast -n "$fl"
done

# 修復タスク → 割り当て (先に割り当てを消して DINE の再作成を止める)
for r in $(az policy remediation list -g "$RG" --query "[].name" -o tsv); do az policy remediation delete -n "$r" -g "$RG"; done
az policy assignment delete -n "$ASSIGN" --scope "$RG_ID" || true

# MI のロール割り当て (RG 外のスコープは RG 削除では消えない)
if [[ -n "$PID" ]]; then
  for id in $(az role assignment list --assignee "$PID" --all --query "[].id" -o tsv); do
    echo "delete role assignment: $id"; az role assignment delete --ids "$id"
  done
fi

az group delete -n "$RG" --yes
rm -f .state
echo "cleanup done"
