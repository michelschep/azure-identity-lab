#!/usr/bin/env bash
# Deploys everything: Entra objects, Azure resources, and the steps Bicep cannot do.
# Used by the "Deploy to Azure" workflow and by you on your own computer.
#
# Local use:   az login   (then)   ./scripts/deploy.sh
# Settings (environment variables, all optional):
#   AZURE_LOCATION=westeurope  RESOURCE_GROUP=rg-invoicehub  NAME_PREFIX=invoicehub
#   ANNA_OBJECT_ID=<object id of a real user>   DEPLOY_DAEMON=false   ENABLE_OBO=true
#   DOTNET_VERSION=11.0
set -euo pipefail

cd "$(dirname "$0")/.."

LOCATION="${AZURE_LOCATION:-westeurope}"
RG="${RESOURCE_GROUP:-rg-invoicehub}"
PREFIX="${NAME_PREFIX:-invoicehub}"
ANNA="${ANNA_OBJECT_ID:-}"
DAEMON="${DEPLOY_DAEMON:-false}"
OBO="${ENABLE_OBO:-true}"
DOTNET="${DOTNET_VERSION:-11.0}"

if ! [[ "$PREFIX" =~ ^[a-z0-9]{3,10}$ ]]; then
  echo "NAME_PREFIX must be 3 to 10 lower case letters or digits (it is part of storage account names)." >&2
  exit 1
fi

step() { printf '\n== %s\n' "$*"; }

# Retry a command: new role assignments need a minute before they work on the data plane.
retry() {
  local n=0
  until "$@"; do
    n=$((n + 1))
    if [ "$n" -ge 12 ]; then return 1; fi
    echo "   not yet, waiting 15 s (attempt $n of 12)"
    sleep 15
  done
}

step "Who deploys"
UTYPE=$(az account show --query user.type -o tsv)
UNAME=$(az account show --query user.name -o tsv)
SUB=$(az account show --query id -o tsv)
if [ "$UTYPE" = "servicePrincipal" ]; then
  DEPLOYER=$(az ad sp show --id "$UNAME" --query id -o tsv)
  DEPLOYER_TYPE=ServicePrincipal
else
  DEPLOYER=$(az ad signed-in-user show --query id -o tsv)
  DEPLOYER_TYPE=User
fi
echo "   $DEPLOYER_TYPE $UNAME on subscription $SUB"

step "Resource group $RG ($LOCATION)"
az group show -n "$RG" -o none 2>/dev/null || az group create -n "$RG" -l "$LOCATION" -o none

step "Deploy infra/main.bicep (Entra ID + Azure)"
az deployment group create \
  --resource-group "$RG" \
  --name main \
  --template-file infra/main.bicep \
  --parameters \
    namePrefix="$PREFIX" \
    annaObjectId="$ANNA" \
    deployerPrincipalId="$DEPLOYER" \
    deployerPrincipalType="$DEPLOYER_TYPE" \
    deployDaemon="$DAEMON" \
    enableObo="$OBO" \
    dotnetVersion="$DOTNET" \
  --only-show-errors -o none

out() { az deployment group show -g "$RG" -n main --query "properties.outputs.$1.value" -o tsv; }
API_CLIENT=$(out apiClientId)
APPROVALS_CLIENT=$(out approvalsClientId)
WEB_CLIENT=$(out webClientId)
DAEMON_CLIENT=$(out daemonClientId)
API_NAME=$(out apiName)
API_HOST=$(out apiHost)
WORKER_NAME=$(out workerName)
KV=$(out vaultName)
TENANT=$(out tenantId)

step "App ID URIs (a resource cannot read its own appId while it is created)"
az ad app update --id "$API_CLIENT" --identifier-uris "api://$API_CLIENT"
az ad app update --id "$APPROVALS_CLIENT" --identifier-uris "api://$APPROVALS_CLIENT"

step "Secrets in Key Vault $KV"
echo "   waiting for access to the vault"
retry az keyvault secret list --vault-name "$KV" --maxresults 1 -o none --only-show-errors

secret_exists() {
  az keyvault secret show --vault-name "$KV" --name "$1" --query id -o tsv --only-show-errors >/dev/null 2>&1
}

put_secret() { # name value
  local f
  f=$(mktemp)
  (umask 077; printf '%s' "$2" > "$f")
  az keyvault secret set --vault-name "$KV" --name "$1" --file "$f" --only-show-errors -o none
  rm -f "$f"
}

# Only create a secret when it is missing, so a redeploy does not rotate it every time.
if ! secret_exists pdf-signing-key; then
  echo "   pdf-signing-key: creating a random value"
  put_secret pdf-signing-key "$(openssl rand -base64 32)"
else
  echo "   pdf-signing-key: exists, left alone"
fi

if [ "$OBO" = "true" ]; then
  if ! secret_exists obo-client-secret; then
    echo "   obo-client-secret: new client secret on app registration B"
    put_secret obo-client-secret "$(az ad app credential reset --id "$API_CLIENT" --append --display-name obo --years 1 --query password -o tsv --only-show-errors)"
  else
    echo "   obo-client-secret: exists, left alone"
  fi
fi

if [ "$DAEMON" = "true" ] && [ -n "$DAEMON_CLIENT" ]; then
  if ! secret_exists daemon-secret; then
    echo "   daemon-secret: new client secret on the daemon app"
    put_secret daemon-secret "$(az ad app credential reset --id "$DAEMON_CLIENT" --append --display-name nightly --years 1 --query password -o tsv --only-show-errors)"
  else
    echo "   daemon-secret: exists, left alone"
  fi
fi

if [ "$OBO" = "true" ]; then
  step "Restart the API so the Key Vault reference is picked up"
  az webapp restart -g "$RG" -n "$API_NAME" -o none
fi

step "Done"
cat <<EOF
Tenant                 $TENANT
API (app reg B)        client ID $API_CLIENT   App ID URI api://$API_CLIENT
Web client (app reg A) client ID $WEB_CLIENT
Approvals API (D)      client ID $APPROVALS_CLIENT
API app                https://$API_HOST   (no code deployed yet: it answers with the default page)
Worker                 $WORKER_NAME
Key Vault              $KV
EOF
