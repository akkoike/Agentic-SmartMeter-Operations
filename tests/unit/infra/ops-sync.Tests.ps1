[CmdletBinding()]
param()
# T-99: the wait of Send-CustomerSnapshot (infra/scripts/lib/ops-common.ps1; demo-reset.ps1 step ④) synchronizes the SQL
# analytics endpoint (refreshMetadata) before each read, retries a transient read failure (SqlException, as on
# 2026-12-02 when the endpoint still pointed at the Parquet files nb_reset replaced) within its limit, and stops at the
# limit or on a failure that is not transient. Fakes only: no Azure, no Fabric, no SQL.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$count = 0
function Assert-True([bool]$Condition, [string]$Name) { if (-not $Condition) { throw "FAIL $Name" }; Write-Host "PASS $Name"; $script:count++ }

if (-not ('Ama17Fake.SqlException' -as [type])) {
  Add-Type -TypeDefinition 'namespace Ama17Fake { public class SqlException : System.Exception { public SqlException(string m) : base(m) {} } }'
}

. (Join-Path $repo 'infra\scripts\lib\ops-common.ps1')

# Fakes defined after the dot-source replace the helpers that call Azure, Fabric and SQL.
$global:Clock = [datetime]'2026-12-02T02:00:00Z'
$global:Fake = $null
function global:Get-Date { $global:Clock }
function global:Start-Sleep { param($Seconds) $global:Clock = $global:Clock.AddSeconds($Seconds) }
function Start-JobCommand { param($Job, $Command, $Arguments) 'exec-1' }
function Wait-JobExecution { param($Job, $Execution) 'Succeeded' }
function Get-FabricToken { 'fabric-token' }
function Invoke-FabricApi {
  param($Token, $Method, $Path, $Body, [switch]$Raw)
  $global:Fake.Calls.Add("$Method $Path")
  if ($Path -match '/lakehouses$') {
    return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'lh_test'; properties = [pscustomobject]@{ sqlEndpointProperties = [pscustomobject]@{ id = 'sql-1' } } }) }
  }
  if ($Path -match '/sqlEndpoints/sql-1/refreshMetadata$') {
    if ($global:Fake.RefreshFails) { throw 'Fabric Post refreshMetadata failed: HTTP 400 LockConflict' }
    return [pscustomobject]@{ value = @([pscustomobject]@{ tableName = 'bronze_raw'; status = 'Success' }, [pscustomobject]@{ tableName = 'gold_energy_balance'; status = 'NotRun' }) }
  }
  throw "unexpected Fabric call $Method $Path"
}
function Get-CustomerSync {
  param($FabricInfo)
  $global:Fake.Calls.Add('READ bronze_raw')
  $next = $global:Fake.Reads[[math]::Min($global:Fake.Read, $global:Fake.Reads.Count - 1)]
  $global:Fake.Read++
  if ($next -eq 'sql') { throw [Ama17Fake.SqlException]::new("Failed to complete the command because the underlying location does not exist. Underlying data description: table 'dbo.bronze_raw'") }
  if ($next -eq 'auth') { throw 'Cannot get an access token (az login first).' }
  return [pscustomobject]@{ SnapshotId = 'S-1'; Parts = 4; PartCount = 4; BronzeParts = $(if ($next -eq 'partial') { 2 } else { 4 }); At = '' }
}

function Invoke-Send([string[]]$Reads, [switch]$RefreshFails) {
  $global:Clock = [datetime]'2026-12-02T02:00:00Z'
  $global:Fake = @{ Reads = $Reads; Read = 0; RefreshFails = [bool]$RefreshFails; Calls = [System.Collections.Generic.List[string]]::new() }
  $info = [pscustomobject]@{ workspaceId = 'ws-1'; lakehouseDatabase = 'lh_test' }
  $job = [pscustomobject]@{ Name = 'caj-custpush' }
  $script:result = $null; $script:failure = $null
  $out = & { try { $script:result = Send-CustomerSnapshot -Job $job -FabricInfo $info -SyncMinutes 20 } catch { $script:failure = $_.Exception.Message } } *>&1 | Out-String
  return [pscustomobject]@{ Result = $script:result; Failure = $script:failure; Output = $out; Calls = @($global:Fake.Calls); Minutes = ($global:Clock - [datetime]'2026-12-02T02:00:00Z').TotalMinutes }
}

try {
  # ---- classification of read failures -------------------------------------------------------------------------------
  $sqlError = try { throw [Ama17Fake.SqlException]::new('x') } catch { $_ }
  $wrapped = try { throw [System.Management.Automation.MethodInvocationException]::new('Exception calling "ExecuteScalar"', [Ama17Fake.SqlException]::new('x')) } catch { $_ }
  $other = try { throw 'Cannot get an access token.' } catch { $_ }
  Assert-True ((Test-TransientSqlRead $sqlError) -and (Test-TransientSqlRead $wrapped)) 'a SqlException (also wrapped by the method call) is transient'
  Assert-True (-not (Test-TransientSqlRead $other)) 'any other failure is not transient'

  # ---- the wait ----------------------------------------------------------------------------------------------------------
  $r = Invoke-Send @('ok')
  Assert-True (-not $r.Failure -and $r.Result.BronzeParts -eq 4 -and $r.Minutes -ge 20) "all parts after the minimum wait ($($r.Minutes) min)"
  $first = [array]::IndexOf($r.Calls, 'Post workspaces/ws-1/sqlEndpoints/sql-1/refreshMetadata')
  Assert-True ($first -ge 0 -and $first -lt [array]::IndexOf($r.Calls, 'READ bronze_raw')) 'refreshMetadata runs before the first read'
  Assert-True (@($r.Calls | Where-Object { $_ -match '/lakehouses$' }).Count -eq 1) 'the SQL endpoint ID is looked up once'
  Assert-True ($r.Output -match 'SYNC +refreshMetadata: NotRun 1, Success 1') 'the refresh result is shown'

  $r = Invoke-Send @('sql', 'sql', 'ok')
  Assert-True (-not $r.Failure -and $r.Result.BronzeParts -eq 4) "a transient read failure is retried and the wait ends normally ($($r.Failure))"
  Assert-True (@([regex]::Matches($r.Output, 'RETRY +reading bronze_raw')).Count -eq 2 -and $r.Output -match 'underlying location does not exist') 'one line per failed read'

  $r = Invoke-Send @('ok', 'ok', 'ok', 'ok', 'ok', 'ok', 'ok', 'ok', 'ok', 'sql', 'ok')
  Assert-True (-not $r.Failure) 'a failure after the parts are visible does not stop the wait'

  $r = Invoke-Send @('sql')
  Assert-True ($r.Failure -match 'Cannot read bronze_raw through the SQL analytics endpoint after 60 min' -and $r.Minutes -ge 60 -and $r.Minutes -le 62) "a read that keeps failing stops at the limit ($($r.Failure))"

  $r = Invoke-Send @('partial')
  Assert-True ($r.Failure -match 'bronze_raw shows 2/4 parts after 60 min') 'missing parts still stop at the limit'

  $r = Invoke-Send @('auth')
  Assert-True ($r.Failure -match 'az login' -and $r.Minutes -le 2) 'a failure that is not transient stops at once'

  $r = Invoke-Send @('ok') -RefreshFails
  Assert-True (-not $r.Failure -and $r.Output -match 'WARN +refreshMetadata failed: .*LockConflict') 'a failed refresh is shown and the wait goes on'
} finally {
  Remove-Item Function:\global:Get-Date, Function:\global:Start-Sleep -ErrorAction SilentlyContinue
  Remove-Variable -Name Clock, Fake -Scope Global -ErrorAction SilentlyContinue
}
Write-Host "PASS $count tests"
