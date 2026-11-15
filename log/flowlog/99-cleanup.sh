#!/usr/bin/env bash
# ============================================================================
# 後片付け
#   フローログは NetworkWatcherRG 側にできるので RG 削除とは別に消す
# ============================================================================
source "$(dirname "$0")/env.sh"

for s in "${SCENARIOS[@]}"; do
  id=${s%%|*}
  log "flow log 削除: $(fl_name "$id")"
  az network watcher flow-log delete -l "$LOCATION" -n "$(fl_name "$id")" -o none 2>/dev/null || true
done

log "RG 削除: $RG"
az group delete -n "$RG" --yes -o none

rm -f "$STATE_FILE" "$STATE_FILE.created" "$RESULT_FILE"
log "完了"
