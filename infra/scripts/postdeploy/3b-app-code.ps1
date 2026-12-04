<#
.SYNOPSIS
  Stage 3b (T-28): build and deploy the code of the agent runner, the proposal API and the review screen.

.DESCRIPTION
  Build (on this PC): copy the app sources to a staging folder and vendor the Linux wheels for Python 3.13
  (Functions: .python_packages/lib/site-packages; review screen: packages/, on PYTHONPATH). No build on the SCM site.
  Versions are pinned by linux-constraints.txt; wheels are cached per requirements and constraints under
  %TEMP%\ama17-build\cache.

  Deploy:
    Functions (Flex Consumption, public network access disabled): the deployment endpoint is reachable only through
    the private endpoint (Learn "Deployment technologies in Azure Functions", Secured virtual networks), and this PC
    has no route into the VNet. For the deployment only, the script denies the main site to everyone, allows this
    PC's public IP on the SCM site, enables public network access, pushes the zip (/api/publish), and in `finally`
    disables public network access again and removes the rule (same idea as the Foundry test window, 04 D-54).
    Review screen (App Service, IP-restricted, Easy Auth): zip deploy from the allowed IP (the SCM site shares the rules).

  -Plan    Show the builds, the temporary opening and the deployments. No changes.
  -Verify  Read-only: the Functions apps have public network access disabled, no leftover SCM rule, the expected
           functions indexed; from this PC their hosts answer 403; the review screen answers 302 without sign-in; the
           function key secret of the review screen exists in Key Vault. Exit code 1 on failure.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidateSet('agentrun', 'propapi', 'review')][string[]]$App = @('agentrun', 'propapi', 'review'),
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$outputs = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\outputs.json") | ConvertFrom-Json
$group = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$python = Join-Path $repo '.venv\Scripts\python.exe'
$work = Join-Path $env:TEMP 'ama17-build'
$apps = [ordered]@{
  agentrun = @{ Name = $outputs.rxFuncAgentrunName; Kind = 'function'; Source = 'src\agentrun'
                Items = @('function_app.py', 'host.json', 'requirements.txt', 'ama17_agentrun', 'config', 'agents')
                Functions = @('runs_http', 'runs_daily', 'runs_window', 'tools_http') }
  propapi  = @{ Name = $outputs.rxFuncPropapiName; Kind = 'function'; Source = 'src\propapi'
                Items = @('function_app.py', 'host.json', 'requirements.txt', 'ama17_propapi')
                Shared = @{ 'src\shared\roles.json' = 'config\roles.json' }
                Functions = @('list_proposals', 'ack_proposal', 'approve_proposal', 'settings_proposal', 'expire_timer') }
  # The review screen also gets read-only copies of the rules shown on /settings (04 D-86 (g)).
  review   = @{ Name = $outputs.rxReviewAppName; Kind = 'web'; Source = 'src\review'
                Items = @('requirements.txt', 'ama17_review', 'static')
                Shared = @{ 'src\shared\roles.json' = 'config\roles.json'; 'src\agentrun\config\rules.json' = 'config\rules.json'
                            'src\fabric\ama17_daily\config.py' = 'config\daily_config.py' }
                Functions = @() }
}

function Invoke-Az([string[]]$Arguments) {
  $result = az @Arguments --subscription $SubscriptionId --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed: az $($Arguments -join ' ')" }
  return $result
}

function Get-OperatorIp { (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 20).Trim() }

function Build-App([string]$Key) {
  $spec = $apps[$Key]
  $source = Join-Path $repo $spec.Source
  $stage = Join-Path $work $Key
  if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $stage | Out-Null
  foreach ($item in $spec.Items) { Copy-Item -Path (Join-Path $source $item) -Destination $stage -Recurse -Force }
  if ($spec.Contains('Shared')) {
    foreach ($entry in $spec.Shared.GetEnumerator()) {
      $dest = Join-Path $stage $entry.Value
      New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
      Copy-Item -Path (Join-Path $repo $entry.Key) -Destination $dest -Force
    }
  }
  Get-ChildItem $stage -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse -Force
  $requirements = Join-Path $source 'requirements.txt'
  $constraints = Join-Path $PSScriptRoot 'linux-constraints.txt'
  $hash = ((Get-FileHash $requirements).Hash + (Get-FileHash $constraints).Hash).Substring(0, 12)
  $cache = Join-Path $work "cache\$Key-$hash"
  if (-not (Test-Path (Join-Path $cache '.complete'))) {
    Write-Host "Downloading Linux wheels for $Key (Python 3.13) ..."
    if (Test-Path $cache) { Remove-Item $cache -Recurse -Force }
    & $python -m pip install -q -r $requirements -c $constraints --target $cache --platform manylinux_2_28_x86_64 --platform manylinux2014_x86_64 `
      --platform manylinux_2_17_x86_64 --implementation cp --python-version 3.13 --only-binary=:all: --disable-pip-version-check
    if ($LASTEXITCODE -ne 0) { throw "pip failed for $Key" }
    New-Item -ItemType File -Path (Join-Path $cache '.complete') | Out-Null
  }
  $target = if ($spec.Kind -eq 'function') { Join-Path $stage '.python_packages\lib\site-packages' } else { Join-Path $stage 'packages' }
  New-Item -ItemType Directory -Force -Path $target | Out-Null
  Copy-Item -Path (Join-Path $cache '*') -Destination $target -Recurse -Force -Exclude '.complete'
  $zip = Join-Path $work "$Key.zip"
  if (Test-Path $zip) { Remove-Item $zip -Force }
  & $python -c "import shutil, sys; shutil.make_archive(sys.argv[1][:-4], 'zip', sys.argv[2])" $zip $stage
  if ($LASTEXITCODE -ne 0) { throw "zip failed for $Key" }
  Write-Host ("Built {0} ({1:N1} MB)" -f $zip, ((Get-Item $zip).Length / 1MB))
  return $zip
}

function Get-Site([string]$Name) {
  Invoke-Az @('resource', 'show', '--resource-group', $group, '--name', $Name, '--resource-type', 'Microsoft.Web/sites',
    '--query', '{p:properties.publicNetworkAccess}', '--output', 'json') | ConvertFrom-Json
}

function Deploy-Function([string]$Key, [string]$Zip, [string]$Ip) {
  $name = $apps[$Key].Name
  $base = @('--resource-group', $group, '--name', $name)
  Write-Host "Opening the SCM site of $name to $Ip/32 for the deployment ..."
  try {
    Invoke-Az (@('functionapp', 'config', 'access-restriction', 'set') + $base + @('--default-action', 'Deny', '--scm-default-action', 'Deny',
      '--use-same-restrictions-for-scm-site', 'false')) | Out-Null
    Invoke-Az (@('functionapp', 'config', 'access-restriction', 'add') + $base + @('--scm-site', 'true', '--rule-name', 'deploy-operator',
      '--action', 'Allow', '--ip-address', "$Ip/32", '--priority', '100')) | Out-Null
    Invoke-Az (@('resource', 'update', '--resource-group', $group, '--name', $name, '--resource-type', 'Microsoft.Web/sites',
      '--set', 'properties.publicNetworkAccess=Enabled', '--output', 'none')) | Out-Null
    Start-Sleep -Seconds 30
    Write-Host "Deploying $Zip to $name ..."
    Invoke-Az (@('functionapp', 'deployment', 'source', 'config-zip') + $base + @('--src', $Zip, '--build-remote', 'false', '--timeout', '900')) | Out-Null
  } finally {
    Write-Host "Closing $name again ..."
    az resource update --resource-group $group --name $name --resource-type Microsoft.Web/sites --set properties.publicNetworkAccess=Disabled `
      --subscription $SubscriptionId --only-show-errors --output none
    az functionapp config access-restriction remove --resource-group $group --name $name --scm-site true --rule-name deploy-operator `
      --subscription $SubscriptionId --only-show-errors --output none 2>$null
    az functionapp config access-restriction set --resource-group $group --name $name --use-same-restrictions-for-scm-site true `
      --subscription $SubscriptionId --only-show-errors --output none
    Write-Host "Closed $name (public network access: $((Get-Site $name).p))"
  }
}

if ($Verify) {
  $failed = $false
  function Check([bool]$Ok, [string]$Message) { if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:failed = $true } }
  foreach ($key in $App) {
    $spec = $apps[$key]
    if ($spec.Kind -eq 'function') {
      Check ((Get-Site $spec.Name).p -eq 'Disabled') "$($spec.Name) public network access disabled"
      $rules = @(Invoke-Az @('functionapp', 'config', 'access-restriction', 'show', '--resource-group', $group, '--name', $spec.Name,
        '--query', "scmIpSecurityRestrictions[?name=='deploy-operator'].name", '--output', 'json') | ConvertFrom-Json)
      Check ($rules.Count -eq 0) "$($spec.Name) has no leftover deployment rule"
      $indexed = @(Invoke-Az @('functionapp', 'function', 'list', '--resource-group', $group, '--name', $spec.Name, '--query', '[].name', '--output', 'json') |
        ConvertFrom-Json | ForEach-Object { ($_ -split '/')[-1] })
      $missing = @($spec.Functions | Where-Object { $_ -notin $indexed })
      Check ($missing.Count -eq 0) "$($spec.Name) functions indexed: $($indexed -join ', ')$(if ($missing) { " (missing $($missing -join ', '))" })"
      $r = Invoke-WebRequest "https://$($spec.Name).azurewebsites.net/api/healthz" -SkipHttpErrorCheck -MaximumRedirection 0 -TimeoutSec 30
      Check ([int]$r.StatusCode -eq 403) "$($spec.Name) answers this PC with $([int]$r.StatusCode) (private endpoint only)"
    } else {
      $status = [int](curl.exe -s -o NUL -w "%{http_code}" --max-time 30 "https://$($outputs.rxReviewAppHostName)/")
      Check ($status -in 302, 401) "$($spec.Name) without sign-in answers $status"
      $secret = az resource show --ids "/subscriptions/$SubscriptionId/resourceGroups/$group/providers/Microsoft.KeyVault/vaults/$($outputs.rxKeyVaultName)/secrets/propapi-review-key" `
        --query name -o tsv --only-show-errors 2>$null
      Check ([bool]$secret) 'Key Vault holds propapi-review-key (function key of the proposal API for the review screen)'
    }
  }
  if ($failed) { throw 'App code verification failed. See NG results above.' }
  Write-Host 'OK  all checks passed'
  return
}

if ($Plan) {
  $ip = Get-OperatorIp
  foreach ($key in $App) {
    $spec = $apps[$key]
    Write-Host "BUILD   $key from $($spec.Source) with Linux wheels (Python 3.13) into $work\$key.zip"
    if ($spec.Kind -eq 'function') {
      Write-Host "OPEN    $($spec.Name): main site deny-all, SCM allow $ip/32, public network access Enabled (minutes)"
      Write-Host "DEPLOY  $($spec.Name): zip push (Flex /api/publish, no remote build)"
      Write-Host "CLOSE   $($spec.Name): public network access Disabled, SCM rule removed, SCM shares the main rules"
    } else {
      Write-Host "DEPLOY  $($spec.Name): zip deploy from the allowed IP (startup command and app settings come from Bicep)"
    }
  }
  return
}

New-Item -ItemType Directory -Force -Path $work | Out-Null
$ip = Get-OperatorIp
foreach ($key in $App) {
  $zip = Build-App $key
  if ($apps[$key].Kind -eq 'function') {
    Deploy-Function $key $zip $ip
  } else {
    Write-Host "Deploying $zip to $($apps[$key].Name) ..."
    Invoke-Az @('webapp', 'deploy', '--resource-group', $group, '--name', $apps[$key].Name, '--src-path', $zip, '--type', 'zip',
      '--async', 'false', '--timeout', '900000') | Out-Null
  }
}
Write-Host 'Done. Next: -Verify.'
