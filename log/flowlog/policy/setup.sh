#!/usr/bin/env bash
# ============================================================================
# 組み込みポリシー「Configure virtual network to enable Flow Log and Traffic Analytics」
# (3e9965dc-cc13-47ca-8259-a4252fd0cf7b, DeployIfNotExists) でフローログ + TA を作らせる検証
#
#   1. RG / VNet / VM (毎分外向き通信) / ストレージ (既定設定 = 公開・共有キー有効) / LAW を作成
#   2. RG スコープにポリシーを割り当て (システム割り当て MI)
#   3. MI に Contributor を付与 (検証 RG と NetworkWatcherRG)
#   4. 修復タスクでフローログをデプロイさせる
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")"
[[ -f .state ]] || echo "SUFFIX=$(tr -dc a-z0-9 </dev/urandom | head -c5)" > .state
source .state

LOCATION=japaneast
RG="rg-flowlog-pol-${SUFFIX}"
VNET="vnet-flowlog-pol-${SUFFIX}"
SA="stflpol${SUFFIX}"
LAW="law-flowlog-pol-${SUFFIX}"
VM="vm-flpol-${SUFFIX}"
POLICY_DEF="3e9965dc-cc13-47ca-8259-a4252fd0cf7b"
ASSIGN="flowlog-ta-${SUFFIX}"
NW_RG="NetworkWatcherRG"
NW_NAME="NetworkWatcher_${LOCATION}"
TAGS=(project=vnet-flowlog-policy env=sandbox)

log() { printf '\n[%s] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }

log "RG / LAW / Storage"
az group create -n "$RG" -l "$LOCATION" --tags "${TAGS[@]}" -o none
az monitor log-analytics workspace create -g "$RG" -n "$LAW" -l "$LOCATION" --retention-time 30 --tags "${TAGS[@]}" -o none
az storage account create -g "$RG" -n "$SA" -l "$LOCATION" --sku Standard_LRS --kind StorageV2 \
  --min-tls-version TLS1_2 --allow-blob-public-access false --tags "${TAGS[@]}" -o none

log "VNet / VM"
az network vnet create -g "$RG" -n "$VNET" -l "$LOCATION" --address-prefixes 10.50.0.0/16 \
  --subnet-name snet-vm --subnet-prefixes 10.50.1.0/24 --tags "${TAGS[@]}" -o none
az network vnet subnet update -g "$RG" --vnet-name "$VNET" -n snet-vm --default-outbound-access true -o none
cat > cloud-init.yaml <<'EOF'
#cloud-config
write_files:
  - path: /etc/cron.d/flowlog-traffic
    content: |
      * * * * * root curl -s -o /dev/null -m 10 https://www.microsoft.com/ ; curl -s -o /dev/null -m 10 http://example.com/
EOF
rm -f ./tmpkey ./tmpkey.pub && ssh-keygen -q -t ed25519 -N '' -f ./tmpkey
az vm create -g "$RG" -n "$VM" -l "$LOCATION" --image Ubuntu2404 --size Standard_B1s \
  --vnet-name "$VNET" --subnet snet-vm --public-ip-address "" --nsg "" \
  --admin-username azureuser --ssh-key-values ./tmpkey.pub \
  --custom-data cloud-init.yaml --tags "${TAGS[@]}" -o none
rm -f ./tmpkey ./tmpkey.pub cloud-init.yaml

RG_ID=$(az group show -n "$RG" --query id -o tsv)
SA_ID=$(az storage account show -g "$RG" -n "$SA" --query id -o tsv)
LAW_ID=$(az monitor log-analytics workspace show -g "$RG" -n "$LAW" --query id -o tsv)
LAW_GUID=$(az monitor log-analytics workspace show -g "$RG" -n "$LAW" --query customerId -o tsv)
NW_RG_ID=$(az group show -n "$NW_RG" --query id -o tsv)

log "Policy assignment"
cat > params.json <<EOF
{
  "effect":              {"value": "DeployIfNotExists"},
  "vnetRegion":          {"value": "$LOCATION"},
  "storageId":           {"value": "$SA_ID"},
  "timeInterval":        {"value": "10"},
  "workspaceResourceId": {"value": "$LAW_ID"},
  "workspaceRegion":     {"value": "$LOCATION"},
  "workspaceId":         {"value": "$LAW_GUID"},
  "networkWatcherRG":    {"value": "$NW_RG"},
  "networkWatcherName":  {"value": "$NW_NAME"},
  "retentionDays":       {"value": "1"}
}
EOF
az policy assignment create -n "$ASSIGN" --scope "$RG_ID" --policy "$POLICY_DEF" \
  --params @params.json --mi-system-assigned --location "$LOCATION" -o none
rm -f params.json
PID=$(az policy assignment show -n "$ASSIGN" --scope "$RG_ID" --query identity.principalId -o tsv)

log "Role assignment (Contributor) for policy MI: $PID"
for scope in "$RG_ID" "$NW_RG_ID"; do
  az role assignment create --assignee-object-id "$PID" --assignee-principal-type ServicePrincipal \
    --role Contributor --scope "$scope" -o none
done

log "Wait 120s for RBAC propagation, then trigger evaluation + remediation"
sleep 120
az policy state trigger-scan -g "$RG" -o none
az policy remediation create -n "remediate-${SUFFIX}" -g "$RG" --policy-assignment "$ASSIGN" \
  --resource-discovery-mode ReEvaluateCompliance -o none

log "done. check: az policy remediation show -n remediate-${SUFFIX} -g $RG"
