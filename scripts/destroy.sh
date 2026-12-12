#!/usr/bin/env bash
# Removes what deploy.sh created. The resource group stays, so the deployer keeps its roles on it.
#   - all Azure resources in the group (a complete-mode deployment of an empty template)
#   - the app registrations in Entra ID (a resource group does not hold them)
#   - the soft deleted Key Vault, so the name can be used again
set -euo pipefail
cd "$(dirname "$0")/.."

RG="${RESOURCE_GROUP:-rg-invoicehub}"
PREFIX="${NAME_PREFIX:-invoicehub}"

echo "== Key Vault name (to purge it afterwards)"
KV=$(az keyvault list -g "$RG" --query "[0].name" -o tsv 2>/dev/null || true)
LOC=$(az group show -n "$RG" --query location -o tsv 2>/dev/null || true)

echo "== Delete all resources in $RG"
az deployment group create -g "$RG" -n empty --mode Complete --template-file infra/empty.json --only-show-errors -o none

if [ -n "$KV" ]; then
  echo "== Purge Key Vault $KV"
  az keyvault purge --name "$KV" --location "$LOC" -o none 2>/dev/null \
    || echo "   Could not purge (needs a subscription level right). If you redeploy within 7 days, purge it as an admin or use another NAME_PREFIX."
fi

echo "== Delete app registrations from Entra ID"
for NAME in "InvoiceHub API" "InvoiceHub Web" "Approvals API" "InvoiceHub Daemon"; do
  for ID in $(az ad app list --display-name "$NAME" --query "[].id" -o tsv); do
    echo "   $NAME ($ID)"
    az ad app delete --id "$ID"
  done
done
echo "Done. (Prefix used: $PREFIX)"
