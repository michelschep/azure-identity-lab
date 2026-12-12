#!/usr/bin/env bash
# One time setup, by a person with enough rights. It makes the "Deploy to Azure" button work.
#
# It creates an app registration for GitHub Actions ("invoicehub-deployer") that signs in WITHOUT a secret:
# GitHub proves who it is with a short lived token (workload identity federation, OIDC).
#
# You need: Azure CLI logged in (az login) as someone who may
#   - create app registrations and grant admin consent for Graph permissions (e.g. Privileged Role Administrator)
#   - assign Azure roles on the subscription (Owner or User Access Administrator)
# and the GitHub CLI logged in (gh auth login), to store three repository variables.
#
# Usage: ./scripts/bootstrap.sh [owner/repo]
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="${1:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
RG="${RESOURCE_GROUP:-rg-invoicehub}"
LOCATION="${AZURE_LOCATION:-westeurope}"
APP_NAME="invoicehub-deployer"
GRAPH="00000003-0000-0000-c000-000000000000" # Microsoft Graph

SUB=$(az account show --query id -o tsv)
TENANT=$(az account show --query tenantId -o tsv)
echo "Tenant $TENANT, subscription $SUB, repository $REPO"

echo "== App registration $APP_NAME"
APP_ID=$(az ad app list --display-name "$APP_NAME" --query "[0].appId" -o tsv)
if [ -z "$APP_ID" ]; then
  APP_ID=$(az ad app create --display-name "$APP_NAME" --query appId -o tsv)
fi
SP_ID=$(az ad sp list --filter "appId eq '$APP_ID'" --query "[0].id" -o tsv)
if [ -z "$SP_ID" ]; then
  SP_ID=$(az ad sp create --id "$APP_ID" --query id -o tsv)
fi

echo "== Federated credential: only the main branch of $REPO may sign in"
if [ -z "$(az ad app federated-credential list --id "$APP_ID" --query "[?name=='github-main'].name" -o tsv)" ]; then
  az ad app federated-credential create --id "$APP_ID" --parameters "{
    \"name\": \"github-main\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"repo:${REPO}:ref:refs/heads/main\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }" -o none
fi

echo "== Resource group $RG, and Azure roles on it (not on the whole subscription)"
az group show -n "$RG" -o none 2>/dev/null || az group create -n "$RG" -l "$LOCATION" -o none
SCOPE="/subscriptions/$SUB/resourceGroups/$RG"
for ROLE in "Contributor" "Role Based Access Control Administrator"; do
  az role assignment create --assignee-object-id "$SP_ID" --assignee-principal-type ServicePrincipal \
    --role "$ROLE" --scope "$SCOPE" -o none 2>/dev/null || echo "   $ROLE: already assigned or not allowed (check)"
done

echo "== Microsoft Graph permissions for the deployer (these create the app registrations)"
for PERM in Application.ReadWrite.All AppRoleAssignment.ReadWrite.All DelegatedPermissionGrant.ReadWrite.All; do
  ROLE_ID=$(az ad sp show --id "$GRAPH" --query "appRoles[?value=='$PERM' && contains(allowedMemberTypes, 'Application')].id | [0]" -o tsv)
  az ad app permission add --id "$APP_ID" --api "$GRAPH" --api-permissions "$ROLE_ID=Role" -o none
done
sleep 20
n=0
until az ad app permission admin-consent --id "$APP_ID" -o none 2>/dev/null; do
  n=$((n + 1)); [ "$n" -ge 6 ] && { echo "Admin consent failed. Grant it in the portal: Entra ID > App registrations > $APP_NAME > API permissions." >&2; exit 1; }
  echo "   waiting for replication (attempt $n)"; sleep 15
done

echo "== GitHub repository variables (no secrets: nothing secret is stored)"
gh variable set AZURE_CLIENT_ID --repo "$REPO" --body "$APP_ID"
gh variable set AZURE_TENANT_ID --repo "$REPO" --body "$TENANT"
gh variable set AZURE_SUBSCRIPTION_ID --repo "$REPO" --body "$SUB"

cat <<EOF

Done. Now: GitHub > $REPO > Actions > "Deploy to Azure" > Run workflow.
EOF
