#!/usr/bin/env bash
# ============================================================================
# bypass パターン別の確認 (terraform output を元に各パターンを表示)
#   usage: ./check.sh [offset]   (既定 26h。メトリクスの遡り期間)
#
#   1. フローログの状態
#   2. ストレージ: 書き込み (PutBlock/PutBlockList) と TA の読み取り (GetBlob/ListBlobs) を認証方式・結果 (Success / AuthorizationError 等) 別に集計
#   3. NWTA DCR の受信行数
#   4. LAW の NTA* テーブル (件数 / 最初の取り込み時刻)
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")"
OFFSET="${1:-26h}"
RG=$(terraform output -raw resource_group_name)

echo "now: $(date -u +%FT%H:%M:%SZ)  rg: $RG  offset: $OFFSET"
terraform output -json patterns | jq -r 'to_entries[] | [.key, (.value.bypass|join(",")), (.value.shared_key|tostring), .value.flow_log_name, .value.storage_account_id, .value.workspace_customer_id, .value.workspace_id] | @tsv' |
while IFS=$'\t' read -r key bypass shared_key fl sa ws_guid ws_id; do
  echo
  echo "=== $key  (bypass=$bypass, shared_key=$shared_key)"

  az network watcher flow-log show -l japaneast -n "$fl" \
    --query "{state:provisioningState, enabled:enabled, ta:flowAnalyticsConfiguration.networkWatcherFlowAnalyticsConfiguration.enabled}" -o tsv |
    sed 's/^/  flow log (state, enabled, ta): /'

  echo "  storage (API/認証方式/結果 = 合計):"
  az monitor metrics list --resource "$sa/blobServices/default" --metric Transactions \
    --interval PT1H --aggregation Total --offset "$OFFSET" \
    --filter "ApiName eq '*' and Authentication eq '*' and ResponseType eq '*'" -o json |
  jq -r '.value[0].timeseries[] | ((.metadatavalues|map({(.name.value):.value})|add) as $m
    | "    \($m.apiname)/\($m.authentication)/\($m.responsetype) = \([.data[].total//0]|add)")' | sort

  echo "  TA 読み取りの初回 (GetBlob / ListBlobs):"
  az monitor metrics list --resource "$sa/blobServices/default" --metric Transactions \
    --interval PT15M --aggregation Total --offset "$OFFSET" \
    --filter "ApiName eq '*' and Authentication eq '*'" -o json |
  jq -r '[.value[0].timeseries[] | ((.metadatavalues|map({(.name.value):.value})|add) as $m
    | select($m.apiname|test("^(GetBlob|ListBlobs)$")) | .data[] | select((.total//0)>0) | .timeStamp)] | sort | first // "なし"' |
    sed 's/^/    /'

  dcr=$(az resource list -g "$RG" --resource-type Microsoft.Insights/dataCollectionRules \
        --query "[?contains(name,'${ws_guid:0:30}')].id | [0]" -o tsv)
  if [[ -n "$dcr" ]]; then
    az monitor metrics list --resource "$dcr" --metric RowsReceived_Count --interval PT1H --offset "$OFFSET" -o json |
      jq -r '"  DCR RowsReceived = \([.value[0].timeseries[]?.data[]?.total//0]|add // 0)"'
  else
    echo "  DCR: (NWTA DCR なし)"
  fi

  echo "  LAW:"
  az monitor log-analytics query -w "$ws_guid" -o table \
    --analytics-query "union withsource=T NTA* | summarize n=count(), firstIngest=min(ingestion_time()), lastIngest=max(ingestion_time()) by T" 2>/dev/null |
    sed 's/^/    /' || echo "    NTA* テーブルなし (未着)"
done
