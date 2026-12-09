#!/bin/bash
# ============================================================================
# Yum サーバ (yum01): RHUI のリポジトリをミラーして httpd で配信する
#   - データディスク (LUN0) を /var/www/html/mirror にマウント
#   - dnf reposync で RHUI から最新版のみ (--newest-only) + メタデータごと取得
#     (yum01 自身の PAYG 証明書で RHUI にアクセスする。メンバは RHUI に触れない)
#   - 同期は Run Command の時間制限 (90 分) を避けるため systemd-run で裏で回す
#     状況は scripts/mirror-status.sh で見る。定期実行 (timer) は設定しない
# 引数: $1=ミラーするリポジトリ ID (カンマ区切り)
# ============================================================================
set -euo pipefail
REPOS="${1:?repo ids required}"
MIRROR=/var/www/html/mirror

timedatectl set-timezone Asia/Tokyo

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
    Require ip 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.1
</Directory>
EOF
restorecon -R "$MIRROR"
systemctl enable -q --now httpd
systemctl reload httpd
if systemctl is-active -q firewalld; then
  firewall-cmd -q --permanent --add-service=http
  firewall-cmd -q --reload
fi

# --- 同期スクリプト -----------------------------------------------------------
echo "$REPOS" | tr ',' '\n' >/etc/mirror-repos.conf
cat >/usr/local/sbin/mirror-sync.sh <<'EOF'
#!/bin/bash
# managed by ad-wsus/scripts/yum-mirror.sh : RHUI -> /var/www/html/mirror/<repoid>
set -uo pipefail
MIRROR=/var/www/html/mirror
rc=0
while read -r repo; do
  [ -n "$repo" ] || continue
  echo "=== $(date '+%F %T') sync $repo"
  dnf -y reposync --repoid="$repo" -p "$MIRROR" --newest-only --download-metadata \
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

echo "repos: $(paste -sd' ' /etc/mirror-repos.conf)"
df -h "$MIRROR" | tail -n1
echo READY
