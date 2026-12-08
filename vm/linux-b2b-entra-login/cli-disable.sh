#!/usr/bin/env bash
# Entra ID ログインを CLI で外す (拡張削除 -> MI 削除 -> RBAC 削除)
set -euo pipefail
RG=${RG:-rg-linux-b2b-entra}
VM=${VM:-vm-linux-b2b-entra}

VMID=$(az vm show -g "$RG" -n "$VM" --query id -o tsv)
RGID=$(az group show -g "$RG" --query id -o tsv)

# 1. 拡張削除 (aadsshlogin パッケージがアンインストールされ sshd/nss/pam/sudoers が戻る)
az vm extension delete -g "$RG" --vm-name "$VM" -n AADSSHLoginForLinux

# 2. system-assigned MI 削除
az vm identity remove -g "$RG" -n "$VM" --identities '[system]' -o none

# 3. ログイン用ロール + Reader を削除 (VM スコープ / RG スコープに直接付いているもの)
az role assignment list --scope "$VMID" \
  --query "[?roleDefinitionName=='Virtual Machine Administrator Login' || roleDefinitionName=='Virtual Machine User Login'].id" -o tsv |
  xargs -r az role assignment delete --ids
az role assignment list --scope "$RGID" \
  --query "[?roleDefinitionName=='Reader' && scope=='$RGID'].id" -o tsv |
  xargs -r az role assignment delete --ids
