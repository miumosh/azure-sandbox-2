#!/bin/bash
# ============================================================================
# Yum サーバ (yum01): Squid をフォワードプロキシとして構成する (WSUS 専用)
#   - WSUS の Microsoft Update 同期だけを中継する。RHEL メンバは Squid を使わず
#     Yum サーバ (yum01 / yum02) のミラー (httpd) からパッケージを取る (scripts/yum-mirror.sh)
#   - 宛先はドメイン許可リスト方式。送信元は VNet のみ
#   - キャッシュしない (cache deny all): 中継するだけ
# Run Command (RunShellScript) で root 実行される。引数: $1=VNet CIDR  $2=待受ポート
# ============================================================================
set -euo pipefail
VNET_CIDR="${1:?VNet CIDR required}"
PORT="${2:-3128}"

timedatectl set-timezone Asia/Tokyo

rpm -q squid >/dev/null 2>&1 || dnf -y -q install squid

cat >/etc/squid/squid.conf <<EOF
# managed by ad-wsus/scripts/yum-proxy.sh
http_port ${PORT}

acl localnet src ${VNET_CIDR}
acl SSL_ports port 443
acl Safe_ports port 80 443
acl CONNECT method CONNECT

# --- WSUS -> Microsoft Update (WSUS のファイアウォール要件に記載のドメイン) ---
acl wsus_dst dstdomain .update.microsoft.com .windowsupdate.com .windowsupdate.microsoft.com
acl wsus_dst dstdomain .delivery.mp.microsoft.com download.microsoft.com go.microsoft.com
acl wsus_dst dstdomain wustat.windows.com ntservicepack.microsoft.com

http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access allow localnet wsus_dst
http_access deny all

# 中継のみ。ディスクにもメモリにも保持しない
cache deny all

access_log daemon:/var/log/squid/access.log squid
coredump_dir /var/spool/squid
EOF

squid -k parse 2>&1 | grep -iE 'error|fatal' && exit 1 || true

if systemctl is-active -q firewalld; then
  firewall-cmd -q --permanent --add-port="${PORT}/tcp"
  firewall-cmd -q --reload
fi

systemctl enable -q squid
systemctl restart squid

ss -ltnp | grep ":${PORT} " >/dev/null && echo READY
