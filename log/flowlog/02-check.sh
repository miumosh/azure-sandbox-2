#!/usr/bin/env bash
# ============================================================================
# 書き込み結果の確認 (データプレーンは閉じているのでコントロールプレーン + メトリクスで判定)
#   ./02-check.sh [offset]   offset 既定 1h (az monitor metrics の --offset)
# ============================================================================
source "$(dirname "$0")/env.sh"
OFFSET="${1:-1h}"

printf '%-2s %-9s %-6s %-14s %-5s | %-9s %-27s | %s\n' \
  id pna def bypass extra fl-state "container(lastModified)" "PutBlock/PutBlockList (Auth/Result=count)"
for s in "${SCENARIOS[@]}"; do
  IFS='|' read -r id pna def bypass extra _ <<<"$s"
  sa=$(sa_name "$id")
  sa_id=$(az storage account show -g "$RG" -n "$sa" --query id -o tsv)

  fl_state=$(az network watcher flow-log show -l "$LOCATION" -n "$(fl_name "$id")" \
    --query "join('/',[provisioningState, to_string(enabled)])" -o tsv 2>/dev/null || echo missing)
  cont=$(az storage container-rm list --storage-account "$sa_id" \
    --query "[?name=='insights-logs-flowlogflowevent'].lastModifiedTime | [0]" -o tsv 2>/dev/null)
  metrics=$(az monitor metrics list --resource "$sa_id" --metric Transactions --interval PT1M --offset "$OFFSET" \
    --filter "ApiName eq '*' and Authentication eq '*' and ResponseType eq '*'" -o json 2>/dev/null |
    jq -r '[.value[].timeseries[]
            | ((.metadatavalues | map({(.name.value): .value}) | add) as $m
               | select($m.apiname == "PutBlock" or $m.apiname == "PutBlockList")
               | {k: "\($m.authentication)/\($m.responsetype)", n: ([.data[].total // 0] | add)})
            | select(.n > 0)]
           | group_by(.k) | map("\(.[0].k)=\(map(.n)|add)") | join(" ")')

  printf '%-2s %-9s %-6s %-14s %-5s | %-9s %-27s | %s\n' \
    "$id" "$pna" "$def" "$bypass" "$extra" "$fl_state" "${cont:-なし}" "${metrics:-なし}"
done

echo
echo "詳細 (1 分ごとの推移): ./02-check.sh の metrics 部分を --filter を変えて実行するか、"
echo "  az monitor metrics list --resource <sa_id> --metric Transactions --interval PT1M --offset $OFFSET \\"
echo "    --filter \"ApiName eq '*' and Authentication eq '*' and ResponseType eq '*'\" -o json"
