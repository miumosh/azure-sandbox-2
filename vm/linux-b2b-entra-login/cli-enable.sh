#!/usr/bin/env bash
# 既存 Linux VM に Entra ID ログインを CLI で後付けする
#   ADMIN_OIDS / USER_OIDS: スペース区切りのオブジェクト ID
set -euo pipefail
RG=${RG:-rg-linux-b2b-entra}
VM=${VM:-vm-linux-b2b-entra}
ADMIN_OIDS=${ADMIN_OIDS:-}
USER_OIDS=${USER_OIDS:-}

VMID=$(az vm show -g "$RG" -n "$VM" --query id -o tsv)
RGID=$(az group show -g "$RG" --query id -o tsv)

# 1. system-assigned MI (拡張の前提。無いと exit code 22)
az vm identity assign -g "$RG" -n "$VM" --query systemAssignedIdentity -o tsv

# 2. AADSSHLoginForLinux 拡張
az vm extension set -g "$RG" --vm-name "$VM" \
  --publisher Microsoft.Azure.ActiveDirectory --name AADSSHLoginForLinux \
  --query provisioningState -o tsv

# 3. RBAC (ゲストはドメイン不一致なので --assignee-object-id で指定する)
for oid in $ADMIN_OIDS; do
  az role assignment create --role "Virtual Machine Administrator Login" \
    --assignee-object-id "$oid" --assignee-principal-type User --scope "$VMID" --query id -o tsv
done
for oid in $USER_OIDS; do
  az role assignment create --role "Virtual Machine User Login" \
    --assignee-object-id "$oid" --assignee-principal-type User --scope "$VMID" --query id -o tsv
done
# az ssh vm -n/-g で IP を引くための Reader
for oid in $ADMIN_OIDS $USER_OIDS; do
  az role assignment create --role Reader \
    --assignee-object-id "$oid" --assignee-principal-type User --scope "$RGID" --query id -o tsv
done
