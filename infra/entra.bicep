// Entra ID objects, created through Microsoft Graph (steps 3, 4, 5, 17 and 18 of the Build tab).
// Needs a deploying identity with Graph rights, see scripts/bootstrap.sh.
extension microsoftGraphV1

@description('Prefix for the unique names of the app registrations. A uniqueName makes a redeploy update the same app.')
param uniqueNamePrefix string = 'invoicehub'

@description('Redirect URIs of the web client (SPA).')
param webRedirectUris array = [
  'https://localhost:5001/authentication/login-callback'
]

@description('Give API B consent to call the Approvals API for any signed-in user (flow 5, OBO).')
param grantOboConsent bool = true

// Fixed GUIDs: the IDs of scopes and app roles are chosen by us, they only have to be unique.
var readScope = '1f4b7c20-6a3d-4e81-9b52-d0a8c7e3f196' // Invoices.Read
var readWriteScope = '82c5e9a1-3b70-4d46-a1f8-5e2d9c07b3a4' // Invoices.ReadWrite
var approverRole = '6e1f0a52-8c3b-4d79-b2a4-9f15d3c8e607' // Invoice.Approver
var processRole = '0b9d7c34-5e21-4a68-8d93-c7f4a1b2e5d8' // Invoice.Process
var approvalsWriteScope = '3c8e5a14-7d02-4b96-a1e7-f5b09d2c4a63' // Approvals.Write

// App registration D: the Approvals API (normally owned by another team)
resource approvalsApp 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: '${uniqueNamePrefix}-approvals-api'
  displayName: 'Approvals API'
  signInAudience: 'AzureADMyOrg'
  api: {
    requestedAccessTokenVersion: 2
    oauth2PermissionScopes: [
      {
        id: approvalsWriteScope
        value: 'Approvals.Write'
        type: 'User'
        isEnabled: true
        adminConsentDisplayName: 'Request approvals'
        adminConsentDescription: 'Request invoice approvals for the signed-in user'
      }
    ]
  }
}

resource approvalsSp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: approvalsApp.appId
}

// App registration B: the InvoiceHub API (the resource)
resource apiApp 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: '${uniqueNamePrefix}-api'
  displayName: 'InvoiceHub API'
  signInAudience: 'AzureADMyOrg'
  api: {
    requestedAccessTokenVersion: 2
    oauth2PermissionScopes: [
      {
        id: readScope
        value: 'Invoices.Read'
        type: 'User'
        isEnabled: true
        adminConsentDisplayName: 'Read invoices'
        adminConsentDescription: 'Read invoices for the signed-in user'
      }
      {
        id: readWriteScope
        value: 'Invoices.ReadWrite'
        type: 'User'
        isEnabled: true
        adminConsentDisplayName: 'Read and change invoices'
        adminConsentDescription: 'Read and change invoices for the signed-in user'
      }
    ]
  }
  appRoles: [
    {
      id: approverRole
      value: 'Invoice.Approver'
      displayName: 'Invoice approver'
      description: 'May approve invoices'
      allowedMemberTypes: [ 'User' ]
      isEnabled: true
    }
    {
      id: processRole
      value: 'Invoice.Process'
      displayName: 'Invoice processor'
      description: 'May run the nightly import'
      allowedMemberTypes: [ 'Application' ]
      isEnabled: true
    }
  ]
  // The wish list for the OBO flow: B wants to call D for a signed-in user.
  requiredResourceAccess: [
    {
      resourceAppId: approvalsApp.appId
      resourceAccess: [
        { id: approvalsWriteScope, type: 'Scope' }
      ]
    }
  ]
}

// Enterprise app B: assignment is required, so only assigned users and apps get a token.
resource apiSp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: apiApp.appId
  appRoleAssignmentRequired: true
}

// App registration A: the web client (public client, no secret)
resource webApp 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: '${uniqueNamePrefix}-web'
  displayName: 'InvoiceHub Web'
  signInAudience: 'AzureADMyOrg'
  spa: {
    redirectUris: webRedirectUris
  }
  requiredResourceAccess: [
    {
      resourceAppId: apiApp.appId
      resourceAccess: [
        { id: readScope, type: 'Scope' }
        { id: readWriteScope, type: 'Scope' }
      ]
    }
  ]
}

resource webSp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: webApp.appId
}

// Admin consent for everybody: users get no consent prompt
resource webConsent 'Microsoft.Graph/oauth2PermissionGrants@v1.0' = {
  clientId: webSp.id
  consentType: 'AllPrincipals'
  resourceId: apiSp.id
  scope: 'Invoices.Read Invoices.ReadWrite'
}

// OBO consent: B may call D for any signed-in user. Without it the token exchange fails.
resource oboConsent 'Microsoft.Graph/oauth2PermissionGrants@v1.0' = if (grantOboConsent) {
  clientId: apiSp.id
  consentType: 'AllPrincipals'
  resourceId: approvalsSp.id
  scope: 'Approvals.Write'
}

output apiClientId string = apiApp.appId
output apiSpId string = apiSp.id
output webClientId string = webApp.appId
output approvalsClientId string = approvalsApp.appId
output approvalsSpId string = approvalsSp.id
output approverRoleId string = approverRole
output processRoleId string = processRole
