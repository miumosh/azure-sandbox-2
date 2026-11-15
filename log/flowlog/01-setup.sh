#!/usr/bin/env bash
# ============================================================================
# 検証環境の作成
#   RG / VNet / NSG / シナリオごとのサブネット + VM + ストレージ + サブネット単位フローログ
#   冪等ではない (やり直すときは 99-cleanup.sh で消してから)
# ============================================================================
source "$(dirname "$0")/env.sh"

SUB_ID=$(az account show --query id -o tsv)
TENANT_ID=$(az account show --query tenantId -o tsv)
NW_ID="/subscriptions/${SUB_ID}/resourceGroups/${NW_RG}/providers/Microsoft.Network/networkWatchers/${NW_NAME}"

log "RG / VNet / NSG / UAMI"
az group create -n "$RG" -l "$LOCATION" --tags "${TAGS[@]}" -o none
az network nsg create -g "$RG" -n "$NSG" -l "$LOCATION" --tags "${TAGS[@]}" -o none
az network vnet create -g "$RG" -n "$VNET" -l "$LOCATION" --address-prefixes 10.20.0.0/16 --tags "${TAGS[@]}" -o none
az network vnet subnet create -g "$RG" --vnet-name "$VNET" -n snet-pe --address-prefixes 10.20.100.0/24 -o none
az identity create -g "$RG" -n "$UAMI" -l "$LOCATION" --tags "${TAGS[@]}" -o none
# az CLI の flow-log は resourceGroups の大文字小文字を厳密に見るので正規化する
UAMI_ID=$(az identity show -g "$RG" -n "$UAMI" --query id -o tsv | sed "s|/resourcegroups/|/resourceGroups/|")
UAMI_PRINCIPAL=$(az identity show -g "$RG" -n "$UAMI" --query principalId -o tsv)

# VM の SSH 鍵: 作成に必須なので一時生成するが、ログインはしない。秘密鍵は作成後に破棄する
KEY_DIR=$(mktemp -d)
ssh-keygen -q -t ed25519 -N '' -f "$KEY_DIR/id" -C flowlog-cli

# 毎分外向き通信を発生させる (フローログに確実に載せるため)
CLOUD_INIT="$KEY_DIR/cloud-init.yaml"
cat >"$CLOUD_INIT" <<'EOF'
#cloud-config
write_files:
  - path: /etc/cron.d/flowlog-traffic
    content: |
      * * * * * root curl -s -o /dev/null -m 10 https://www.microsoft.com/ ; curl -s -o /dev/null -m 10 http://example.com/
EOF

for s in "${SCENARIOS[@]}"; do
  IFS='|' read -r id pna def bypass extra _ <<<"$s"
  sa=$(sa_name "$id"); sn=$(subnet_name "$id")

  if az storage account show -g "$RG" -n "$sa" -o none 2>/dev/null; then
    log "[$id] 作成済みのサブネット / VM / ストレージはスキップ"
    sa_id=$(az storage account show -g "$RG" -n "$sa" --query id -o tsv)
  else
  log "[$id] subnet / VM"
  az network vnet subnet create -g "$RG" --vnet-name "$VNET" -n "$sn" \
    --address-prefixes "$(subnet_prefix "$id")" --nsg "$NSG" --default-outbound-access true -o none
  az vm create -g "$RG" -n "$(vm_name "$id")" -l "$LOCATION" --image "$VM_IMAGE" --size "$VM_SIZE" \
    --vnet-name "$VNET" --subnet "$sn" --public-ip-address "" --nsg "" \
    --admin-username azureuser --authentication-type ssh --ssh-key-values "$KEY_DIR/id.pub" \
    --custom-data "$CLOUD_INIT" --storage-sku Standard_LRS --tags "${TAGS[@]}" --no-wait -o none

  log "[$id] storage: publicNetworkAccess=$pna defaultAction=$def bypass=$bypass extra=$extra"
  az storage account create -g "$RG" -n "$sa" -l "$LOCATION" --sku Standard_LRS --kind StorageV2 \
    --public-network-access "$pna" --default-action "$def" --bypass "$bypass" \
    --allow-shared-key-access false --allow-blob-public-access false --min-tls-version TLS1_2 \
    --tags "${TAGS[@]}" scenario="$id" -o none
  sa_id=$(az storage account show -g "$RG" -n "$sa" --query id -o tsv)
  fi

  fl_extra=()
  case "$extra" in
    pe)
      az network private-endpoint show -g "$RG" -n "pe-$sa" -o none 2>/dev/null ||
      az network private-endpoint create -g "$RG" -n "pe-$sa" -l "$LOCATION" --vnet-name "$VNET" --subnet snet-pe \
        --private-connection-resource-id "$sa_id" --group-id blob --connection-name "pec-$sa" -o none
      ;;
    rir)
      [[ -n $(az storage account show -g "$RG" -n "$sa" --query "networkRuleSet.resourceAccessRules[0].resourceId" -o tsv) ]] ||
      if ! err=$(az storage account network-rule add -g "$RG" --account-name "$sa" --resource-id "$NW_ID" --tenant-id "$TENANT_ID" -o none 2>&1); then
        code=$(grep -oE '\(([A-Za-z]+)\)' <<<"$err" | head -1 | tr -d '()')
        echo "  → リソースインスタンスルール設定不可: $code"
        grep -q "^$id|rir=" "$RESULT_FILE" || echo "$id|rir=NG($code)|networkWatchers はリソースインスタンスルールに指定できない" >>"$RESULT_FILE"
      fi
      ;;
    uami)
      [[ -n $(az role assignment list --assignee "$UAMI_PRINCIPAL" --scope "$sa_id" --query "[0].id" -o tsv) ]] ||
      az role assignment create --assignee-object-id "$UAMI_PRINCIPAL" --assignee-principal-type ServicePrincipal \
        --role "Storage Blob Data Contributor" --scope "$sa_id" -o none
      fl_extra=(--user-assigned-identity "$UAMI_ID")
      ;;
  esac

  create_fl() {
    az network watcher flow-log create -l "$LOCATION" -n "$(fl_name "$id")" \
      --subnet "$(az network vnet subnet show -g "$RG" --vnet-name "$VNET" -n "$sn" --query id -o tsv)" \
      --storage-account "$sa_id" --retention 1 --log-version 2 --tags "${TAGS[@]}" "${fl_extra[@]}" -o none
  }
  if az network watcher flow-log show -l "$LOCATION" -n "$(fl_name "$id")" -o none 2>/dev/null; then
    log "[$id] flow log 作成済み"
    continue
  fi

  # 1 段目: 指定した設定のまま作成できるか (作成時に Network Watcher がストレージへの到達性を検証する)
  log "[$id] flow log (subnet) 作成 — 設定どおり"
  if err=$(create_fl 2>&1); then
    echo "$id|create=OK|" >>"$RESULT_FILE"
  else
    code=$(grep -oE '\(([A-Za-z]+)\)' <<<"$err" | head -1 | tr -d '()')
    echo "  → 拒否: $code"
    echo "$id|create=NG($code)|bypass を一時的に AzureServices にして作成し、None に戻した" >>"$RESULT_FILE"
    # 2 段目: bypass を一時的に付けて作成し、戻す (作成後に bypass が外れた状態で書き込めるかを見る)
    az storage account update -g "$RG" -n "$sa" --bypass AzureServices -o none
    sleep 120   # ネットワーク設定の反映に 2 分ほどかかる
    create_fl
    az storage account update -g "$RG" -n "$sa" --bypass "$bypass" -o none
    log "[$id] bypass を $bypass に戻した"
  fi
done

log "VM の作成完了を待つ"
for s in "${SCENARIOS[@]}"; do
  id=${s%%|*}
  az vm wait -g "$RG" -n "$(vm_name "$id")" --created
done
rm -rf "$KEY_DIR"

log "完了。10 分ほど待ってから ./02-check.sh を実行する"
date -u +%FT%TZ >>"$STATE_FILE.created"
