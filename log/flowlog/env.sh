# shellcheck shell=bash
# ============================================================================
# 共通設定 (各スクリプトから source する)
# - サフィックスは初回に生成して .state に保存する (.gitignore 済み)
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_FILE="$SCRIPT_DIR/.state"
RESULT_FILE="$SCRIPT_DIR/.state.result"

if [[ ! -f "$STATE_FILE" ]]; then
  echo "SUFFIX=$(tr -dc 'a-z0-9' </dev/urandom | head -c 5)" >"$STATE_FILE"
fi
# shellcheck disable=SC1090
source "$STATE_FILE"

LOCATION="japaneast"
RG="rg-flowlog-cli-${SUFFIX}"
VNET="vnet-flowlog-cli-${SUFFIX}"
NSG="nsg-flowlog-cli-${SUFFIX}"
UAMI="id-flowlog-cli-${SUFFIX}"
VM_SIZE="Standard_B1s"
VM_IMAGE="Ubuntu2404"

# Network Watcher はサブスクリプション × リージョンで 1 つ (既存を使う)
NW_RG="NetworkWatcherRG"
NW_NAME="NetworkWatcher_${LOCATION}"

TAGS=(project=vnet-flowlog-cli env=sandbox)

# ----------------------------------------------------------------------------
# シナリオ定義
#   id | publicNetworkAccess | defaultAction | bypass | 追加設定 | 期待
#   それぞれ専用のサブネット + VM + ストレージ + サブネット単位のフローログを持つ
# ----------------------------------------------------------------------------
SCENARIOS=(
  "a|Disabled|Deny|AzureServices|-|OK   ベースライン (前回 Terraform 検証の再現)"
  "b|Disabled|Deny|None|-|NG   bypass なし"
  "c|Enabled|Deny|AzureServices|-|OK   FAQ どおりの selected networks 構成"
  "d|Enabled|Deny|None|-|NG   selected networks で bypass なし"
  "e|Enabled|Allow|None|-|OK   全公開なら bypass 不要か"
  "f|Disabled|Deny|None|pe|?    プライベートエンドポイントで代替できるか"
  "g|Disabled|Deny|None|rir|?    リソースインスタンスルール (networkWatchers) で代替できるか"
  "h|Disabled|Deny|None|uami|?    フローログのユーザー割り当て MI + RBAC で代替できるか"
)

sa_name() { echo "stflcli${SUFFIX}$1"; }   # 3-24 文字 英小文字+数字
subnet_name() { echo "snet-$1"; }
subnet_prefix() { local i; i=$(( $(printf '%d' "'$1") - 96 )); echo "10.20.${i}.0/24"; }  # a→10.20.1.0/24
vm_name() { echo "vm-flcli-$1"; }
fl_name() { echo "fl-flcli-${SUFFIX}-$1"; }

log() { printf '\n[%s] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
