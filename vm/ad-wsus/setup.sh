#!/usr/bin/env bash
# ============================================================================
# terraform apply 後の OS 構成を Run Command (az vm run-command invoke) で流し込む
#
#   ./setup.sh all        # 下の proxy -> mirror -> rhel -> dc -> join -> wsus -> clients を順に実行
#   ./setup.sh <step>     # 個別に実行 / やり直し (各スクリプトは再実行しても壊れない)
#
# Yum サーバ (yum_servers) ごとのミラー対象 / releasever、RHEL メンバが参照する Yum サーバ (rhel_members.*.yum) は
# terraform.tfvars で決める (terraform output から読む)
#
# steps:
#   proxy    yum01   : Squid (WSUS 専用、許可リスト方式のフォワードプロキシ)
#   mirror   Yum     : RHUI のミラー (reposync + httpd) を作成し同期完了まで待つ (初回 20〜60 分)
#                      引数で対象を限定可 (例: ./setup.sh mirror yum02)
#   rhel     RHEL    : dnf の参照先を各メンバの Yum サーバのミラーに切り替え (RHUI は無効化)。
#                      停止中の VM は飛ばす。引数で対象を限定可
#   dc       dc01    : AD DS フォレスト作成 -> 再起動待ち -> DNS フォワーダー + WSUS GPO
#   join     wsus01 / win2201 : ドメイン参加 -> 再起動待ち
#   wsus     wsus01  : WSUS 役割 (WID) + 初期設定 -> カテゴリ同期 -> 製品/分類設定 -> 本同期開始
#   clients  Windows : GPO 反映 + WSUS への更新検索 (WSUS にクライアント登録される)
#   --- 以下は all に含まない ---
#   mirrorsync Yum   : ミラーを手動で再同期 (定期同期はしない)。引数で対象を限定可
#   mirrorstatus Yum : ミラー同期の状況。引数で対象を限定可
#   status   wsus01  : 同期 / クライアント / 承認状況
#   sync     wsus01  : 手動同期 (製品/分類の再設定込み)
#   approve  wsus01  : クライアントが必要とする Security 更新を承認 (引数で分類変更可)
#   install  Windows : 承認済み更新をインストール (再起動はしない) 引数で対象を限定可
#   check    全台    : 直接インターネット遮断 / WSUS 検索 / dnf check-update の確認
#   squidlog yum01   : Squid の access.log 末尾
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")"

usage() { sed -n '2,/^set -euo/p' "$0" | grep '^#' | grep -v '^# ====' | sed 's/^# \{0,1\}//'; exit 1; }
[[ ${1:-} =~ ^(all|proxy|mirror|mirrorsync|mirrorstatus|rhel|dc|join|wsus|sync|clients|status|approve|install|check|squidlog)$ ]] || usage
command -v jq >/dev/null || { echo "jq が必要です" >&2; exit 1; }

TF=$(terraform output -json)
out() { jq -r "$1" <<<"$TF"; }

RG=$(out .resource_group_name.value)
DOMAIN=$(out .domain_name.value)
ADMIN_USER=$(out .admin_username.value)
ADMIN_PW=$(out .admin_password.value)
VNET_CIDR=$(out .vnet_cidr.value)
SQUID_PORT=$(out .squid_port.value)

vm_of() { out ".windows_vms.value[\"$1\"].vm_name // .linux_vms.value[\"$1\"].vm_name"; }
ip_of() { out ".windows_vms.value[\"$1\"].ip // .linux_vms.value[\"$1\"].ip"; }

DC_IP=$(ip_of dc01)
YUM_IP=$(ip_of yum01)   # Squid は yum01 だけ
PROXY_URL="http://${YUM_IP}:${SQUID_PORT}"
WSUS_URL="http://wsus01.${DOMAIN}:8530"
mapfile -t RHEL_HOSTS < <(out '.rhel_members.value | keys[]')
mapfile -t YUM_HOSTS < <(out '.yum_servers.value | keys[]')

# Yum サーバごとのミラー設定 / メンバが参照する Yum サーバ
mirror_repos_of() { out ".yum_servers.value[\"$1\"].mirror_repos | join(\",\")"; }
releasever_of() { out ".yum_servers.value[\"$1\"].releasever"; }
mirror_url_of() { echo "http://$(ip_of "$1")/mirror"; }
yum_of() { out ".rhel_members.value[\"$1\"]"; }
WIN_MEMBERS=(wsus01 win2201)
WIN_ALL=(dc01 wsus01 win2201)

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

# run <host> <script> [params...]  ->  Run Command の stdout/stderr を表示
run() {
  local host=$1 script=$2; shift 2
  local cid=RunShellScript
  [[ $script == *.ps1 ]] && cid=RunPowerShellScript
  local args=(az vm run-command invoke -g "$RG" -n "$(vm_of "$host")" --command-id "$cid"
    --scripts @"scripts/$script" --query 'value[].message' -o tsv)
  (($#)) && args+=(--parameters "$@")
  "${args[@]}"
}

# expect <pattern> <host> <script> [params...]  ->  run して出力に pattern (ERE) が無ければ失敗
expect() {
  local pat=$1 out; shift
  out=$(run "$@" 2>&1) || true
  printf '%s\n' "$out"
  grep -qE "$pat" <<<"$out" || { echo "!! [$1] $2: expected /$pat/ not found" >&2; return 1; }
}

# 割り当て解除 (停止) 中の VM は Run Command できないので飛ばす
is_running() {
  [[ $(az vm get-instance-view -g "$RG" -n "$(vm_of "$1")" \
    --query "instanceView.statuses[?starts_with(code,'PowerState/')].code | [0]" -o tsv) == PowerState/running ]]
}

# wait_ready <host> <script> [params...]  ->  出力に READY が出るまで 30 秒間隔で再試行 (既定 最大 30 分 = WAIT_TRIES=60)
wait_ready() {
  local host=$1 i out
  for i in $(seq 1 "${WAIT_TRIES:-60}"); do
    out=$(run "$@" 2>&1) || true
    if grep -q '^READY' <<<"$out"; then grep '^READY' <<<"$out"; return 0; fi
    echo "  [$host] waiting ($i): $(grep -m1 -E 'NOT_READY|ERROR|Conflict' <<<"$out" | cut -c1-150)"
    sleep 30
  done
  echo "[$host] timed out" >&2
  return 1
}

step_proxy() {
  log "yum01: Squid ($PROXY_URL)"
  expect '^READY' yum01 yum-proxy.sh "$VNET_CIDR" "$SQUID_PORT"
}

# 引数で対象を限定 (既定は全 Yum サーバ)。同期は裏で走るので、全台で開始してからまとめて待つ
step_mirror() {
  local h hosts=("$@")
  ((${#hosts[@]})) || hosts=("${YUM_HOSTS[@]}")
  for h in "${hosts[@]}"; do
    log "$h: mirror ($(mirror_repos_of "$h"), releasever=$(releasever_of "$h")) -> $(mirror_url_of "$h")"
    expect '^READY' "$h" yum-mirror.sh "$(mirror_repos_of "$h")" "$(releasever_of "$h")"
  done
  step_mirrorwait "${hosts[@]}"
}

step_mirrorsync() { step_mirror "$@"; }

step_mirrorwait() {
  local h
  for h in "$@"; do
    log "$h: waiting for mirror sync (最大 90 分)"
    WAIT_TRIES=180 wait_ready "$h" mirror-status.sh
    run "$h" mirror-status.sh | grep -E '^  '
  done
}

step_mirrorstatus() {
  local h hosts=("$@")
  ((${#hosts[@]})) || hosts=("${YUM_HOSTS[@]}")
  for h in "${hosts[@]}"; do log "$h: mirror status"; run "$h" mirror-status.sh; done
}

step_rhel() {
  local h y hosts=("$@")
  ((${#hosts[@]})) || hosts=("${RHEL_HOSTS[@]}")
  for h in "${hosts[@]}"; do
    if ! is_running "$h"; then log "$h: skipped (not running)"; continue; fi
    y=$(yum_of "$h")
    log "$h: dnf -> $y mirror $(mirror_url_of "$y")"
    # 1 台失敗しても他は続ける
    expect '^READY' "$h" rhel-client.sh "$(mirror_url_of "$y")" "$(mirror_repos_of "$y")" "$y" ||
      echo "!! $h: dnf makecache failed (see above)" >&2
  done
}

step_dc() {
  log "dc01: AD DS forest ($DOMAIN)"
  local i o
  for i in 1 2 3; do
    o=$(run dc01 dc-promote.ps1 "DomainName=$DOMAIN" "NetbiosName=$(out .domain_netbios_name.value)" \
      "SafeModePassword=$ADMIN_PW" 2>&1) || true
    printf '%s\n' "$o"
    grep -qE '^(PROMOTED_REBOOTING|ALREADY_DC)' <<<"$o" && break
    if grep -q '^NEEDS_REBOOT' <<<"$o"; then
      log "dc01: rebooting before promotion (retry $i)"; sleep 120; continue
    fi
    echo "!! dc01: promotion failed" >&2; return 1
  done
  grep -qE '^(PROMOTED_REBOOTING|ALREADY_DC)' <<<"$o" || { echo "!! dc01: promotion not done" >&2; return 1; }
  log "dc01: waiting for AD DS after reboot"
  sleep 60
  wait_ready dc01 dc-check.ps1
  log "dc01: DNS forwarder + WSUS GPO"
  expect '^DONE' dc01 dc-post.ps1 "WsusUrl=$WSUS_URL"
}

step_join() {
  local h
  for h in "${WIN_MEMBERS[@]}"; do
    log "$h: join $DOMAIN"
    expect '^(JOINED_REBOOTING|ALREADY_JOINED)' "$h" win-join.ps1 "DomainName=$DOMAIN" "DcIp=$DC_IP" "JoinUser=$ADMIN_USER" "JoinPassword=$ADMIN_PW"
  done
  sleep 60
  for h in "${WIN_MEMBERS[@]}"; do
    log "$h: waiting for reboot"
    wait_ready "$h" win-check-domain.ps1 "DomainName=$DOMAIN"
  done
}

step_wsus() {
  log "wsus01: install WSUS (WID) / proxy $YUM_IP:$SQUID_PORT"
  expect '^DONE' wsus01 wsus-install.ps1 "ProxyHost=$YUM_IP" "ProxyPort=$SQUID_PORT"
  step_sync
}

step_sync() {
  log "wsus01: products / classifications + synchronize (カテゴリ同期は数分〜20 分)"
  expect '^SYNC_STARTED' wsus01 wsus-sync.ps1
}

step_clients() {
  local h
  for h in "${WIN_ALL[@]}"; do
    log "$h: gpupdate + search updates on WSUS"
    run "$h" win-wu-check.ps1
  done
}

step_status() { log "wsus01: status"; run wsus01 wsus-status.ps1; }

step_approve() {
  log "wsus01: approve needed updates (${1:-Security})"
  run wsus01 wsus-approve.ps1 "Classification=${1:-Security}"
}

step_install() {
  local h hosts=("$@")
  ((${#hosts[@]})) || hosts=("${WIN_ALL[@]}")
  for h in "${hosts[@]}"; do
    log "$h: install approved updates"
    run "$h" win-install-updates.ps1
  done
}

step_check() {
  local h
  for h in "${WIN_ALL[@]}"; do log "$h"; run "$h" win-wu-check.ps1; done
  for h in "${RHEL_HOSTS[@]}"; do
    if ! is_running "$h"; then log "$h: skipped (not running)"; continue; fi
    log "$h"; run "$h" rhel-check.sh
  done
  step_mirrorstatus
  step_squidlog
}

step_squidlog() {
  log "yum01: squid access.log (tail)"
  az vm run-command invoke -g "$RG" -n "$(vm_of yum01)" --command-id RunShellScript \
    --scripts "tail -n 40 /var/log/squid/access.log" --query 'value[].message' -o tsv
}

step=${1:-}
shift || true
case $step in
  all)
    step_proxy; step_mirror; step_rhel; step_dc; step_join; step_wsus; step_clients
    log "done. 同期完了後に ./setup.sh status -> approve -> clients / install で配信を確認" ;;
  *)
    "step_$step" "$@" ;;
esac
