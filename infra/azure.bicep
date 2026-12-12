// Azure resources (steps 6 to 11 of the Build tab), at resource group scope.
param location string = resourceGroup().location

@description('Short name used in resource names.')
param namePrefix string = 'invoicehub'

@description('Client ID of app registration B (from entra.bicep).')
param apiClientId string

@description('.NET version for the Linux runtime stacks. Check: az webapp list-runtimes --os linux')
param dotnetVersion string = '11.0'

@description('Put the OBO client secret reference in the API app settings (flow 5).')
param enableObo bool = true

@description('Object ID of the identity that runs the deployment. It gets Key Vault Secrets Officer to store secrets. Leave empty to skip.')
param deployerPrincipalId string = ''

@allowed([ 'User', 'ServicePrincipal' ])
param deployerPrincipalType string = 'ServicePrincipal'

// Resource names must be globally unique for web apps, storage accounts and vaults.
// The suffix is stable for a resource group, so a redeploy updates the same resources.
var suffix = take(uniqueString(resourceGroup().id), 6)
var apiName = 'app-${namePrefix}-api-${suffix}'
var workerName = 'func-${namePrefix}-worker-${suffix}'
var storageName = 'st${namePrefix}${suffix}'
var hostStorageName = 'stf${namePrefix}${suffix}'
var vaultName = 'kv-${namePrefix}-${suffix}'

// Built-in Azure role definition IDs
var blobDataContributor = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'ba92f5b4-2d11-453d-a403-e96b0029c9fe')
var blobDataOwner = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b')
var queueDataContributor = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '974c5e8b-45b9-4653-ba55-5f855dd0fb88')
var tableDataContributor = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
var keyVaultSecretsUser = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')
var keyVaultSecretsOfficer = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b86a8fe4-44ce-4948-aee5-eccb2f155a7e')

// ---- Step 8: storage account for the invoices (no shared key, only Entra ID)
resource st 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageName
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
  }
}

resource blobSvc 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: st
  name: 'default'
}

resource invoices 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobSvc
  name: 'invoices'
}

// Separate storage account for the Function host (timers, keys). Plumbing, not invoice data.
resource hostSt 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: hostStorageName
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
  }
}

// ---- Step 9: Key Vault (the secret values are written by scripts/deploy.sh, not by Bicep)
resource kv 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: vaultName
  location: location
  properties: {
    tenantId: tenant().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    softDeleteRetentionInDays: 7
  }
}

// ---- Step 6: App Service plan and the API app with its system-assigned identity
resource plan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-${namePrefix}'
  location: location
  kind: 'linux'
  sku: { name: 'B1' }
  properties: { reserved: true }
}

var apiBaseSettings = [
  { name: 'AzureAd__Instance', value: environment().authentication.loginEndpoint }
  { name: 'AzureAd__TenantId', value: tenant().tenantId }
  { name: 'AzureAd__ClientId', value: apiClientId }
  { name: 'AzureAd__Audience', value: 'api://${apiClientId}' }
  { name: 'Storage__AccountName', value: st.name }
  { name: 'KeyVault__Uri', value: kv.properties.vaultUri }
]

// Flow 5: the secret of B, as a Key Vault reference. The API identity reads it with Key Vault Secrets User.
var apiOboSettings = enableObo ? [
  { name: 'AzureAd__ClientCredentials__0__SourceType', value: 'ClientSecret' }
  { name: 'AzureAd__ClientCredentials__0__ClientSecret', value: '@Microsoft.KeyVault(SecretUri=${kv.properties.vaultUri}secrets/obo-client-secret/)' }
] : []

resource api 'Microsoft.Web/sites@2023-12-01' = {
  name: apiName
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNETCORE|${dotnetVersion}'
      alwaysOn: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: concat(apiBaseSettings, apiOboSettings)
    }
  }
}

// ---- Step 7: Function app for the nightly worker, with its own identity
resource worker 'Microsoft.Web/sites@2023-12-01' = {
  name: workerName
  location: location
  kind: 'functionapp,linux'
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNET-ISOLATED|${dotnetVersion}'
      alwaysOn: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: [
        { name: 'FUNCTIONS_EXTENSION_VERSION', value: '~4' }
        { name: 'FUNCTIONS_WORKER_RUNTIME', value: 'dotnet-isolated' }
        { name: 'AzureWebJobsStorage__accountName', value: hostSt.name }
        { name: 'InvoiceApi__BaseUrl', value: 'https://${api.properties.defaultHostName}' }
        { name: 'InvoiceApi__Scope', value: 'api://${apiClientId}/.default' }
      ]
    }
  }
}

// ---- Steps 10 and 11: Azure RBAC for the API identity
resource raStorage 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: st
  name: guid(st.id, api.id, blobDataContributor)
  properties: {
    roleDefinitionId: blobDataContributor
    principalId: api.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource raVault 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: kv
  name: guid(kv.id, api.id, keyVaultSecretsUser)
  properties: {
    roleDefinitionId: keyVaultSecretsUser
    principalId: api.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// The worker has no role on the invoice data. It only runs its own Function host storage.
resource raHostBlob 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: hostSt
  name: guid(hostSt.id, worker.id, blobDataOwner)
  properties: {
    roleDefinitionId: blobDataOwner
    principalId: worker.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource raHostQueue 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: hostSt
  name: guid(hostSt.id, worker.id, queueDataContributor)
  properties: {
    roleDefinitionId: queueDataContributor
    principalId: worker.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource raHostTable 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: hostSt
  name: guid(hostSt.id, worker.id, tableDataContributor)
  properties: {
    roleDefinitionId: tableDataContributor
    principalId: worker.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// The deploying identity may write secrets (scripts/deploy.sh stores the OBO and daemon secrets).
resource raDeployer 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(deployerPrincipalId)) {
  scope: kv
  name: guid(kv.id, deployerPrincipalId, keyVaultSecretsOfficer)
  properties: {
    roleDefinitionId: keyVaultSecretsOfficer
    principalId: deployerPrincipalId
    principalType: deployerPrincipalType
  }
}

output apiName string = api.name
output apiHost string = api.properties.defaultHostName
output apiPrincipalId string = api.identity.principalId
output workerName string = worker.name
output workerPrincipalId string = worker.identity.principalId
output storageName string = st.name
output vaultName string = kv.name
