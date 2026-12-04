<#
.SYNOPSIS
  Environment settings for deploying this repository to your own Azure subscription. Template: fill in a copy.

.DESCRIPTION
  1. Copy this file to environment.local.ps1 (Git-ignored; never commit your copy):
       Copy-Item .\environment.example.ps1 .\environment.local.ps1
  2. Fill in the values marked REQUIRED. Leave optional values empty to use the default.
  3. In every new PowerShell 7 terminal (including the one GitHub Copilot Chat uses), dot-source it from the repository root:
       . .\environment.local.ps1
     It sets $ctx (the common script arguments), $scripts (the script folder) and the AMA17_* environment variables
     for that terminal session only. It makes no change in Azure.

  This file holds identifiers only. Never put keys, passwords, connection strings or certificates here.
  Setting an environment variable to an empty string in PowerShell removes it, so empty values fall back to the defaults.
  Details: SETUP-AND-DEPLOYMENT.md, section 7 (configuration) and section 14 (reference of every variable).
#>

# ---------------------------------------------------------------------------------------------------------------------
# 1. Azure subscription and sign-in (REQUIRED)
#    Every script checks that the Azure CLI is signed in to exactly this subscription, tenant and user account.
#    Find the values with:  az account show --query "{name:name, id:id, tenant:tenantId, user:user.name}" -o table
# ---------------------------------------------------------------------------------------------------------------------
$AzureSubscriptionName = ''   # REQUIRED. Display name of the subscription (used only for the check below)
$AzureSubscriptionId   = ''   # REQUIRED. Subscription ID (GUID)
$AzureTenantId         = ''   # REQUIRED. Microsoft Entra tenant ID (GUID)
$AzureAccount          = ''   # REQUIRED. Your user principal name (UPN). Service principals are refused by the scripts

# ---------------------------------------------------------------------------------------------------------------------
# 2. Resource groups (the defaults are the names used in the documentation)
#    The regions are fixed by the design: the receiving side in South India, the mock side and the appendix in
#    Central India (SETUP-AND-DEPLOYMENT.md, section 1). The groups are created by
#    infra/scripts/predeploy/3a-resource-groups.ps1 and appendix/avatar-qa/infra/scripts/1-resource-group.ps1.
# ---------------------------------------------------------------------------------------------------------------------
$env:AMA17_RG          = 'AMA-17-Dev-rg'            # Receiving side (Azure): South India
$env:AMA17_MOCK_RG     = 'AMA-17-Dev-Moc-rg'        # Simulated field system (HES/MDMS): Central India
$env:AMA17_APPENDIX_RG = 'AMA-17-Dev-appendix-rg'   # Optional appendix (guide avatar): Central India

# ---------------------------------------------------------------------------------------------------------------------
# 3. Access to the screens and administrators
# ---------------------------------------------------------------------------------------------------------------------
# REQUIRED. Comma-separated CIDRs allowed to reach the review screen, for example '203.0.113.10/32'. Empty denies
# everyone. Use the source address that Azure sees (on a corporate network or VPN it can differ from lookup sites).
$env:AMA17_REVIEW_IPS = ''
# Optional. UPN of the Fabric capacity administrator. Empty: the signed-in user.
$env:AMA17_FABRIC_ADMIN = ''
# Stage 8.5. Comma-separated object IDs of the review screen administrators (may start S7). No default.
#   Find your object ID with:  az ad signed-in-user show --query id -o tsv
$env:AMA17_REVIEW_ADMINS = ''
# Optional. Object IDs allowed to approve proposals. Empty: the users allowed to sign in (from .azure\dev\easyauth.json).
$env:AMA17_REVIEW_APPROVERS = ''
# Optional. Object IDs allowed to read the runner key from Fabric notebooks. Empty: the users allowed to sign in.
$env:AMA17_FABRIC_RUNNERS = ''

# ---------------------------------------------------------------------------------------------------------------------
# 4. Values set during the deployment stages (leave empty here; SETUP-AND-DEPLOYMENT.md section 8 says when to set them)
#    After the first full deployment you can fill them in, so that every redeployment keeps the same settings
#    (an unset value removes the related setting; the what-if shows it). Empty values here leave any value already set
#    in the terminal untouched, so dot-sourcing this file again during the deployment does not clear them.
# ---------------------------------------------------------------------------------------------------------------------
$stageValues = [ordered]@{
  AMA17_FOUNDRY_TEST_IPS = ''   # Stage 8.9 only: your plain public IP (for example 203.0.113.10, no /32). Unset it afterwards
  AMA17_MOCK_IMAGE       = ''   # Stage 8.8: the image tag printed by 3b-mock-image.ps1
  AMA17_MOCK_SWITCH_TIME = ''   # Stage 8.8: the switch time printed by nb_backfill in stage 8.7
  AMA17_APP_KEYS         = ''   # Stage 8.8: 'true' after the application code is deployed
}
foreach ($name in $stageValues.Keys) { if ($stageValues[$name]) { Set-Item -Path "Env:$name" -Value $stageValues[$name] } }

# ---------------------------------------------------------------------------------------------------------------------
# 5. Optional appendix (guide avatar; appendix/avatar-qa/README.md)
# ---------------------------------------------------------------------------------------------------------------------
$env:AMA17_AVATAR_USERS     = ''   # Object IDs of the operators and users. Empty: the signed-in user
$env:AMA17_AVATAR_IPS       = ''   # Optional plain IPs for the Voice Live endpoint
$env:AMA17_AVATAR_APP_CIDRS = ''   # Optional CIDRs allowed to reach the avatar app. Empty: all (sign-in still required)

# ---------------------------------------------------------------------------------------------------------------------
# Not set here: values that live in files (review them before the first deployment, SETUP-AND-DEPLOYMENT.md section 7)
#   infra/tags.json                  owner and expires tags (owner is 'your-alias' in this template)
#   infra/main.bicepparam            mockNatPublicIpExists (true after the first deployment) and deployIngestApi (true in 8.4)
#   infra/main.bicep (names map)     globally unique names: change the sequence suffixes if a name is taken
# Workstation requirements (SETUP-AND-DEPLOYMENT.md sections 3 and 4): Windows, PowerShell 7.4+, Azure CLI with Bicep,
# Python 3.13, Node.js LTS, Git, VS Code with the extensions in .vscode/extensions.json and the MCP servers in
# .vscode/mcp.json.
# ---------------------------------------------------------------------------------------------------------------------

# ----- Derived values (do not edit) -----
$ctx = @{
  SubscriptionId   = $AzureSubscriptionId
  ExpectedTenantId = $AzureTenantId
  ExpectedAccount  = $AzureAccount
}
$sub = $AzureSubscriptionId   # used by the appendix commands in appendix/avatar-qa/README.md
$scripts = Join-Path $PSScriptRoot 'infra\scripts'

$missing = @(
  @{ Name = 'AzureSubscriptionName'; Value = $AzureSubscriptionName }
  @{ Name = 'AzureSubscriptionId'; Value = $AzureSubscriptionId }
  @{ Name = 'AzureTenantId'; Value = $AzureTenantId }
  @{ Name = 'AzureAccount'; Value = $AzureAccount }
  @{ Name = 'AMA17_REVIEW_IPS'; Value = $env:AMA17_REVIEW_IPS }
) | Where-Object { -not $_.Value } | ForEach-Object Name
if ($missing) { Write-Warning "Fill in these values in $($MyInvocation.MyCommand.Path): $($missing -join ', ')" }

# Read-only comparison with the current Azure CLI context (no sign-in and no change).
$current = az account show --query "{name:name, id:id, tenant:tenantId, user:user.name}" -o json 2>$null | ConvertFrom-Json
if (-not $current) {
  Write-Warning "The Azure CLI is not signed in. Run: az login --tenant <tenant ID>; az account set --subscription <subscription ID>"
} elseif ($AzureSubscriptionId -and ($current.id -ne $AzureSubscriptionId -or $current.tenant -ne $AzureTenantId -or $current.user -ne $AzureAccount)) {
  Write-Warning "The Azure CLI context ($($current.name), $($current.user)) differs from these settings. Run: az account set --subscription $AzureSubscriptionId"
} elseif ($AzureSubscriptionName -and $current.name -ne $AzureSubscriptionName) {
  Write-Warning "Subscription ID matches, but its name is '$($current.name)', not '$AzureSubscriptionName'. Check that this is the intended subscription."
}
Write-Host "Environment loaded: subscription '$AzureSubscriptionName', groups $env:AMA17_RG / $env:AMA17_MOCK_RG. Use @ctx and `$scripts."
