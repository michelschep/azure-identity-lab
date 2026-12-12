// Optional: a daemon app with a client secret (step 14 of the Build tab).
// The secret itself cannot be declared in Bicep. scripts/deploy.sh creates it and stores it in Key Vault.
extension microsoftGraphV1

param uniqueNamePrefix string = 'invoicehub'
param apiSpId string
param processRoleId string

resource daemonApp 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: '${uniqueNamePrefix}-daemon'
  displayName: 'InvoiceHub Daemon'
  signInAudience: 'AzureADMyOrg'
}

resource daemonSp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: daemonApp.appId
}

resource daemonRole 'Microsoft.Graph/appRoleAssignedTo@v1.0' = {
  appRoleId: processRoleId
  principalId: daemonSp.id
  resourceId: apiSpId
}

output daemonClientId string = daemonApp.appId
