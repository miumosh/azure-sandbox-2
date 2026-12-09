#!/bin/bash
# RHEL メンバ: 直接インターネット / RHUI に出られないこと、ミラーだけで更新を確認できることを見る
set -uo pipefail
. /etc/os-release
echo "--- ${PRETTY_NAME}"
echo "enabled repos:"
dnf -q repolist --enabled | tail -n +2 | sed 's/^/  /'
grep -h '^baseurl' /etc/yum.repos.d/local-mirror.repo 2>/dev/null | sed 's/^/  /'
grep -q '^proxy=' /etc/dnf/dnf.conf && echo "  dnf proxy: $(grep '^proxy=' /etc/dnf/dnf.conf)" || echo "  dnf proxy: (none)"

# NSG で拒否されている想定 (タイムアウトすれば OK)
if curl -s -m 5 -o /dev/null https://rhui4-1.microsoft.com; then
  echo "direct-internet/RHUI: REACHABLE (想定外)"
else
  echo "direct-internet/RHUI: blocked"
fi

dnf -q check-update --refresh >/tmp/check-update.txt 2>&1
rc=$?
case $rc in
  0)   echo "check-update: up to date" ;;
  100) echo "check-update: $(grep -cE '^[^ ]+\.(x86_64|noarch)' /tmp/check-update.txt) updates available (from mirror)" ;;
  *)   echo "check-update: FAILED (rc=$rc)"; tail -n 10 /tmp/check-update.txt ;;
esac
