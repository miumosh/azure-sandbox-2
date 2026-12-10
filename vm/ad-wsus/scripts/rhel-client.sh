#!/bin/bash
# ============================================================================
# RHEL メンバ: dnf の参照先を RHUI から Yum サーバ (yum01 / yum02) のミラーに切り替える
#   - イメージ既定の RHUI リポジトリ (rh-cloud*.repo) は無効化 (ファイルは残す)
#   - /etc/yum.repos.d/local-mirror.repo に http://<Yum サーバ>/mirror/<repoid>/ を定義
#   - 以前のプロキシ設定 (dnf.conf の proxy=) は削除
# 引数: $1=ミラーのベース URL (例 http://10.40.2.4/mirror)  $2=リポジトリ ID (カンマ区切り)
#       $3=Yum サーバ名 (repo 名の表示用。既定 yum01)
# ============================================================================
set -euo pipefail
BASE="${1:?mirror base url required}"
REPOS="${2:?repo ids required}"
YUM="${3:-yum01}"

timedatectl set-timezone Asia/Tokyo

sed -i '/^proxy=/d' /etc/dnf/dnf.conf

for f in /etc/yum.repos.d/rh-cloud*.repo; do
  [ -e "$f" ] && sed -i 's/^enabled\s*=\s*1/enabled=0/' "$f"
done

{
  echo "# managed by ad-wsus/scripts/rhel-client.sh : ${YUM} のミラー"
  for repo in ${REPOS//,/ }; do
    cat <<EOF

[mirror-${repo}]
name=Mirror of ${repo} (${YUM})
baseurl=${BASE}/${repo}/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-redhat-release
EOF
  done
} >/etc/yum.repos.d/local-mirror.repo

echo "--- $(. /etc/os-release; echo "$PRETTY_NAME")"
dnf clean all -q
dnf -q makecache 2>&1 | tail -n 5
dnf -q repolist --enabled
echo READY
