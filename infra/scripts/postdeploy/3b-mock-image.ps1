<#
.SYNOPSIS
  Stage 3b (T-17): image of the mock HES/MDMS and the APIM subscription key it uses.

.DESCRIPTION
  (none)   Apply, idempotent:
           1. builds the ama17_data wheel (src/data/build-wheel.ps1) and stages the image context in .data/mock-image
              (wheel, src/mock/requirements.txt, ama17_mock, scenarios, Dockerfile; no certificate or key);
           2. builds the image in the mock Container Registry with ACR Tasks (az acr build), tag
              ama17-mock:<generator version>-<git commit>, label ama17.generator.version; skipped when the tag exists;
           3. gives the signed-in operator Key Vault Secrets Officer on the mock Key Vault (if missing);
           4. reads the key of the APIM subscription ama17-mock-hes (listSecrets) and stores it as secret
              ama17-mock-hes-apim-key in the mock Key Vault when it differs. The value is never printed or logged; it
              exists on disk only in a private temp file during the upload (deleted in finally).
           Prints AMA17_MOCK_IMAGE for infra/scripts/3a-deploy.ps1, which deploys the jobs and the screen app.
  -Plan    Show what Apply would do. No changes.
  -Verify  Read-only: the image tag exists, the secret exists, the jobs and the app run that image, the latest execution
           of every job succeeded, and src/mock holds no certificate or key file. Exit code 1 on failure.
  Names come from .azure/<env>/outputs.json.
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [Parameter(ParameterSetName = 'Plan')][switch]$Plan,
  [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $PSScriptRoot '..\predeploy\3a-resource-groups.ps1') @context -Verify

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$outputsPath = Join-Path $repo ".azure\$Env\outputs.json"
if (-not (Test-Path -LiteralPath $outputsPath)) { throw 'Deployment outputs are missing; run infra/scripts/3a-deploy.ps1 first.' }
$outputs = Get-Content -Raw -LiteralPath $outputsPath | ConvertFrom-Json
$registry = $outputs.mockRegistryName
$loginServer = $outputs.mockRegistryLoginServer
$vault = $outputs.mockKeyVaultName
$apim = $outputs.rxApimName
$mockGroup = $env:AMA17_MOCK_RG ?? 'AMA-17-Dev-Moc-rg'
$apimKeySecretName = 'ama17-mock-hes-apim-key'
$repository = 'ama17-mock'
$apps = @{
  metersim = "caj-ama17-metersim-$Env-inc-001"; hespush = "caj-ama17-hespush-$Env-inc-001"
  hespull = "caj-ama17-hespull-$Env-inc-001"; custpush = "caj-ama17-custpush-$Env-inc-001"
}
$screen = "ca-ama17-mockhes-$Env-inc-001"
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$subscriptionUrl = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.ApiManagement/service/$apim/subscriptions/ama17-mock-hes/listSecrets?api-version=2024-05-01"

function Invoke-Cli([string[]]$Arguments, [switch]$AllowNotFound) {
  $output = az @Arguments --subscription $SubscriptionId --only-show-errors 2>&1
  if ($LASTEXITCODE -ne 0) {
    $text = ($output | Out-String)
    if ($AllowNotFound -and $text -match 'NotFound|not found|could not be found|does not exist') { return $null }
    throw "Azure CLI failed (exit $LASTEXITCODE): az $($Arguments[0..2] -join ' ') ... $($text.Trim())"
  }
  return ($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
}

$version = (& (Join-Path $repo '.venv\Scripts\python.exe') -c "import sys; sys.path.insert(0, r'$repo\src\data'); import ama17_data; print(ama17_data.__version__)").Trim()
$commit = (git -C $repo rev-parse --short HEAD).Trim()
$dirty = git -C $repo status --porcelain -- src/data src/mock
$tag = "$version-$commit$(if ($dirty) { '-dirty' })"
$image = "$loginServer/${repository}:$tag"
$tagExists = [bool](Invoke-Cli @('acr', 'repository', 'show-tags', '--name', $registry, '--repository', $repository, '--output', 'tsv') -AllowNotFound | Where-Object { $_ -eq $tag })
$vaultId = (Invoke-Cli @('keyvault', 'show', '--name', $vault, '--query', 'id', '--output', 'tsv')).Trim()
$operatorId = (az ad signed-in-user show --query id --output tsv --only-show-errors).Trim()
if ($LASTEXITCODE -ne 0 -or -not $operatorId) { throw 'cannot read the signed-in user' }
$hasOfficer = [bool](Invoke-Cli @('role', 'assignment', 'list', '--assignee', $operatorId, '--scope', $vaultId, '--role', 'Key Vault Secrets Officer', '--query', '[0].id', '--output', 'tsv'))
$secretExists = [bool](Invoke-Cli @('keyvault', 'secret', 'show', '--vault-name', $vault, '--name', $apimKeySecretName, '--query', 'id', '--output', 'tsv') -AllowNotFound)
# Defender for Cloud "Key Vault secrets should have an expiration date": 365 days after each write (the value itself
# does not expire; running this script again moves the date ahead).
$secretExpires = "$(if ($secretExists) { Invoke-Cli @('keyvault', 'secret', 'show', '--vault-name', $vault, '--name', $apimKeySecretName, '--query', 'attributes.expires', '--output', 'tsv') })".Trim()
$newExpires = (Get-Date).ToUniversalTime().AddDays(365).ToString('yyyy-MM-ddTHH:mm:ssZ')

if ($Verify) {
  $failures = [System.Collections.Generic.List[string]]::new()
  function Test-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    Write-Host ("{0}  {1}  {2}" -f $(if ($Ok) { 'OK' } else { 'NG' }), $Name, $Detail)
    if (-not $Ok) { $failures.Add($Name) }
  }
  $deployed = foreach ($name in $apps.Keys) {
    $job = Invoke-Cli @('containerapp', 'job', 'show', '--name', $apps[$name], '--resource-group', $mockGroup, '--output', 'json') -AllowNotFound | ConvertFrom-Json
    if ($job) { $job.properties.template.containers[0].image }
  }
  $current = @($deployed | Select-Object -Unique)
  Test-Check 'jobs deployed' ($current.Count -eq 1 -and @($deployed).Count -eq 4) ($current -join ', ')
  $currentTag = if ($current.Count -eq 1) { ($current[0] -split ':')[-1] } else { '' }
  $tags = Invoke-Cli @('acr', 'repository', 'show-tags', '--name', $registry, '--repository', $repository, '--output', 'tsv') -AllowNotFound
  Test-Check 'image tag in registry' ([bool]($tags | Where-Object { $_ -eq $currentTag })) $currentTag
  Test-Check 'generator version of the image' ($currentTag -like "$version-*") "expected $version"
  Test-Check "secret $apimKeySecretName exists" $secretExists '(value not read)'
  Test-Check "secret $apimKeySecretName has an expiry" ([bool]$secretExpires) $secretExpires
  $app = Invoke-Cli @('containerapp', 'show', '--name', $screen, '--resource-group', $mockGroup, '--output', 'json') -AllowNotFound | ConvertFrom-Json
  Test-Check 'screen app deployed' ($null -ne $app -and $app.properties.template.containers[0].image -in $current) $(if ($app) { $app.properties.configuration.ingress.fqdn })
  foreach ($name in $apps.Keys) {
    $runs = Invoke-Cli @('containerapp', 'job', 'execution', 'list', '--name', $apps[$name], '--resource-group', $mockGroup, '--output', 'json') -AllowNotFound | ConvertFrom-Json
    $done = @($runs | Where-Object { $_.properties.status -in @('Succeeded', 'Failed') } | Sort-Object { $_.properties.startTime } -Descending)
    if ($done.Count -eq 0) { Test-Check "job $name latest execution" ($name -eq 'custpush') 'no finished execution yet'; continue }
    if ($name -eq 'hespull' -and $done[0].properties.status -ne 'Succeeded') {
      # GET /v1/proposals answers 404 until the proposal API is deployed (T-26, T-28).
      Write-Host "INFO  job hespull latest execution  $($done[0].properties.status) (expected until the proposal API exists, T-28)"
      continue
    }
    Test-Check "job $name latest execution" ($done[0].properties.status -eq 'Succeeded') "$($done[0].name) $($done[0].properties.status)"
  }
  $files = @(Get-ChildItem -Recurse -File -Path (Join-Path $repo 'src\mock') -Include *.pfx, *.p12, *.pem, *.key, *.crt, *.cer)
  Test-Check 'no certificate or key files in src/mock' ($files.Count -eq 0) (($files | ForEach-Object Name) -join ', ')
  if ($failures.Count) { Write-Host "$($failures.Count) check(s) failed"; exit 1 }
  Write-Host 'OK  all checks passed'
  return
}

if ($Plan) {
  Write-Host "BUILD  $image $(if ($tagExists) { '(exists, skipped)' } else { "(ACR Tasks in $registry, generator $version)" })"
  Write-Host "ROLE   Key Vault Secrets Officer on $vault for the operator $(if ($hasOfficer) { '(exists)' } else { '(create)' })"
  Write-Host "SECRET $apimKeySecretName in $vault from APIM subscription ama17-mock-hes $(if ($secretExists) { '(update only if the key changed)' } else { '(create)' }), expiry $newExpires when written$(if ($secretExists -and -not $secretExpires) { ' (no expiry now: set it)' })"
  Write-Host "NEXT   `$env:AMA17_MOCK_IMAGE = '$image'; infra/scripts/3a-deploy.ps1 -Plan, then deploy"
  return
}

if (-not $tagExists) {
  & (Join-Path $repo 'src\data\build-wheel.ps1') | Out-Host
  $stage = Join-Path $repo '.data\mock-image'
  Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force (Join-Path $stage 'wheels') | Out-Null
  Copy-Item (Join-Path $repo "src\data\dist\ama17_data-$version-py3-none-any.whl") (Join-Path $stage 'wheels')
  foreach ($item in 'Dockerfile', 'requirements.txt', 'ama17_mock', 'scenarios') {
    Copy-Item -Recurse (Join-Path $repo "src\mock\$item") $stage
  }
  Get-ChildItem -Recurse -Directory -Path $stage -Filter '__pycache__' | Remove-Item -Recurse -Force
  Invoke-Cli @('acr', 'build', '--registry', $registry, '--image', "${repository}:$tag", '--build-arg', "GENERATOR_VERSION=$version", '--no-logs', $stage) | Out-Null
  Write-Host "BUILT  $image"
}

if (-not $hasOfficer) {
  Invoke-Cli @('role', 'assignment', 'create', '--assignee-object-id', $operatorId, '--assignee-principal-type', 'User',
    '--role', 'Key Vault Secrets Officer', '--scope', $vaultId) | Out-Null
  Write-Host 'ROLE   Key Vault Secrets Officer granted; waiting for propagation'
  Start-Sleep -Seconds 60
}

$apimKey = (Invoke-Cli @('rest', '--method', 'post', '--url', $subscriptionUrl, '--query', 'primaryKey', '--output', 'tsv') | Out-String).Trim()
$stored = if ($secretExists) { (Invoke-Cli @('keyvault', 'secret', 'show', '--vault-name', $vault, '--name', $apimKeySecretName, '--query', 'value', '--output', 'tsv') | Out-String).Trim() } else { '' }
if ($stored -ne $apimKey) {
  $folder = Join-Path ([IO.Path]::GetTempPath()) ("ama17-" + [guid]::NewGuid())
  New-Item -ItemType Directory $folder | Out-Null
  try {
    $file = Join-Path $folder 'value.txt'
    [IO.File]::WriteAllText($file, $apimKey)
    Invoke-Cli @('keyvault', 'secret', 'set', '--vault-name', $vault, '--name', $apimKeySecretName, '--file', $file, '--encoding', 'utf-8',
      '--expires', $newExpires, '--tags', 'SecurityControl=Ignore', 'CostControl=Ignore', '--output', 'none') | Out-Null
  } finally { Remove-Item -Recurse -Force $folder -ErrorAction SilentlyContinue }
  Write-Host "SECRET $apimKeySecretName stored (expires $newExpires)"
} elseif (-not $secretExpires) {
  Invoke-Cli @('keyvault', 'secret', 'set-attributes', '--vault-name', $vault, '--name', $apimKeySecretName, '--expires', $newExpires, '--output', 'none') | Out-Null
  Write-Host "SECRET $apimKeySecretName unchanged; expiry set to $newExpires"
} else {
  Write-Host "SECRET $apimKeySecretName unchanged (expires $secretExpires)"
}
$apimKey = $null; $stored = $null
Write-Host "NEXT   `$env:AMA17_MOCK_IMAGE = '$image'"
