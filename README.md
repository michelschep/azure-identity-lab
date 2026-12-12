# Azure identity lab

A small lab to learn how identity works in Azure: app registrations, enterprise apps, managed identities, roles, tokens, OAuth flows, networking.

- **`docs/index.html`**: the interactive dashboard (runtime flows, build order, relationships, network). Open it in a browser, or turn on GitHub Pages for the `/docs` folder.
- **`infra/`**: the same objects as real Bicep files.
- **`scripts/`** and **`.github/workflows/`**: deploy everything with one click.

All values in the dashboard (IDs, names) are fictional. A real deployment creates its own IDs and adds a short suffix to names that must be globally unique.

## What gets deployed

| Where | What |
|---|---|
| Entra ID | App registration **A** (web client), **B** (InvoiceHub API, with scopes and app roles), **D** (Approvals API), their enterprise apps, admin consent A→B and B→D |
| Azure | App Service plan (B1), API app and worker Function app (both with a system-assigned managed identity), storage account for invoices, storage account for the Function host, Key Vault |
| Azure RBAC | API identity: Blob Data Contributor and Key Vault Secrets User. Worker: only roles on its own Function host storage |
| App roles | Worker may call the import endpoint. Anna may approve invoices (only if you give her object ID) |
| Optional | Daemon app with a client secret |
| Secrets | `pdf-signing-key`, `obo-client-secret` (and `daemon-secret`) are created by the script and stored in Key Vault, never in Git |

Not included: the code of the API and the worker (no application is deployed, the API shows the default page), and the VNet, private endpoints, firewall and API Management of the Network tab.

## Deploy with one click

One time (a person with enough rights, on your own computer):

```bash
az login
gh auth login
./scripts/bootstrap.sh
```

This creates an app registration `invoicehub-deployer` that GitHub Actions uses to sign in **without a secret** (OIDC, only for the `main` branch of this repository). It gets Contributor and Role Based Access Control Administrator on the resource group, and three Microsoft Graph permissions to create app registrations. It stores three repository variables (client ID, tenant ID, subscription ID). None of them is secret.

Then: **GitHub > Actions > Deploy to Azure > Run workflow**.

To remove everything again: **Actions > Destroy in Azure** (type `destroy`).

## Deploy from your own computer

```bash
az login
ANNA_OBJECT_ID=<object id of a user in your tenant> ./scripts/deploy.sh
```

Settings are environment variables: `AZURE_LOCATION`, `RESOURCE_GROUP`, `NAME_PREFIX`, `ANNA_OBJECT_ID`, `ENABLE_OBO`, `DEPLOY_DAEMON`, `DOTNET_VERSION`. See the top of `scripts/deploy.sh`.

## What the script does that Bicep cannot

1. Sets the App ID URI (`api://<clientId>`) on B and D. An app cannot read its own `appId` while it is created.
2. Creates client secrets and stores them straight in Key Vault. The Microsoft Graph Bicep extension does not support application passwords. A secret is only created when it is missing, so a redeploy does not rotate it.
3. Restarts the API so that the Key Vault reference is picked up.

## Good to know

- **No what-if for Entra objects.** `what-if` is not supported for Microsoft Graph resources in Bicep, so there is no dry run for the Entra part.
- **Resource groups do not hold Entra objects.** Deleting the group would leave the app registrations behind. `scripts/destroy.sh` removes them separately.
- **Key Vault soft delete.** After destroy the vault name stays reserved for 7 days unless it is purged. The script tries to purge it. If that needs more rights than the deployer has, purge it as an admin or use another `NAME_PREFIX`.
- **.NET 11.** `DOTNET_VERSION` defaults to `11.0`. If App Service does not offer that runtime in your region yet, check `az webapp list-runtimes --os linux` and set another version.
- **Graph extension version.** It is set in `infra/bicepconfig.json`. Check the Microsoft Graph Bicep documentation for the current version.
- **Cost.** A B1 plan costs a few euros per month. Destroy the lab when you are done.
- **Broad permission.** The deployer has `Application.ReadWrite.All`, which can change any app registration in the tenant. For a lab in your own tenant this is fine. For anything real, use a dedicated test tenant or narrow it down.

## Sources

- Microsoft Graph Bicep extension: https://learn.microsoft.com/graph/templates/overview-bicep-templates-for-graph
- Limitations (no secrets, no what-if): https://learn.microsoft.com/graph/templates/limitations
