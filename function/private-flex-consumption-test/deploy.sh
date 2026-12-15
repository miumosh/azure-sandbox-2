#!/usr/bin/env bash
# ============================================================================
# terraform apply 後のビルド / デプロイ / 確認を az CLI で行う
#   ビルド VM には Public IP がないので、VM 上の操作はすべて az vm run-command invoke
#
#   ./deploy.sh <step> [args]
#
# steps:
#   vmprep            VM: python3-venv / zip / Azure CLI を入れて az login --identity (初回のみ。Firewall 経由)
#   build [BUILD_ID]  VM: src/ を VM に送り、pip install --target .python_packages で依存を入れて Zip 化
#                     (リモートビルドはしない)。BUILD_ID 省略時は日時
#   onedeploy         VM: az functionapp deployment source config-zip (= OneDeploy, scm の PE 経由)
#                     所要時間と終了コードを記録する。★ 検証対象
#   blobdeploy [NAME] VM: Zip を app-package コンテナーに直接置き (既定 released-package.zip)、手元から restart
#                     (OneDeploy を使わない参考パターン)
#   status            手元: パターン / 関数一覧 / デプロイ状態 (デプロイセンターの元データ) / 関数ログ
#   check             VM: 名前解決 (PE に向くか) / ping 関数 / output・app-package の Blob 一覧
#   fwlog [MIN]       手元: Firewall の拒否ログ (既定 直近 60 分)。Function が外に何をしに行って落ちたか
#   case [LABEL]      build -> onedeploy -> 3 分待ち -> status -> check -> fwlog を out/ に記録
#                     LABEL 省略時は現在のパターン (terraform output pattern) から作る
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")"

usage() { sed -n '2,/^set -euo/p' "$0" | grep '^#' | grep -v '^# ====' | sed 's/^# \{0,1\}//'; exit 1; }
[[ ${1:-} =~ ^(vmprep|build|onedeploy|blobdeploy|status|check|fwlog|case)$ ]] || usage
command -v jq >/dev/null || { echo "jq が必要です" >&2; exit 1; }

TF=$(terraform output -json)
out() { jq -r "$1" <<<"$TF"; }

RG=$(out .resource_group_name.value)
APP=$(out .function_app_name.value)
APP_ID=$(out .function_app_id.value)
ST=$(out .storage_account_name.value)
PKG_C=$(out .package_container.value)
OUT_C=$(out .output_container.value)
VM=$(out .vm_name.value)
LAW=$(out .log_analytics_workspace_id.value)
PATTERN=$(out '.pattern.value | "func-\(.function_inbound)_nsg-\(.pe_nsg)_st-\(.storage_inbound)"')

BUILD_DIR=/opt/build
ZIP=$BUILD_DIR/app.zip

log() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

# VM でスクリプトを実行し、stdout / stderr を表示する
rc() {
  az vm run-command invoke -g "$RG" -n "$VM" --command-id RunShellScript --scripts "$1" \
    --query 'value[0].message' -o tsv
}

scm_host() {
  az functionapp show -g "$RG" -n "$APP" --query "hostNameSslStates[?hostType=='Repository'].name | [0]" -o tsv
}

vmprep() {
  log "VM 準備 (apt / Azure CLI / az login --identity)"
  rc "$(cat <<'EOS'
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -q >/dev/null
apt-get install -y -q python3-venv python3-pip zip unzip dnsutils jq >/dev/null
command -v az >/dev/null || curl -sL https://aka.ms/InstallAzureCLIDeb | bash >/dev/null
az login --identity -o none
python3 --version; az version --query '"azure-cli"' -o tsv
EOS
)"
}

build() {
  local id=${1:-$(date +%Y%m%d-%H%M%S)}
  log "ビルド (BUILD_ID=$id)"
  local b64
  b64=$(tar czf - -C src --exclude=.venv --exclude=__pycache__ --exclude=local.settings.json . | base64 -w0)
  rc "$(cat <<EOS
set -e
rm -rf $BUILD_DIR && mkdir -p $BUILD_DIR/src && cd $BUILD_DIR/src
echo '$b64' | base64 -d | tar xzf -
sed -i 's/__BUILD_ID__/$id/' function_app.py
python3 -m venv $BUILD_DIR/venv
$BUILD_DIR/venv/bin/pip install -q --upgrade pip
# Flex (リモートビルドなし) はこの場所の依存を読む
$BUILD_DIR/venv/bin/pip install -q --target .python_packages/lib/site-packages -r requirements.txt
zip -qr $ZIP . -x '.funcignore'
ls -l $ZIP; unzip -l $ZIP | tail -1; grep -m1 BUILD_ID function_app.py
EOS
)"
}

onedeploy() {
  log "OneDeploy (az functionapp deployment source config-zip) from VM"
  rc "$(cat <<EOS
cd $BUILD_DIR
az login --identity -o none
start=\$(date +%s)
az functionapp deployment source config-zip -g $RG -n $APP --src $ZIP --build-remote false --timeout 900 > deploy.out 2> deploy.err
code=\$?
echo "exit_code=\$code elapsed=\$(( \$(date +%s) - start ))s"
echo '--- stdout (tail)'; tail -c 1500 deploy.out
echo '--- stderr (tail)'; tail -c 1500 deploy.err
EOS
)"
}

blobdeploy() {
  local name=${1:-released-package.zip}
  log "Zip を $ST/$PKG_C/$name に直接配置 (VM の MI)"
  rc "$(cat <<EOS
set -e
az login --identity -o none
az storage blob upload --auth-mode login --account-name $ST -c $PKG_C -n $name -f $ZIP --overwrite -o none
az storage blob list --auth-mode login --account-name $ST -c $PKG_C --query '[].{name:name,size:properties.contentLength,modified:properties.lastModified}' -o table
EOS
)"
  log "Function を再起動 (手元から)"
  az functionapp restart -g "$RG" -n "$APP"
}

status() {
  log "パターン: $PATTERN"
  az functionapp show -g "$RG" -n "$APP" \
    --query '{state:state, publicNetworkAccess:publicNetworkAccess, defaultHost:defaultHostName}' -o table
  az functionapp config access-restriction show -g "$RG" -n "$APP" \
    --query '{default:ipSecurityRestrictionsDefaultAction, rules:ipSecurityRestrictions[].{name:name,action:action,tag:tag,ip:ipAddress,subnet:vnetSubnetResourceId}}' -o json || true

  log "関数一覧 (ARM 経由。デプロイ後に fetch / ping が出れば同期済み)"
  az functionapp function list -g "$RG" -n "$APP" --query '[].name' -o tsv || true

  log "デプロイ状態 (デプロイセンターが表示する元データ)"
  az rest --method get --url "https://management.azure.com${APP_ID}/deploymentStatus?api-version=2024-04-01" \
    --query 'value[].{id:name, status:properties.status, errors:properties.errors, steps:properties.deploymentLogs}' -o json 2>&1 | head -c 6000 || true

  log "関数ログ (FunctionAppLogs 直近 30 分の Warning 以上 + fetch の結果)"
  az monitor log-analytics query -w "$LAW" -o table --analytics-query "
    FunctionAppLogs
    | where TimeGenerated > ago(30m)
    | where Level in ('Warning','Error') or Message has 'fetch done'
    | project TimeGenerated, Level, Category, FunctionName, Message=substring(Message, 0, 200)
    | order by TimeGenerated desc | take 30" || true
}

check() {
  local scm host
  scm=$(scm_host)
  host=$(out .function_default_hostname.value)
  log "VM からの疎通 (host=$host scm=$scm)"
  rc "$(cat <<EOS
az login --identity -o none
echo '--- 名前解決 (10.50.2.x = PE ならOK)'
for h in $host $scm $ST.blob.core.windows.net $ST.queue.core.windows.net; do
  printf '%-60s %s\n' \$h "\$(dig +short \$h | tail -1)"
done
echo '--- GET /api/ping'
curl -sS -m 30 -w '\nhttp=%{http_code} time=%{time_total}s\n' https://$host/api/ping
echo '--- output コンテナー (新しい順 5 件)'
az storage blob list --auth-mode login --account-name $ST -c $OUT_C \
  --query 'sort_by([], &properties.lastModified)[-5:].{name:name,modified:properties.lastModified}' -o table
latest=\$(az storage blob list --auth-mode login --account-name $ST -c $OUT_C --query 'sort_by([], &properties.lastModified)[-1].name' -o tsv)
[ -n "\$latest" ] && az storage blob download --auth-mode login --account-name $ST -c $OUT_C -n "\$latest" -f /tmp/latest.json -o none && head -c 600 /tmp/latest.json && echo
echo '--- app-package コンテナー'
az storage blob list --auth-mode login --account-name $ST -c $PKG_C --query '[].{name:name,size:properties.contentLength,modified:properties.lastModified}' -o table
EOS
)"
}

fwlog() {
  local min=${1:-60}
  log "Firewall 拒否ログ (直近 ${min} 分)"
  az monitor log-analytics query -w "$LAW" -o table --analytics-query "
    union AZFWApplicationRule, AZFWNetworkRule
    | where TimeGenerated > ago(${min}m) and Action == 'Deny'
    | summarize hits=count(), lastSeen=max(TimeGenerated) by SourceIp, Target=coalesce(Fqdn, DestinationIp), DestinationPort, Protocol
    | order by hits desc | take 50" || true
}

case_run() {
  local label=${1:-$PATTERN}
  mkdir -p out
  local f="out/$(date +%Y%m%d-%H%M%S)_${label}.log"
  {
    build "$label"
    onedeploy
    log "3 分待機 (再起動 / トリガー同期待ち)"; sleep 180
    status
    check
    fwlog 30
  } 2>&1 | tee "$f"
  echo "記録: $f"
}

step=$1; shift
case $step in
  case) case_run "$@" ;;
  *) "$step" "$@" ;;
esac
