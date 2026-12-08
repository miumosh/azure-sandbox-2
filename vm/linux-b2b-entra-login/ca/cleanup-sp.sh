#!/usr/bin/env bash
# bootstrap-sp.sh で作ったアプリを削除 (SP・シークレット・同意も消える) し .env を消す
set -euo pipefail
cd "$(dirname "$0")"
APP_NAME=${APP_NAME:-sp-ca-terraform-linux-b2b-test}
for id in $(az ad app list --display-name "$APP_NAME" --query "[].id" -o tsv); do
  az ad app delete --id "$id" && echo "deleted app object $id"
done
rm -f .env
