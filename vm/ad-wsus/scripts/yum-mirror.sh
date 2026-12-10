#!/bin/bash
# ============================================================================
# Yum サーバ (yum01 / yum02): RHUI のリポジトリをミラーして httpd で配信する
#   - EUS の RHUI クライアント (rhui-azure-rhelN-eus) が入っていて、ミラー対象が非 EUS のリポジトリなら
#     非 EUS (rhui-azure-rhelN) に切り替える (RHEL 8.8 イメージは EUS だが 8.8 EUS は終了しており 404)。
#     /etc/dnf/vars/releasever (例 8.8) は残すので、このサーバ自身も 8.8 固定のリポジトリを参照する
#   - データディスク (LUN0) を /var/www/html/mirror にマウント
#   - dnf reposync で RHUI から最新版のみ (--newest-only) + メタデータごと取得
#     (Yum サーバ自身の PAYG 証明書で RHUI にアクセスする。メンバは RHUI に触れない)
#   - 同期は Run Command の時間制限 (90 分) を避けるため systemd-run で裏で回す
#     状況は scripts/mirror-status.sh で見る。定期実行 (timer) は設定しない
# 引数: $1=ミラーするリポジトリ ID (カンマ区切り)
#       $2=releasever (例 10.2 / 8.8)。'10' のようにメジャー版だけだと RHUI は最新マイナー版
#          (例: 10.3) を返すため、メンバのマイナー版を固定するならマイナー版まで指定する
# ============================================================================
set -euo pipefail
REPOS="${1:?repo ids required}"
RELEASEVER="${2:?releasever required}"
MIRROR=/var/www/html/mirror

timedatectl set-timezone Asia/Tokyo

# --- RHUI クライアント (EUS -> 非 EUS) ----------------------------------------
major=$(. /etc/os-release; echo "${VERSION_ID%%.*}")
eus_pkg=$(rpm -qa "rhui-azure-rhel${major}-eus" | head -n1)
if [ -n "$eus_pkg" ] && ! grep -q -- '-eus-' <<<"$REPOS"; then
  cfg=/root/rhui-microsoft-azure-rhel${major}.config
  curl -fsS -o "$cfg" "https://rhelimage.blob.core.windows.net/repositories/rhui-microsoft-azure-rhel${major}.config"
  dnf -y -q --disablerepo='*' remove "rhui-azure-rhel${major}-eus"
  dnf -y -q --config "$cfg" install "rhui-azure-rhel${major}"
  echo "rhui: $eus_pkg -> $(rpm -q "rhui-azure-rhel${major}")"
fi

# --- データディスク -----------------------------------------------------------
if ! mountpoint -q "$MIRROR"; then
  dev=""
  for p in /dev/disk/azure/data/by-lun/0 /dev/disk/azure/scsi1/lun0; do
    [ -e "$p" ] && dev=$(readlink -f "$p") && break
  done
  if [ -z "$dev" ]; then
    # フォールバック: パーティションもマウントも無いディスク (OS / リソースディスク以外)
    dev=$(lsblk -dpno NAME,TYPE | awk '$2=="disk"{print $1}' | while read -r d; do
      [ -z "$(lsblk -no MOUNTPOINT "$d" | tr -d '[:space:]')" ] && [ "$(lsblk -no NAME "$d" | wc -l)" -eq 1 ] && echo "$d"
    done | head -n1)
  fi
  [ -n "$dev" ] || { echo "data disk not found"; exit 1; }
  blkid "$dev" >/dev/null 2>&1 || mkfs.xfs -q -L mirror "$dev"
  mkdir -p "$MIRROR"
  uuid=$(blkid -s UUID -o value "$dev")
  grep -q "$uuid" /etc/fstab || echo "UUID=$uuid $MIRROR xfs defaults,nofail 0 2" >>/etc/fstab
  systemctl daemon-reload
  mount "$MIRROR"
fi

# --- httpd --------------------------------------------------------------------
rpm -q httpd >/dev/null 2>&1 || dnf -y -q install httpd
rpm -q dnf-plugins-core >/dev/null 2>&1 || dnf -y -q install dnf-plugins-core
cat >/etc/httpd/conf.d/mirror.conf <<'EOF'
# managed by ad-wsus/scripts/yum-mirror.sh
<Directory "/var/www/html/mirror">
    Options +Indexes +FollowSymLinks
    Require ip 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.1 ::1
</Directory>
# 手順書 (update-commands/yum.md) 用の非公開作業領域。公開領域と同じファイルシステム上に置き mv で入れ替える
<Directory "/var/www/html/mirror/.work">
    Require all denied
</Directory>
EOF
mkdir -p "$MIRROR/.work/stage" "$MIRROR/.work/old" "$MIRROR/.work/failed"
restorecon -R "$MIRROR"
systemctl enable -q --now httpd
systemctl reload httpd
if systemctl is-active -q firewalld; then
  firewall-cmd -q --permanent --add-service=http
  firewall-cmd -q --reload
fi

# --- 同期スクリプト -----------------------------------------------------------
echo "$REPOS" | tr ',' '\n' >/etc/mirror-repos.conf
echo "$RELEASEVER" >/etc/mirror-releasever
cat >/usr/local/sbin/mirror-sync.sh <<'EOF'
#!/bin/bash
# managed by ad-wsus/scripts/yum-mirror.sh : RHUI -> /var/www/html/mirror/<repoid>
set -uo pipefail
MIRROR=/var/www/html/mirror
RELEASEVER=$(cat /etc/mirror-releasever)
# 手順書 (update-commands/yum.md) で全件取得・公開した後に --newest-only --delete で同期すると旧版を消してしまう。
# 手順書で公開した形跡 (.work/old に退避済みの世代) があれば止める。承知のうえで実行する場合は MIRROR_SYNC_FORCE=1
if [ -n "$(ls -A "$MIRROR/.work/old" 2>/dev/null)" ] && [ "${MIRROR_SYNC_FORCE:-0}" != 1 ]; then
  echo "=== $(date '+%F %T') refused: mirror is managed by update-commands/yum.md (.work/old has generations). set MIRROR_SYNC_FORCE=1 to override"
  echo "=== $(date '+%F %T') finished rc=2"
  exit 2
fi
rc=0
while read -r repo; do
  [ -n "$repo" ] || continue
  echo "=== $(date '+%F %T') sync $repo (releasever=$RELEASEVER)"
  dnf -y reposync --releasever="$RELEASEVER" --repoid="$repo" -p "$MIRROR" --newest-only --download-metadata \
      --delete --remote-time || rc=1
done </etc/mirror-repos.conf
restorecon -R "$MIRROR"
echo "=== $(date '+%F %T') finished rc=$rc"
exit $rc
EOF
chmod 755 /usr/local/sbin/mirror-sync.sh

if systemctl is-active -q mirror-sync; then
  echo "mirror-sync already running"
else
  systemctl reset-failed mirror-sync 2>/dev/null || true
  systemd-run --unit=mirror-sync --description="RHUI mirror sync" \
    -p StandardOutput=append:/var/log/mirror-sync.log -p StandardError=append:/var/log/mirror-sync.log \
    /usr/local/sbin/mirror-sync.sh >/dev/null
  echo "mirror-sync started"
fi

echo "repos: $(paste -sd' ' /etc/mirror-repos.conf) releasever: $RELEASEVER"
df -h "$MIRROR" | tail -n1
echo READY
