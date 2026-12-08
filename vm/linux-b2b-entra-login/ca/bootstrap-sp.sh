#!/usr/bin/env bash
# CA ポリシーを Terraform (azuread) で作るための専用アプリを作成する
#   az CLI の委任トークンには Policy.ReadWrite.ConditionalAccess が無いため。
#   出力: ./.env (ARM_TENANT_ID / ARM_CLIENT_ID / ARM_CLIENT_SECRET, gitignore 済み)
#   検証後は ./cleanup-sp.sh でアプリごと削除する
set -euo pipefail
cd "$(dirname "$0")"
APP_NAME=${APP_NAME:-sp-ca-terraform-linux-b2b-test}
GRAPH_APPID=00000003-0000-0000-c000-000000000000
# Application.Read.All: CA の applications 条件を作成・更新するとき Graph 側で必須 (無いと 403)
PERMS=(Policy.ReadWrite.ConditionalAccess Policy.Read.All Application.Read.All)

TENANT=$(az account show --query tenantId -o tsv)
GRAPH_SP=$(az ad sp show --id $GRAPH_APPID --query id -o tsv)

APP_ID=$(az ad app create --display-name "$APP_NAME" --sign-in-audience AzureADMyOrg --query appId -o tsv)
SP_ID=$(az ad sp create --id "$APP_ID" --query id -o tsv)

for p in "${PERMS[@]}"; do
  ROLE_ID=$(az ad sp show --id $GRAPH_APPID --query "appRoles[?value=='$p'].id | [0]" -o tsv)
  # 管理者の同意 = Graph SP への appRoleAssignment
  az rest --method post --url "https://graph.microsoft.com/v1.0/servicePrincipals/$SP_ID/appRoleAssignments" \
    --body "{\"principalId\":\"$SP_ID\",\"resourceId\":\"$GRAPH_SP\",\"appRoleId\":\"$ROLE_ID\"}" \
    --query "{role:'$p',id:id}" -o tsv
done

SECRET=$(az ad app credential reset --id "$APP_ID" --display-name terraform --years 1 --query password -o tsv 2>/dev/null)
umask 077
cat > .env <<EOT
export ARM_TENANT_ID=$TENANT
export ARM_CLIENT_ID=$APP_ID
export ARM_CLIENT_SECRET='$SECRET'
EOT
echo "created app $APP_NAME ($APP_ID) -> .env"
