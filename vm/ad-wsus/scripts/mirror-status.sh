#!/bin/bash
# Yum サーバ (yum01 / yum02): ミラー同期の状況。同期が終わり、全リポジトリにメタデータがあれば READY
set -uo pipefail
MIRROR=/var/www/html/mirror
state=$(systemctl is-active mirror-sync 2>/dev/null || true)
echo "mirror-sync: ${state:-inactive}"
ok=1
while read -r repo; do
  [ -n "$repo" ] || continue
  if [ -f "$MIRROR/$repo/repodata/repomd.xml" ]; then
    printf '  %-40s %6s  %s rpms\n' "$repo" "$(du -sh "$MIRROR/$repo" | cut -f1)" \
      "$(find "$MIRROR/$repo" -name '*.rpm' | wc -l)"
  else
    printf '  %-40s (no metadata yet)\n' "$repo"; ok=0
  fi
done </etc/mirror-repos.conf
tail -n 3 /var/log/mirror-sync.log 2>/dev/null | sed 's/^/  log: /'
if [ "$state" != "active" ] && [ $ok -eq 1 ] && tail -n1 /var/log/mirror-sync.log | grep -q 'finished rc=0'; then
  echo READY
else
  echo "NOT_READY"
fi
