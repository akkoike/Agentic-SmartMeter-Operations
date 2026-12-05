[CmdletBinding()]
param()
# T-33: the operations scripts (infra/scripts/ops) have -Plan and -Verify, read names from the deployment outputs instead
# of writing them, and demo-power.ps1 stops in the order jobs -> capacity and starts capacity -> jobs, idempotently.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# The tests expect the default resource group names; ignore AMA17_RG / AMA17_MOCK_RG from environment.local.ps1.
Remove-Item Env:AMA17_RG, Env:AMA17_MOCK_RG -ErrorAction Ignore
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$count = 0
function Assert-True([bool]$Condition, [string]$Name) { if (-not $Condition) { throw "FAIL $Name" }; Write-Host "PASS $Name"; $script:count++ }

# ---- static checks ----------------------------------------------------------------------------------------------------
$scripts = @(Get-ChildItem (Join-Path $repo 'infra\scripts\ops') -Filter '*.ps1') + (Get-Item (Join-Path $repo 'infra\scripts\postdeploy\3e-fabric-reset.ps1'))
Assert-True ($scripts.Count -eq 6) "six scripts ($($scripts.Name -join ', '))"
# Environment names that must come from parameters or .azure/<env>/outputs.json and fabric.json (04 D-56, request 14).
$fixed = 'fcama17devinc001', 'ws-ama17-dev-inc', 'centralindia', 'southindia', 'caj-ama17-',
  'func-ama17-', 'kv-ama17-', 'evhns-ama17', 'apim-ama17', 'AMA-17-Dev-rg', 'AMA-17-Dev-Moc-rg', 'stama17', 'conn-ama17-evh'
foreach ($s in $scripts) {
  $errors = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($s.FullName, [ref]$null, [ref]$errors)
  Assert-True (-not $errors) "$($s.Name) parses"
  $params = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
  Assert-True ('Plan' -in $params -and 'Verify' -in $params) "$($s.Name) has -Plan and -Verify"
  $code = (Get-Content -Raw -LiteralPath $s.FullName) -replace '(?s)<#.*?#>', ''
  $found = @($fixed | Where-Object { $code -match [regex]::Escape($_) })
  Assert-True (-not $found) "$($s.Name) writes no environment name ($($found -join ', '))"
  Assert-True ($code -match 'Assert-AmaContext') "$($s.Name) checks the approved subscription, tenant and account"
  Assert-True ($code -notmatch 'az\s+[a-z-]+(\s+[a-z-]+)*\s+create\b' -and $code -notmatch '\bdelete\b\s+--') "$($s.Name) creates and deletes no Azure resource"
}

# ---- demo-power.ps1 with fakes ----------------------------------------------------------------------------------------
$work = Join-Path ([IO.Path]::GetTempPath()) "ama17-power-test-$([guid]::NewGuid().ToString('n'))"
New-Item -ItemType Directory -Path (Join-Path $work 'unittest') | Out-Null
$envId = '/subscriptions/s/resourceGroups/rg-mock/providers/Microsoft.App/managedEnvironments/cae-test'
@{ rxFabricCapacityName = 'fc-test'; mockEnvironmentId = $envId; rxEventHubsNamespace = 'evhns-test'; rxEventHubName = 'evh-test' } |
  ConvertTo-Json | Set-Content (Join-Path $work 'unittest\outputs.json')
@{ eventhouseUri = 'https://kusto.test'; eventhouseDatabase = 'db'; workspaceId = 'ws-test' } | ConvertTo-Json | Set-Content (Join-Path $work 'unittest\fabric.json')

function Reset-Power([string]$Capacity, [string]$Jobs) {
  $global:PowerFake = @{ Capacity = $Capacity; Jobs = [ordered]@{ metersim = $Jobs; hespush = $Jobs; hespull = $Jobs; custpush = $Jobs }
    Posts = [System.Collections.Generic.List[string]]::new(); Stream = $(if ($Capacity -eq 'Active') { 'Running' } else { 'Paused' })
    # T-97: the newest customer snapshot (its data time is in the ID) and the data clock (newest interval + 15 min)
    Snapshot = 'MDMS-JW-20261202-0300-SNAP'; Clock = '2026-12-02T10:00:00Z'; SnapshotQueries = 0 }
}
function global:az {
  $line = $args -join ' '
  $global:LASTEXITCODE = 0
  if ($line -match '^account show') { return (@{ id = '00000000-0000-0000-0000-000000000001'; tenantId = '00000000-0000-0000-0000-000000000002'; user = @{ type = 'user'; name = 'operator@example.test' } } | ConvertTo-Json) }
  if ($line -match '^account get-access-token') { return 'fake-token' }
  if ($line -match '^resource list .*Microsoft.Fabric/capacities') { return '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Fabric/capacities/fc-test' }
  if ($line -match '^resource list .*Microsoft.EventHub/namespaces') { return '/subscriptions/s/resourceGroups/rg/providers/Microsoft.EventHub/namespaces/evhns-test' }
  if ($line -match '^monitor metrics list') { return '{"value":[{"timeseries":[{"data":[{"total":10}]}]}]}' }
  if ($line -match '^rest --method (\w+) --url https://management.azure.com(\S+)\?api-version') {
    $method, $path = $Matches[1], $Matches[2]
    if ($method -eq 'post') {
      $global:PowerFake.Posts.Add($path)
      if ($path -match '/capacities/fc-test/(suspend|resume)$') { $global:PowerFake.Capacity = @{ suspend = 'Paused'; resume = 'Active' }[$Matches[1]]; if ($Matches[1] -eq 'suspend') { $global:PowerFake.Stream = 'Paused' } }
      if ($path -match '/jobs/caj-(\w+)/(suspend|resume)$') { $global:PowerFake.Jobs[$Matches[1]] = @{ suspend = 'Suspended'; resume = 'Ready' }[$Matches[2]] }
      return '{}'
    }
    if ($path -match '/capacities/fc-test$') { return (@{ properties = @{ state = $global:PowerFake.Capacity } } | ConvertTo-Json) }
    if ($path -match '/providers/Microsoft.App/jobs$') {
      $value = foreach ($k in $global:PowerFake.Jobs.Keys) {
        @{ name = "caj-$k"; id = "/subscriptions/s/resourceGroups/rg-mock/providers/Microsoft.App/jobs/caj-$k"
          properties = @{ environmentId = $envId; runningState = $global:PowerFake.Jobs[$k]
            configuration = @{ scheduleTriggerConfig = @{ cronExpression = '* * * * *' } }
            template = @{ containers = @(@{ name = $k; image = 'img'; env = @(); resources = @{ cpu = 0.5; memory = '1Gi' } }) } } }
      }
      return (@{ value = @($value) } | ConvertTo-Json -Depth 10)
    }
    if ($path -match '/executions$') { return '{"value":[]}' }
  }
  throw "unexpected az call: $line"
}
function global:Invoke-WebRequest {
  param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, [switch]$SkipHttpErrorCheck, $TimeoutSec)
  $content = switch -regex ("$Method $Uri") {
    '^Get .*/workspaces/ws-test/eventstreams$' { @{ value = @(@{ id = 'es1'; displayName = 'es_test' }) } }
    '^Get .*/eventstreams/es1/topology$' { @{ sources = @(@{ name = 'src'; status = $global:PowerFake.Stream }); destinations = @(@{ name = 'dst'; status = $global:PowerFake.Stream }) } }
    '^Post .*/eventstreams/es1/resume$' { $global:PowerFake.Posts.Add('eventstream/es1/resume:' + [Text.Encoding]::UTF8.GetString($Body)); $global:PowerFake.Stream = 'Running'; @{} }
    default { throw "unexpected request: $Method $Uri" }
  }
  return [pscustomobject]@{ StatusCode = 200; Content = ($content | ConvertTo-Json -Depth 8); Headers = @{} }
}
function global:Invoke-RestMethod {
  param($Method, $Uri, $Headers, $ContentType, $Body, $TimeoutSec)
  # The mock side is catching up with intervals older than 3 days: only an ingestion-time filter sees the new rows.
  $csl = ($Body | ConvertFrom-Json).csl
  if ($csl -match 'CustomerSnapshots') {
    $global:PowerFake.SnapshotQueries++
    return [pscustomobject]@{ Tables = @([pscustomobject]@{ Rows = @(, @($global:PowerFake.Snapshot, $global:PowerFake.Clock)) }) }
  }
  $rows = @()
  if ($csl -notmatch 'intervalStart') { $rows = @(, @((Get-Date).ToUniversalTime().ToString('o'))) }
  return [pscustomobject]@{ Tables = @([pscustomobject]@{ Rows = $rows }) }
}
function global:Start-Sleep { param($Seconds) }

function Invoke-Power([hashtable]$Extra) {
  $env:AMA17_AZURE_DIR = $work
  try {
    & (Join-Path $repo 'infra\scripts\ops\demo-power.ps1') -SubscriptionId '00000000-0000-0000-0000-000000000001' `
      -ExpectedTenantId '00000000-0000-0000-0000-000000000002' -ExpectedAccount 'operator@example.test' -Env unittest @Extra *>&1 | Out-String
  } finally { Remove-Item Env:AMA17_AZURE_DIR -ErrorAction SilentlyContinue }
}
function Invoke-PowerResult([hashtable]$Extra) {
  # Output and whether the script failed (the output written before a throw is kept).
  $lines = [System.Collections.Generic.List[string]]::new()
  $failed = $false
  $env:AMA17_AZURE_DIR = $work
  try {
    & (Join-Path $repo 'infra\scripts\ops\demo-power.ps1') -SubscriptionId '00000000-0000-0000-0000-000000000001' `
      -ExpectedTenantId '00000000-0000-0000-0000-000000000002' -ExpectedAccount 'operator@example.test' -Env unittest @Extra *>&1 |
      ForEach-Object { $lines.Add([string]$_) }
  } catch { $failed = $true; $lines.Add("THROW $($_.Exception.Message)") } finally { Remove-Item Env:AMA17_AZURE_DIR -ErrorAction SilentlyContinue }
  return [pscustomobject]@{ Out = ($lines -join "`n"); Failed = $failed }
}

try {
  Reset-Power 'Active' 'Ready'
  $out = Invoke-Power @{ Action = 'Stop'; Plan = $true }
  Assert-True ($global:PowerFake.Posts.Count -eq 0 -and $out -match 'SUSPEND  job caj-metersim' -and $out -match 'PAUSE    Fabric capacity fc-test') '-Plan -Action Stop shows the steps and changes nothing'
  Invoke-Power @{ Action = 'Stop' } | Out-Null
  $posts = @($global:PowerFake.Posts)
  Assert-True ($posts.Count -eq 5 -and $posts[-1] -match '/capacities/fc-test/suspend$' -and -not @($posts[0..3] | Where-Object { $_ -notmatch '/jobs/caj-\w+/suspend$' }).Count) 'Stop suspends the four mock jobs, then pauses the capacity'
  $global:PowerFake.Posts.Clear()
  Invoke-Power @{ Action = 'Stop' } | Out-Null
  Assert-True ($global:PowerFake.Posts.Count -eq 0) 'Stop again changes nothing (idempotent)'
  $out = Invoke-Power @{ Verify = $true }
  Assert-True ($out -match 'OK  the capacity and the mock jobs are all stopped') '-Verify reports the stopped state'
  Assert-True ($global:PowerFake.SnapshotQueries -eq 0 -and $out -notmatch 'customer snapshot') '-Verify while stopped does not check the customer snapshot (T-97)'
  $global:PowerFake.Snapshot = 'MDMS-JW-20261116-0900-SNAP'  # custpush stopped since 11-16 (T-95)
  $global:PowerFake.Clock = '2026-12-01T16:30:00Z'
  $started = Invoke-PowerResult @{ Action = 'Start'; CheckMinutes = 15 }
  Assert-True (-not $started.Failed -and $started.Out -match 'WARN customer snapshot MDMS-JW-20261116-0900-SNAP .*15\.3 days behind' -and $started.Out -match 'Send-CustomerSnapshot') "Start only warns about an old customer snapshot while catching up (T-97)"
  $posts = @($global:PowerFake.Posts)
  Assert-True ($posts.Count -eq 6 -and $posts[0] -match '/capacities/fc-test/resume$' -and $posts[1] -match '(?s)^eventstream/es1/resume:.*WhenLastStopped' -and -not @($posts[2..5] | Where-Object { $_ -notmatch '/jobs/caj-\w+/resume$' }).Count) 'Start resumes the capacity, activates the paused eventstream from where it stopped, then the four mock jobs'
  $old = Invoke-PowerResult @{ Verify = $true }
  Assert-True ($old.Failed -and $old.Out -match 'NG  customer snapshot MDMS-JW-20261116-0900-SNAP' -and $old.Out -match 'custpush' -and $old.Out -match 'demo-daily\.ps1') '-Verify fails on a customer snapshot 15 days behind the data clock and says what to do (T-97)'
  $global:PowerFake.Snapshot = 'MDMS-JW-20261125-1630-SNAP'  # exactly 6 days: the limit
  $old = Invoke-PowerResult @{ Verify = $true }
  Assert-True ($old.Failed -and $old.Out -match 'NG  customer snapshot .* 6 days behind') '-Verify fails at 6 days (REMINDER_DAYS - NOTICE_MAX_DAYS - 1)'
  $global:PowerFake.Snapshot = 'MDMS-JW-20261125-1645-SNAP'  # 5.99 days
  $global:PowerFake.SnapshotQueries = 0
  $out = Invoke-Power @{ Verify = $true }
  Assert-True ($out -match 'OK  the capacity and the mock jobs are all running' -and $out -match 'OK  eventstream sources and destinations: es_test/src Running, es_test/dst Running' -and $out -match 'OK  Event Hubs messages read out' -and $out -match 'OK  latest Eventhouse ingestion') '-Verify after Start: running, eventstream active and reception resumed (also while catching up with old intervals)'
  Assert-True ($global:PowerFake.SnapshotQueries -eq 1 -and $out -match 'OK  customer snapshot MDMS-JW-20261125-1645-SNAP .* 6 days behind') '-Verify passes a customer snapshot less than 6 days behind the data clock (T-97)'
  $global:PowerFake.Stream = 'Paused'
  $failed = $false
  try { Invoke-Power @{ Verify = $true } | Out-Null } catch { $failed = $true }
  Assert-True $failed '-Verify fails while the eventstream is paused'
  $global:PowerFake.Stream = 'Running'
  $global:PowerFake.Jobs['hespush'] = 'Suspended'
  $failed = $false
  try { Invoke-Power @{ Verify = $true } | Out-Null } catch { $failed = $true }
  Assert-True $failed '-Verify fails on a mixed state'
} finally {
  Remove-Item Function:\global:az, Function:\global:Invoke-WebRequest, Function:\global:Invoke-RestMethod, Function:\global:Start-Sleep -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
}
Write-Host "PASS $count tests"
