# Shared helpers of the operations scripts in infra/scripts/ops (T-33). Dot-source this file. Names and IDs come from
# .azure/<env>/outputs.json and fabric.json (Git-ignored) or from parameters; nothing environment-specific is written
# here. No helper prints, returns in text or writes a key or a token.

$script:AmaRepo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$script:OpsFailed = $false
$script:JobsApi = '2026-07-01'  # Microsoft.App/jobs: suspend and resume (Jobs_Suspend, Jobs_Resume)
$script:CapacityApi = '2023-11-01'  # Microsoft.Fabric/capacities: suspend and resume
. (Join-Path $PSScriptRoot 'demo-billing.ps1')  # ConvertFrom-AmaSnapshotId (T-97)

function Assert-AmaContext {
  # Stops unless the Azure CLI signed-in context is the approved subscription, tenant and user account (read only).
  param([Parameter(Mandatory)][guid]$SubscriptionId, [Parameter(Mandatory)][guid]$ExpectedTenantId,
    [Parameter(Mandatory)][string]$ExpectedAccount)
  $json = az account show --subscription $SubscriptionId --output json --only-show-errors
  if ($LASTEXITCODE -ne 0 -or -not $json) { throw 'Cannot read the Azure CLI context (az login first).' }
  $account = $json | ConvertFrom-Json
  if ($account.id -ne $SubscriptionId.ToString() -or $account.tenantId -ne $ExpectedTenantId.ToString() -or
    $account.user.type -ne 'user' -or $account.user.name -ne $ExpectedAccount) {
    throw 'Azure CLI context does not match the approved subscription, tenant and user account. No changes made.'
  }
  Write-Host "CONTEXT subscription=$SubscriptionId tenant=$ExpectedTenantId account=$($account.user.name)"
}

function Read-AmaJson {
  # .azure/<env>/<file> as an object; throws with the step that writes it when missing.
  param([Parameter(Mandatory)][string]$Env, [Parameter(Mandatory)][string]$File, [string]$Repo = $script:AmaRepo)
  # AMA17_AZURE_DIR points the unit tests to their own outputs; otherwise .azure/ of the repository.
  $root = if ($env:AMA17_AZURE_DIR) { $env:AMA17_AZURE_DIR } else { Join-Path $Repo '.azure' }
  $path = Join-Path $root "$Env\$File"
  if (-not (Test-Path -LiteralPath $path)) {
    $by = if ($File -eq 'fabric.json') { 'infra/scripts/postdeploy/3e-fabric-endpoints.ps1' } else { 'infra/scripts/3a-deploy.ps1' }
    throw "$path is missing; run $by first."
  }
  return Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
}

function Get-AmaValue {
  # A required property of the outputs (or fabric.json), unless the parameter value is given.
  param([object]$Source, [Parameter(Mandatory)][string]$Name, [string]$Override = '')
  if ($Override) { return $Override }
  if ($null -eq $Source -or -not $Source.PSObject.Properties[$Name] -or -not [string]$Source.$Name) {
    throw "$Name is missing in the deployment outputs; pass it as a parameter or deploy first."
  }
  return [string]$Source.$Name
}

function Get-ResourceGroupOf {
  param([Parameter(Mandatory)][string]$ResourceId)
  $parts = $ResourceId -split '/'
  $i = [array]::IndexOf(($parts | ForEach-Object { $_.ToLowerInvariant() }), 'resourcegroups')
  if ($i -lt 0 -or $i + 1 -ge $parts.Count) { throw "Not a resource ID: $ResourceId" }
  return $parts[$i + 1]
}

function Get-FloorInterval {
  # Start of the 15-minute interval holding the UTC time (the data clock of the mock and the generator).
  param([Parameter(Mandatory)][datetime]$Utc)
  $t = $Utc.ToUniversalTime()
  return [datetime]::new($t.Year, $t.Month, $t.Day, $t.Hour, $t.Minute - ($t.Minute % 15), 0, [DateTimeKind]::Utc)
}

function Write-Check {
  param([bool]$Ok, [string]$Message)
  if ($Ok) { Write-Host "OK  $Message" } else { Write-Host "NG  $Message"; $script:OpsFailed = $true }
}

function Invoke-ArmJson {
  # az rest against Azure Resource Manager; returns the parsed body ($null for an empty body or a 404 with -AllowNotFound).
  param([Parameter(Mandatory)][ValidateSet('get', 'post', 'put', 'patch')][string]$Method, [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$ApiVersion, [switch]$AllowNotFound)
  $url = "https://management.azure.com$Path`?api-version=$ApiVersion"
  $output = az rest --method $Method --url $url --only-show-errors 2>&1
  if ($LASTEXITCODE -ne 0) {
    $text = ($output | Out-String)
    if ($AllowNotFound -and $text -match 'NotFound|404') { return $null }
    throw "ARM $Method $Path failed: $($text.Trim())"
  }
  $body = ($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | Out-String).Trim()
  if ($body) { return $body | ConvertFrom-Json -DateKind String }
  return $null
}

function Get-AmaMockJobs {
  # The mock HES/MDMS jobs of the mock Container Apps environment (outputs: mockEnvironmentId), keyed by their container
  # name (metersim, hespush, hespull, custpush; infra/modules/container-apps.bicep).
  param([Parameter(Mandatory)][guid]$SubscriptionId, [Parameter(Mandatory)][string]$EnvironmentId)
  $group = Get-ResourceGroupOf $EnvironmentId
  $list = Invoke-ArmJson get "/subscriptions/$SubscriptionId/resourceGroups/$group/providers/Microsoft.App/jobs" $script:JobsApi
  $jobs = [ordered]@{}
  foreach ($job in @($list.value | Where-Object { $_.properties.environmentId -eq $EnvironmentId } | Sort-Object name)) {
    $container = @($job.properties.template.containers)[0]
    $cron = if ($job.properties.configuration.PSObject.Properties['scheduleTriggerConfig'] -and $job.properties.configuration.scheduleTriggerConfig) {
      $job.properties.configuration.scheduleTriggerConfig.cronExpression } else { '' }
    $jobs[$container.name] = [pscustomobject]@{
      Key = $container.name; Name = $job.name; Id = $job.id; Group = $group; State = [string]$job.properties.runningState
      Cron = $cron; Image = $container.image; Container = $container
    }
  }
  return $jobs
}

function Get-RunningExecutions {
  param([Parameter(Mandatory)][object]$Job)
  $list = Invoke-ArmJson get "$($Job.Id)/executions" $script:JobsApi -AllowNotFound
  return @(@($list.value) | Where-Object { $_ -and $_.properties.status -in 'Running', 'Processing' })
}

function Wait-JobsIdle {
  # Waits until no execution of the jobs is running (an execution started before a suspension finishes on its own).
  param([Parameter(Mandatory)][object[]]$Jobs, [int]$TimeoutMinutes = 15)
  $started = Get-Date
  foreach ($job in $Jobs) {
    while (@(Get-RunningExecutions $job).Count) {
      if (((Get-Date) - $started).TotalMinutes -gt $TimeoutMinutes) { throw "$($job.Name) still has a running execution after $TimeoutMinutes min." }
      Write-Host "Waiting for the running execution of $($job.Name) ..."
      Start-Sleep -Seconds 15
    }
  }
}

function Start-JobCommand {
  # One execution of a job with another command (same image, settings and identity; nothing changes in the job).
  # Returns the execution name. Environment values are settings, never secrets (container-apps.bicep).
  param([Parameter(Mandatory)][object]$Job, [Parameter(Mandatory)][string[]]$Command, [string[]]$Arguments = @())
  $c = $Job.Container
  $template = @{ containers = @(@{ name = $c.name; image = $c.image; command = $Command; args = $Arguments; env = @($c.env)
        resources = @{ cpu = $c.resources.cpu; memory = $c.resources.memory } }) }
  $file = Join-Path ([IO.Path]::GetTempPath()) "ama17-job-$([guid]::NewGuid().ToString('n')).json"
  try {
    Set-Content -LiteralPath $file -Value ($template | ConvertTo-Json -Depth 10) -Encoding utf8
    $output = az rest --method post --url "https://management.azure.com$($Job.Id)/start?api-version=$script:JobsApi" --body "@$file" --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Cannot start $($Job.Name): $(($output | Out-String).Trim())" }
  } finally { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
  $text = ($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | Out-String).Trim()
  $answer = if ($text) { $text | ConvertFrom-Json } else { $null }
  if ($answer -and $answer.PSObject.Properties['name'] -and $answer.name) { return [string]$answer.name }
  Start-Sleep -Seconds 10  # 202 without a body: the newest execution is this one
  $list = Invoke-ArmJson get "$($Job.Id)/executions" $script:JobsApi
  return [string](@($list.value) | Sort-Object { [string]$_.properties.startTime } -Descending | Select-Object -First 1).name
}

function Wait-JobExecution {
  param([Parameter(Mandatory)][object]$Job, [Parameter(Mandatory)][string]$Execution, [int]$TimeoutMinutes = 20)
  $started = Get-Date
  do {
    Start-Sleep -Seconds 15
    $state = Invoke-ArmJson get "$($Job.Id)/executions/$Execution" $script:JobsApi -AllowNotFound
    $status = if ($state) { [string]$state.properties.status } else { 'Unknown' }
  } while ($status -in 'Running', 'Processing', 'Unknown' -and ((Get-Date) - $started).TotalMinutes -lt $TimeoutMinutes)
  return $status
}

function Get-CustomerSync {
  # Newest customer snapshot in the Eventhouse and how many of its parts the SQL analytics endpoint shows in bronze_raw.
  param([Parameter(Mandatory)][object]$FabricInfo)
  $kusto = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
  $body = @{ db = $FabricInfo.eventhouseDatabase; csl = 'CustomerSnapshots | summarize parts = dcount(partNumber), partCount = max(partCount), at = max(ingestedAt) by snapshotId | top 1 by at desc' } | ConvertTo-Json
  $row = (Invoke-RestMethod -Method Post -Uri "$($FabricInfo.eventhouseUri)/v1/rest/query" -Headers @{ Authorization = 'Bearer ' + $kusto } -ContentType 'application/json' -Body $body).Tables[0].Rows[0]
  $connection = [System.Data.SqlClient.SqlConnection]::new("Server=$($FabricInfo.lakehouseSqlEndpoint),1433;Database=$($FabricInfo.lakehouseDatabase);Encrypt=True;Connect Timeout=60")
  $connection.AccessToken = az account get-access-token --resource https://database.windows.net --query accessToken -o tsv --only-show-errors
  $connection.Open()
  try {
    $command = $connection.CreateCommand()
    $command.CommandText = 'SELECT COUNT(DISTINCT partNumber) FROM bronze_raw WHERE dataType = ''customers'' AND snapshotId = @id'
    [void]$command.Parameters.AddWithValue('@id', [string]$row[0])
    $command.CommandTimeout = 180
    $bronze = [long]$command.ExecuteScalar()
  } finally { $connection.Close() }
  return [pscustomobject]@{ SnapshotId = [string]$row[0]; Parts = [long]$row[1]; PartCount = [long]$row[2]; BronzeParts = $bronze; At = $row[3] }
}

# T-97: the mock side sets lastNoticeAt of a customer with arrears 1 to NOTICE_MAX_DAYS days before the data day of the
# snapshot (src/mock/ama17_mock/push.py), so a snapshot keeps them inside the A-05 reminder interval (REMINDER_DAYS) only
# while the data clock is less than REMINDER_DAYS - NOTICE_MAX_DAYS - 1 = 14 - 7 - 1 = 6 days past its data time. After
# a longer stop (custpush suspended) the first pl_daily would remind every customer with arrears (T-95: 248, of which 220
# were left by the daily limit). tests/unit/mock/test_push.py checks that this value agrees with push.py.
$script:CustomerSnapshotMaxAgeDays = 6

function Get-CustomerSnapshotAge {
  # Data time of the newest customer snapshot in the Eventhouse (from its ID, MDMS-JW-yyyyMMdd-HHmm-SNAP) and the data
  # clock (end of the newest interval in Readings, as nb_run_agent's daily data time). Read-only; throws when unreadable.
  param([Parameter(Mandatory)][object]$FabricInfo)
  $kusto = az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv --only-show-errors
  $csl = 'let clock = toscalar(Readings | summarize max(intervalStart)); ' +
    'CustomerSnapshots | summarize at = max(ingestedAt) by snapshotId | top 1 by at desc | project snapshotId, clock = clock + 15m'
  $body = @{ db = $FabricInfo.eventhouseDatabase; csl = $csl } | ConvertTo-Json
  $rows = @((Invoke-RestMethod -Method Post -Uri "$($FabricInfo.eventhouseUri)/v1/rest/query" -Headers @{ Authorization = 'Bearer ' + $kusto } -ContentType 'application/json' -Body $body -TimeoutSec 120).Tables[0].Rows)
  if (-not $rows -or -not $rows[0] -or -not $rows[0][0]) { throw 'no customer snapshot in the Eventhouse' }
  if (-not $rows[0][1]) { throw 'no readings in the Eventhouse (data clock unknown)' }
  $dataTime = ConvertFrom-AmaSnapshotId ([string]$rows[0][0])
  $clock = ([datetime]$rows[0][1]).ToUniversalTime()
  return [pscustomobject]@{ SnapshotId = [string]$rows[0][0]; DataTime = $dataTime; Clock = $clock; Age = $clock - $dataTime }
}

function Test-CustomerSnapshotAge {
  # One check result (Ok, Message) for the age of the newest customer snapshot against the data clock (T-97).
  param([Parameter(Mandatory)][object]$FabricInfo)
  try { $s = Get-CustomerSnapshotAge -FabricInfo $FabricInfo } catch {
    return [pscustomobject]@{ Ok = $false; Message = "customer snapshot age unknown: $(($_.Exception.Message -split "`r?`n")[0])" }
  }
  $days = [math]::Round($s.Age.TotalDays, 1)
  $text = "customer snapshot $($s.SnapshotId) (data time $($s.DataTime.ToString('yyyy-MM-ddTHH:mmZ'))) is $days days behind the data clock $($s.Clock.ToString('yyyy-MM-ddTHH:mmZ')) (limit $script:CustomerSnapshotMaxAgeDays days)"
  if ($s.Age.TotalDays -lt $script:CustomerSnapshotMaxAgeDays) { return [pscustomobject]@{ Ok = $true; Message = $text } }
  return [pscustomobject]@{ Ok = $false
    Message = "$text. The reminders it carries have expired, so the next pl_daily would remind every customer with arrears (A-05). Once the mock side has caught up, send the customers once (custpush: Send-CustomerSnapshot in ops-common.ps1, or demo-reset.ps1), then run the daily processing (demo-daily.ps1)" }
}

function Test-TransientSqlRead {
  # True for a failure of a read through the SQL analytics endpoint that a later poll can get past (T-99): a
  # SqlException (e.g. "the underlying location does not exist ... table 'dbo.bronze_raw'" while the endpoint still points
  # at the Parquet files that nb_reset replaced; the same read succeeded minutes later), a timeout or a dropped
  # connection. Anything else (no sign-in, a wrong name) is not retried.
  param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
  for ($e = $ErrorRecord.Exception; $e; $e = $e.InnerException) {
    if ($e.GetType().Name -eq 'SqlException' -or $e -is [TimeoutException] -or $e -is [System.Net.Http.HttpRequestException] -or
      $e -is [System.IO.IOException]) { return $true }
  }
  return $false
}

function Sync-SqlEndpointMetadata {
  # Best effort (T-99): refreshMetadata of the SQL analytics endpoint of the lakehouse in fabric.json (Fabric REST, as the
  # signed-in operator; followed to the end by Invoke-FabricApi). Never throws: returns Ok, a one-line Summary and the
  # SqlEndpointId to pass on the next call.
  param([Parameter(Mandatory)][object]$FabricInfo, [string]$SqlEndpointId = '')
  try {
    $token = Get-FabricToken
    $ws = [string]$FabricInfo.workspaceId
    if (-not $SqlEndpointId) {
      $lakehouse = @((Invoke-FabricApi -Token $token -Method Get -Path "workspaces/$ws/lakehouses").value |
          Where-Object displayName -eq $FabricInfo.lakehouseDatabase) | Select-Object -First 1
      if (-not $lakehouse) { throw "lakehouse $($FabricInfo.lakehouseDatabase) not found" }
      $SqlEndpointId = [string]$lakehouse.properties.sqlEndpointProperties.id
      if (-not $SqlEndpointId) { throw "lakehouse $($FabricInfo.lakehouseDatabase) has no SQL analytics endpoint ID" }
    }
    $answer = Invoke-FabricApi -Token $token -Method Post -Path "workspaces/$ws/sqlEndpoints/$SqlEndpointId/refreshMetadata" -Body @{}
    $tables = @(if ($answer -and $answer.PSObject.Properties['value']) { $answer.value })
    $counts = ($tables | Group-Object status | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '
    $failed = @($tables | Where-Object status -eq 'Failure' | ForEach-Object { $_.tableName })
    $summary = "refreshMetadata: $(if ($counts) { $counts } else { 'no tables reported' })$(if ($failed) { "; failed: $($failed -join ', ')" })"
    return [pscustomobject]@{ Ok = -not $failed; Summary = $summary; SqlEndpointId = $SqlEndpointId }
  } catch {
    return [pscustomobject]@{ Ok = $false; Summary = "refreshMetadata failed: $(($_.Exception.Message -split "`r?`n")[0])"; SqlEndpointId = $SqlEndpointId }
  }
}

function Send-CustomerSnapshot {
  # One execution of the custpush job (all parts of I-04, with the active scenario applied), then waits at least
  # SyncMinutes (T-37: Bronze lags behind the Eventhouse) and until bronze_raw shows every part of the new snapshot.
  # Before each read the SQL analytics endpoint is synchronized (refreshMetadata, best effort), and a transient failure
  # of the read (Test-TransientSqlRead) is retried on the next round within the same limit (T-99).
  # Run pl_daily (nb_silver) after it, or silver_customers keeps the old snapshot (T-31, T-37).
  param([Parameter(Mandatory)][object]$Job, [Parameter(Mandatory)][object]$FabricInfo, [int]$SyncMinutes = 20)
  $execution = Start-JobCommand -Job $Job -Command @('python', '-m', 'ama17_mock') -Arguments @('custpush')
  $status = Wait-JobExecution -Job $Job -Execution $execution
  if ($status -ne 'Succeeded') { throw "$($Job.Name) $execution ended $status." }
  $sent = Get-Date
  $endpoint = ''
  $lastError = ''
  do {
    Start-Sleep -Seconds 120
    $refresh = Sync-SqlEndpointMetadata -FabricInfo $FabricInfo -SqlEndpointId $endpoint
    $endpoint = $refresh.SqlEndpointId
    Write-Host "$(if ($refresh.Ok) { 'SYNC    ' } else { 'WARN    ' }) $($refresh.Summary)"
    try {
      $sync = Get-CustomerSync -FabricInfo $FabricInfo
      $lastError = ''
      Write-Host "Snapshot $($sync.SnapshotId): Eventhouse $($sync.Parts)/$($sync.PartCount) parts, bronze_raw (SQL endpoint) $($sync.BronzeParts)"
    } catch {
      if (-not (Test-TransientSqlRead $_)) { throw }
      $sync = $null
      $lastError = ($_.Exception.Message -split "`r?`n")[0]
      Write-Host "RETRY    reading bronze_raw through the SQL analytics endpoint failed; next try in 2 min: $lastError"
    }
    $minutes = ((Get-Date) - $sent).TotalMinutes
  } while ((-not $sync -or $minutes -lt $SyncMinutes -or $sync.BronzeParts -lt $sync.PartCount -or $sync.Parts -lt $sync.PartCount) -and $minutes -lt $SyncMinutes + 40)
  if (-not $sync) { throw "Cannot read bronze_raw through the SQL analytics endpoint after $([math]::Round($minutes)) min: $lastError" }
  if ($sync.BronzeParts -lt $sync.PartCount) { throw "bronze_raw shows $($sync.BronzeParts)/$($sync.PartCount) parts after $([math]::Round($minutes)) min; run demo-daily.ps1 once it does." }
  return $sync
}

function Get-FabricToken {
  $token = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv --only-show-errors
  if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Cannot get a Fabric token.' }
  return $token
}

function Invoke-FabricApi {
  # Fabric REST v1. Long-running operations (202) are followed to the end. Errors carry the response body, which never
  # echoes request credentials.
  param([Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Path,
    [object]$Body, [switch]$Raw)
  $request = @{ Uri = "https://api.fabric.microsoft.com/v1/$Path"; Method = $Method; Headers = @{ Authorization = 'Bearer ' + $Token }
    SkipHttpErrorCheck = $true; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 30)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  if ($Raw) { return $response }
  $status = [int]$response.StatusCode
  if ($status -eq 202) {
    $location = [string]$response.Headers['Location']
    for ($i = 0; $i -lt 120 -and $location; $i++) {
      Start-Sleep -Seconds 5
      $poll = Invoke-WebRequest -Uri $location -Headers @{ Authorization = 'Bearer ' + $Token } -SkipHttpErrorCheck
      $state = ([string]$poll.Content | ConvertFrom-Json -ErrorAction SilentlyContinue)
      if ($state -and $state.PSObject.Properties['status'] -and $state.status -in 'Succeeded', 'Failed') {
        if ($state.status -eq 'Failed') { throw "Fabric $Method $Path failed: $($poll.Content)" }
        # Operations with a result (e.g. getDefinition) return it at <operation>/result (Fabric: Get Operation Result).
        $result = Invoke-WebRequest -Uri "$($location.TrimEnd('/'))/result" -Headers @{ Authorization = 'Bearer ' + $Token } -SkipHttpErrorCheck
        if ([int]$result.StatusCode -eq 200 -and [string]$result.Content) { return [string]$result.Content | ConvertFrom-Json -DateKind String }
        return $state
      }
    }
    throw "Fabric $Method $Path did not finish in time"
  }
  if ($status -ge 300) { throw "Fabric $Method $Path failed: HTTP $status $($response.Content)" }
  $text = [string]$response.Content
  if ($text) { return $text | ConvertFrom-Json -DateKind String }
}

function Wait-FabricJob {
  # Polls a Fabric job instance (Location of a jobs/instances call) until it ends; a poll without a status keeps waiting.
  param([Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$Location, [int]$TimeoutMinutes = 60)
  $started = Get-Date
  do {
    Start-Sleep -Seconds 20
    # A token taken at the start can expire during a long job; a 401 has no status and would be read as InProgress
    # until the timeout (pl_daily on 2026-11-09). The CLI returns its cached token until it is close to expiry.
    $Token = Get-FabricToken
    $state = ([string](Invoke-WebRequest -Uri $Location -Headers @{ Authorization = 'Bearer ' + $Token } -SkipHttpErrorCheck).Content |
        ConvertFrom-Json -DateKind String -ErrorAction SilentlyContinue)
    if (-not $state -or -not $state.PSObject.Properties['status']) { $state = [pscustomobject]@{ status = 'InProgress'; failureReason = $null } }
  } while ($state.status -in 'NotStarted', 'InProgress' -and ((Get-Date) - $started).TotalMinutes -lt $TimeoutMinutes)
  return [pscustomobject]@{ Status = $state.status; Minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1); Failure = $state.failureReason }
}

function Get-EventHubMessages {
  # Total of an Event Hubs metric (IncomingMessages, OutgoingMessages) for the hub over [Start, End) UTC.
  param([Parameter(Mandatory)][string]$NamespaceId, [Parameter(Mandatory)][string]$Hub, [Parameter(Mandatory)][string]$Metric,
    [Parameter(Mandatory)][datetime]$Start, [Parameter(Mandatory)][datetime]$End, [Parameter(Mandatory)][guid]$SubscriptionId)
  $json = az monitor metrics list --resource $NamespaceId --metric $Metric --interval PT1M --aggregation Total --filter "EntityName eq '$Hub'" `
    --start-time $Start.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:00Z') --end-time $End.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:00Z') `
    --subscription $SubscriptionId --output json --only-show-errors 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $json) { return 0.0 }
  $data = @(($json | ConvertFrom-Json).value | ForEach-Object { $_.timeseries } | ForEach-Object { $_.data })
  return [double](($data | Where-Object { $_ -and $_.PSObject.Properties['total'] -and $null -ne $_.total } | Measure-Object total -Sum).Sum)
}
