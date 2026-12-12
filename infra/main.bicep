// Entry point. Deploy at resource group scope:
//   az deployment group create -g <rg> -f infra/main.bicep
// Normally you run scripts/deploy.sh (or the "Deploy to Azure" workflow), which also does the steps Bicep cannot do.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

@description('Short name used in resource names. Lower case letters and digits, max 10 characters (storage account names are short).')
@minLength(3)
@maxLength(10)
param namePrefix string = 'invoicehub'

@description('Object ID of the user who may approve invoices (Anna). Leave empty to skip.')
param annaObjectId string = ''

@description('Object ID of the identity that runs the deployment. It gets Key Vault Secrets Officer.')
param deployerPrincipalId string = ''

@allowed([ 'User', 'ServicePrincipal' ])
param deployerPrincipalType string = 'ServicePrincipal'

@description('Also create the optional daemon app (step 14).')
param deployDaemon bool = false

@description('Flow 5: API B may call the Approvals API on behalf of users (consent + secret reference).')
param enableObo bool = true

param dotnetVersion string = '11.0'

@description('Redirect URIs of the web client (SPA).')
param webRedirectUris array = [
  'https://localhost:5001/authentication/login-callback'
]

// 1. Entra ID objects: app registrations A, B, D, enterprise apps and consent
module entra 'entra.bicep' = {
  name: 'entra'
  params: {
    uniqueNamePrefix: namePrefix
    webRedirectUris: webRedirectUris
    grantOboConsent: enableObo
  }
}

// 2. Azure resources. They need the client ID of B.
module azure 'azure.bicep' = {
  name: 'azure'
  params: {
    location: location
    namePrefix: namePrefix
    apiClientId: entra.outputs.apiClientId
    dotnetVersion: dotnetVersion
    enableObo: enableObo
    deployerPrincipalId: deployerPrincipalId
    deployerPrincipalType: deployerPrincipalType
  }
}

// 3. App role assignments. They need the managed identity of the worker.
module assignments 'assignments.bicep' = {
  name: 'assignments'
  params: {
    apiSpId: entra.outputs.apiSpId
    workerPrincipalId: azure.outputs.workerPrincipalId
    processRoleId: entra.outputs.processRoleId
    approverRoleId: entra.outputs.approverRoleId
    annaObjectId: annaObjectId
  }
}

module daemon 'daemon.bicep' = if (deployDaemon) {
  name: 'daemon'
  params: {
    uniqueNamePrefix: namePrefix
    apiSpId: entra.outputs.apiSpId
    processRoleId: entra.outputs.processRoleId
  }
}

output tenantId string = tenant().tenantId
output apiClientId string = entra.outputs.apiClientId
output webClientId string = entra.outputs.webClientId
output approvalsClientId string = entra.outputs.approvalsClientId
output apiName string = azure.outputs.apiName
output apiHost string = azure.outputs.apiHost
output workerName string = azure.outputs.workerName
output vaultName string = azure.outputs.vaultName
output daemonClientId string = deployDaemon ? daemon.outputs.daemonClientId : ''
