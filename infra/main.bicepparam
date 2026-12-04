using 'main.bicep'

// Environment parameters. No secrets here. Common tags come from infra/tags.json (loaded in main.bicep).
param env = 'dev'
param rxLocation = 'southindia'
param mockLocation = 'centralindia'
// AMA17_MOCK_RG: mock-side resource group (environment.example.ps1). The receiving-side group is the deployment target.
param mockResourceGroupName = readEnvironmentVariable('AMA17_MOCK_RG', 'AMA-17-Dev-Moc-rg')
// Non-personal placeholder: the repository is public. APIM only uses it for notifications.
param apimPublisherEmail = 'ama17-demo@example.com'
// Personal values are read from environment variables at deploy time and never committed:
//   AMA17_FABRIC_ADMIN  UPN of the Fabric capacity administrator (infra/scripts/3a-deploy.ps1 sets the signed-in user)
//   AMA17_REVIEW_IPS    comma-separated CIDRs allowed to reach the review screen (empty denies all)
// Defaults keep the file valid in the editor; infra/scripts/3a-deploy.ps1 refuses to deploy without an administrator.
param fabricAdminMembers = empty(readEnvironmentVariable('AMA17_FABRIC_ADMIN', '')) ? [] : [
  readEnvironmentVariable('AMA17_FABRIC_ADMIN', '')
]
param reviewAllowedIpRanges = empty(readEnvironmentVariable('AMA17_REVIEW_IPS', '')) ? [] : split(readEnvironmentVariable('AMA17_REVIEW_IPS', ''), ',')
// Review screen Easy Auth (T-49, 04 D-46):
//   AMA17_REVIEW_AUTH_CLIENT_ID  client ID of the app registration (3c-easyauth-app.ps1); unset: no Easy Auth
//   AMA17_REVIEW_PRINCIPALS      comma-separated object IDs of the users allowed to sign in
param reviewAuthClientId = readEnvironmentVariable('AMA17_REVIEW_AUTH_CLIENT_ID', '')
param reviewAllowedPrincipalIds = empty(readEnvironmentVariable('AMA17_REVIEW_PRINCIPALS', '')) ? [] : split(readEnvironmentVariable('AMA17_REVIEW_PRINCIPALS', ''), ',')
// Inbound API (I-01 to I-04). Needs the named value pinned by 3c-mtls.ps1 (T-06). Keep false for the first deployment
// of a new environment; set it to true in stage 8.4 of SETUP-AND-DEPLOYMENT.md, after 3c-mtls.ps1.
param deployIngestApi = false
//   AMA17_FOUNDRY_TEST_IPS  comma-separated operator IPs allowed to reach Foundry during tests (T-10). Unset and redeploy
//                           afterwards to close the account again.
param foundryTestIps = empty(readEnvironmentVariable('AMA17_FOUNDRY_TEST_IPS', '')) ? [] : split(readEnvironmentVariable('AMA17_FOUNDRY_TEST_IPS', ''), ',')
// false: the first deployment creates the mock NAT public IP. Set it to true after the first deployment: the IP is then
// only referenced, because it is allow-listed in APIM and must not change, and because on subscriptions governed by a
// policy that requires the AllowBringYourOwnPublicIpAddress feature, redeploying a public IP fails (T-65).
param mockNatPublicIpExists = false
// Mock HES/MDMS image tag pushed by infra/scripts/postdeploy/3b-mock-image.ps1 (T-17). Unset: the jobs and the screen
// app are not deployed. AMA17_MOCK_SWITCH_TIME: end of the backfill printed by nb_backfill (T-66); unset = generator end.
param mockImage = readEnvironmentVariable('AMA17_MOCK_IMAGE', '')
param mockSwitchTime = readEnvironmentVariable('AMA17_MOCK_SWITCH_TIME', '')
// Mock HES/MDMS screen sign-in (Microsoft Entra ID, no client secret):
//   AMA17_MOCK_AUTH_CLIENT_ID   client ID of the app registration (3c-mock-easyauth-app.ps1); 3a-deploy.ps1 reads it from
//                               .azure/<env>/mock-easyauth.json and refuses to deploy the screen without it
//   AMA17_MOCK_PRINCIPALS       comma-separated object IDs allowed to sign in (default: AMA17_REVIEW_PRINCIPALS)
param mockScreenAuthClientId = readEnvironmentVariable('AMA17_MOCK_AUTH_CLIENT_ID', '')
param mockScreenAllowedPrincipalIds = empty(readEnvironmentVariable('AMA17_MOCK_PRINCIPALS', '')) ? [] : split(readEnvironmentVariable('AMA17_MOCK_PRINCIPALS', ''), ',')
// App settings of T-28 (not secrets; 3a-deploy.ps1 fills them from .azure/<env>/fabric.json and easyauth.json):
//   AMA17_LAKEHOUSE_SQL_ENDPOINT, AMA17_EVENTHOUSE_URI, AMA17_EVENTHOUSE_DATABASE  Fabric endpoints (3e-fabric-endpoints.ps1)
//   AMA17_APP_KEYS=true     put the proposal API function key for the review screen into Key Vault (after the code)
param lakehouseSqlEndpoint = readEnvironmentVariable('AMA17_LAKEHOUSE_SQL_ENDPOINT', '')
param eventhouseUri = readEnvironmentVariable('AMA17_EVENTHOUSE_URI', '')
param eventhouseDatabase = readEnvironmentVariable('AMA17_EVENTHOUSE_DATABASE', '')
// Review screen roles (04 D-86): the seven Entra app roles in the token decide what each user sees and approves
// (3c-easyauth-app.ps1 adds them and assigns them to the operator). Demo only, a known deviation (D-86 (h)): the single
// operator account holds all seven and picks one with the role switch. Production parameters never set this.
param reviewRoleSwitch = true
param deployAppKeys = readEnvironmentVariable('AMA17_APP_KEYS', 'false') == 'true'
//   AMA17_FABRIC_RUNNERS    comma-separated object IDs allowed to read the runner key from the Fabric notebook
//                           (default in 3a-deploy.ps1: the users allowed to sign in to the review screen)
param fabricRunnerPrincipalIds = empty(readEnvironmentVariable('AMA17_FABRIC_RUNNERS', '')) ? [] : split(readEnvironmentVariable('AMA17_FABRIC_RUNNERS', ''), ',')
// Demo reset (T-33): POST /api/demo/reset of the proposal API and its key propapi-fabric-key for nb_reset. Demo only.
param enableDemoReset = true
