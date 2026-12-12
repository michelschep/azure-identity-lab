// App role assignments (steps 12 and 13 of the Build tab).
// They need the managed identity of the worker, so they run after azure.bicep.
extension microsoftGraphV1

param apiSpId string
param workerPrincipalId string
param processRoleId string
param approverRoleId string

@description('Object ID of the user who may approve invoices. Leave empty to skip.')
param annaObjectId string = ''

// The worker (managed identity) may call the import endpoint
resource workerRole 'Microsoft.Graph/appRoleAssignedTo@v1.0' = {
  appRoleId: processRoleId
  principalId: workerPrincipalId
  resourceId: apiSpId
}

// Anna (a real user of your tenant) may approve invoices
resource annaRole 'Microsoft.Graph/appRoleAssignedTo@v1.0' = if (!empty(annaObjectId)) {
  appRoleId: approverRoleId
  principalId: annaObjectId
  resourceId: apiSpId
}
