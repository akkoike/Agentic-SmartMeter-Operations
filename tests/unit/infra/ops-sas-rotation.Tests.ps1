[CmdletBinding()]
param()
# T-33 (04 D-55 (d)(e)): evh-sas-rotate.ps1 rotates the Listen-only rule's keys in the order ① renew the unused key,
# ② put it into the Fabric connection, ③ check reading, ④ renew the other key, and never shows, prints or writes a key:
# az, Fabric and Azure Monitor are replaced by fakes, every output stream and a transcript are captured, and the temp
# folder is scanned for the fake key values.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$script = Join-Path $repo 'infra\scripts\ops\evh-sas-rotate.ps1'
$count = 0
function Assert-True([bool]$Condition, [string]$Name) { if (-not $Condition) { throw "FAIL $Name" }; Write-Host "PASS $Name"; $script:count++ }

$work = Join-Path ([IO.Path]::GetTempPath()) "ama17-sas-test-$([guid]::NewGuid().ToString('n'))"
New-Item -ItemType Directory -Path (Join-Path $work 'azure\unittest'), (Join-Path $work 'tmp') | Out-Null
@{ rxEventHubsNamespace = 'evhns-test'; rxEventHubName = 'evh-test'; rxEventHubListenRuleName = 'sas-test-listen' } |
  ConvertTo-Json | Set-Content (Join-Path $work 'azure\unittest\outputs.json')
@{ workspaceId = '11111111-1111-1111-1111-111111111111' } | ConvertTo-Json | Set-Content (Join-Path $work 'azure\unittest\fabric.json')
$context = @{ SubscriptionId = '00000000-0000-0000-0000-000000000001'; ExpectedTenantId = '00000000-0000-0000-0000-000000000002'
  ExpectedAccount = 'operator@example.test'; Env = 'unittest'; ConnectionName = 'conn-test-evh' }
$connectionId = '22222222-2222-2222-2222-222222222222'

function Reset-Fake([string]$Mode = 'ok') {
  $global:SasFake = @{
    Mode = $Mode; Calls = [System.Collections.Generic.List[string]]::new(); Web = [System.Collections.Generic.List[object]]::new()
    Keys = @{ PrimaryKey = 'FAKE-PRIMARY-0000'; SecondaryKey = 'FAKE-SECONDARY-0000' }; Generation = 0
    Connection = 'FAKE-PRIMARY-0000'; ConnectionId = $connectionId
  }
}
function global:az {
  $line = $args -join ' '
  $global:SasFake.Calls.Add($line)
  $global:LASTEXITCODE = 0
  switch -regex ($line) {
    '^account show' { return (@{ id = '00000000-0000-0000-0000-000000000001'; tenantId = '00000000-0000-0000-0000-000000000002'; user = @{ type = 'user'; name = 'operator@example.test' } } | ConvertTo-Json) }
    '^account get-access-token' { return 'fake-token' }
    '^resource list' { return '/subscriptions/x/resourceGroups/rg-test/providers/Microsoft.EventHub/namespaces/evhns-test' }
    'authorization-rule keys renew' {
      $key = ($args[[array]::IndexOf($args, '--key') + 1])
      $global:SasFake.Generation++
      $global:SasFake.Keys[$key] = "FAKE-$($key.ToUpper())-$($global:SasFake.Generation)$('X' * 20)"
      if ($line -notmatch '--output none') { return ($global:SasFake.Keys | ConvertTo-Json) }  # the CLI prints the keys otherwise
      return
    }
    'authorization-rule keys list' {
      $query = $args[[array]::IndexOf($args, '--query') + 1]
      if ($query -eq 'primaryKey') { return $global:SasFake.Keys.PrimaryKey } elseif ($query -eq 'secondaryKey') { return $global:SasFake.Keys.SecondaryKey }
      return ($global:SasFake.Keys | ConvertTo-Json)
    }
    'authorization-rule show' { return '["Listen"]' }
    '^monitor metrics list' {
      # Reading works only while the connection holds a current key; with a stale key the client gets errors
      # (2026-11-07: "invalidsignature", about 700 UserErrors per 5 minutes).
      $reading = $global:SasFake.Connection -in $global:SasFake.Keys.Values
      $metric = $args[[array]::IndexOf($args, '--metric') + 1]
      $total = if ($metric -eq 'UserErrors') { $(if ($reading) { 0 } else { 700 }) } else { $(if ($reading) { 42 } else { 0 }) }
      return (@{ value = @(@{ timeseries = @(@{ data = @(@{ total = $total }) }) }) } | ConvertTo-Json -Depth 8)
    }
    default { throw "unexpected az call: $line" }
  }
}
function global:Invoke-WebRequest {
  param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, [switch]$SkipHttpErrorCheck, $TimeoutSec)
  $text = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { [string]$Body }
  $global:SasFake.Web.Add([pscustomobject]@{ Uri = [string]$Uri; Method = [string]$Method; Body = $text })
  $content = switch -regex ("$Method $Uri") {
    '^Get .*/v1/connections$' { @{ value = @(@{ id = $global:SasFake.ConnectionId; displayName = 'conn-test-evh admin'
            connectionDetails = @{ type = 'EventHub'; path = 'evhns-test.servicebus.windows.net;evh-test' }; credentialDetails = @{ credentialType = 'Basic' } }) } }
    '^Patch .*/v1/connections/' {
      if ($global:SasFake.Mode -eq 'refuse') { return [pscustomobject]@{ StatusCode = 400; Content = '{"errorCode":"SkipTestConnectionNotSupported"}'; Headers = @{} } }
      $global:SasFake.Connection = ($text | ConvertFrom-Json).credentialDetails.credentials.password
      @{ id = $global:SasFake.ConnectionId }
    }
    '/eventstreams$' { @{ value = @(@{ id = 'es1'; displayName = 'es_test' }) } }
    '/topology$' { @{ sources = @(@{ name = 'src'; status = 'Running'; properties = @{ dataConnectionId = $global:SasFake.ConnectionId } }) } }
    default { throw "unexpected request: $Method $Uri" }
  }
  return [pscustomobject]@{ StatusCode = 200; Content = ($content | ConvertTo-Json -Depth 8); Headers = @{} }
}
function global:Start-Sleep { param($Seconds, $Milliseconds) }

function Invoke-Rotation([hashtable]$Extra) {
  # The fakes answer at once, so the settle time after a key change is not waited for here.
  if (-not $Extra.ContainsKey('SettleMinutes')) { $Extra.SettleMinutes = 0 }
  if (-not $Extra.ContainsKey('CheckMinutes')) { $Extra.CheckMinutes = 1 }
  $transcript = Join-Path $work "transcript-$([guid]::NewGuid().ToString('n')).txt"
  $env:AMA17_AZURE_DIR = Join-Path $work 'azure'
  $savedTemp = $env:TEMP, $env:TMP
  $env:TEMP = $env:TMP = Join-Path $work 'tmp'
  Start-Transcript -LiteralPath $transcript -Force | Out-Null
  $failure = $null
  $collected = [System.Collections.Generic.List[object]]::new()
  try { & $script @context @Extra *>&1 | ForEach-Object { $collected.Add($_) } } catch { $failure = $_ }
  finally {
    Stop-Transcript | Out-Null
    $env:TEMP, $env:TMP = $savedTemp
    Remove-Item Env:AMA17_AZURE_DIR -ErrorAction SilentlyContinue
  }
  $out = ($collected | Out-String) + [string]$failure
  $files = (Get-ChildItem -Recurse -File (Join-Path $work 'tmp') | ForEach-Object { Get-Content -Raw -LiteralPath $_.FullName }) -join "`n"
  return [pscustomobject]@{ Output = $out; Transcript = (Get-Content -Raw -LiteralPath $transcript); Files = $files; Failure = $failure
    Error = (($global:Error | ForEach-Object { $_.ToString() }) -join "`n") }
}
function Assert-NoKey($Result, [string]$Name) {
  $values = @($global:SasFake.Keys.Values) + 'FAKE-PRIMARY-0000', 'FAKE-SECONDARY-0000'
  foreach ($v in $values) {
    foreach ($place in 'Output', 'Transcript', 'Files', 'Error') {
      if (([string]$Result.$place).Contains($v)) { throw "FAIL $Name`: a key value appears in $place" }
    }
  }
  Write-Host "PASS $Name`: no key value in the output streams, the transcript, the errors or the temp folder"
  $script:count++
}

try {
  # Apply: ① renew SecondaryKey, ② connection gets it, ③ reading, ④ renew PrimaryKey, ③ again.
  Reset-Fake
  $global:Error.Clear()
  $r = Invoke-Rotation @{ RenewKey = 'SecondaryKey' }
  if ($r.Failure) { throw "FAIL rotation failed: $($r.Failure)" }
  Assert-NoKey $r 'rotation'
  $calls = @($global:SasFake.Calls)
  $renew = @($calls | Where-Object { $_ -match 'keys renew' })
  Assert-True ($renew.Count -eq 2 -and $renew[0] -match '--key SecondaryKey' -and $renew[1] -match '--key PrimaryKey') '① renews the unused key first and ④ the previous key last'
  Assert-True (-not @($renew | Where-Object { $_ -notmatch '--output none' }).Count) 'every renew runs with --output none (the CLI prints nothing)'
  $list = @($calls | Where-Object { $_ -match 'keys list' })
  Assert-True ($list.Count -eq 1 -and $list[0] -match '--query secondaryKey' -and $list[0] -match '--output tsv') '② reads only the renewed key, as a single value'
  $order = $calls.IndexOf(($calls | Where-Object { $_ -match 'keys list' } | Select-Object -First 1))
  Assert-True ($calls.IndexOf($renew[0]) -lt $order -and $order -lt $calls.IndexOf($renew[1])) '② happens between ① and ④'
  $patch = @($global:SasFake.Web | Where-Object Method -eq 'Patch')
  Assert-True ($patch.Count -eq 1 -and $patch[0].Uri -eq "https://api.fabric.microsoft.com/v1/connections/$connectionId") 'the key is sent once, to the Fabric connection only'
  $sent = $patch[0].Body | ConvertFrom-Json
  Assert-True ($sent.credentialDetails.skipTestConnection -and $sent.credentialDetails.credentials.credentialType -eq 'Basic' -and $sent.credentialDetails.credentials.username -eq 'sas-test-listen') 'the connection update is Basic with the rule name and skips the test connection'
  Assert-True ($global:SasFake.Connection -eq $global:SasFake.Keys.SecondaryKey) 'the connection holds the new secondary key; the old primary key no longer exists'
  Assert-True ($r.Output -match 'RECORD\s+\| \d{4}-\d{2}-\d{2} \| sas-test-listen \|.*success') '⑤ prints the record line for 06-tasks.md'

  # The API refuses the update: stop before ④, so the previous key keeps working.
  Reset-Fake 'refuse'
  $global:Error.Clear()
  $r = Invoke-Rotation @{ RenewKey = 'SecondaryKey' }
  Assert-NoKey $r 'refused update'
  Assert-True ($null -ne $r.Failure -and $r.Output -match 'MANUAL STEP' -and $r.Output -match '-AfterPortalUpdate') 'a refused update stops with the portal steps and the command that finishes ③ ④ ⑤'
  Assert-True (@($global:SasFake.Calls | Where-Object { $_ -match 'keys renew' }).Count -eq 1 -and $global:SasFake.Connection -eq 'FAKE-PRIMARY-0000') 'the key in use is not regenerated when the update fails'

  # The API refused ② and the operator updated the connection in the portal: -AfterPortalUpdate does ③ ④ ⑤ only.
  Reset-Fake
  $global:SasFake.Connection = $global:SasFake.Keys.SecondaryKey  # what the operator typed in the portal
  $global:Error.Clear()
  $r = Invoke-Rotation @{ RenewKey = 'SecondaryKey'; AfterPortalUpdate = $true }
  if ($r.Failure) { throw "FAIL after-portal failed: $($r.Failure)" }
  Assert-NoKey $r 'after the portal update'
  $renew = @($global:SasFake.Calls | Where-Object { $_ -match 'keys renew' })
  Assert-True ($renew.Count -eq 1 -and $renew[0] -match '--key PrimaryKey --output none') '-AfterPortalUpdate regenerates only the previous key (④)'
  Assert-True (-not @($global:SasFake.Calls | Where-Object { $_ -match 'keys list' }).Count -and -not @($global:SasFake.Web | Where-Object Method -eq 'Patch').Count) '-AfterPortalUpdate reads no key and does not call the connection API'
  Assert-True ($r.Output -match 'RECORD.*portal.*success') '-AfterPortalUpdate prints the record line'

  # Emergency: both keys regenerated, then the connection gets the new primary key.
  Reset-Fake
  $global:Error.Clear()
  $r = Invoke-Rotation @{ Emergency = $true }
  if ($r.Failure) { throw "FAIL emergency failed: $($r.Failure)" }
  Assert-NoKey $r 'emergency'
  $renew = @($global:SasFake.Calls | Where-Object { $_ -match 'keys renew' })
  Assert-True ($renew.Count -eq 2 -and $global:SasFake.Connection -eq $global:SasFake.Keys.PrimaryKey) '-Emergency regenerates both keys and the connection gets the new primary key'

  # -Plan and -Verify read no key and change nothing.
  foreach ($mode in @(@{ Plan = $true; RenewKey = 'PrimaryKey' }, @{ Verify = $true })) {
    Reset-Fake
    $global:Error.Clear()
    $r = Invoke-Rotation $mode
    if ($r.Failure) { throw "FAIL $($mode.Keys -join ',') failed: $($r.Failure)" }
    Assert-NoKey $r ($mode.Keys -join ',')
    Assert-True (-not @($global:SasFake.Calls | Where-Object { $_ -match 'keys (renew|list)' }).Count -and -not @($global:SasFake.Web | Where-Object Method -eq 'Patch').Count) "-$(@($mode.Keys | Where-Object { $_ -ne 'RenewKey' })[0]) reads no key and changes nothing"
  }

  # Static: no line of the script writes the key variable to a stream or a file.
  $text = Get-Content -Raw -LiteralPath $script
  Assert-True ($text -notmatch '(Write-(Host|Output|Verbose|Information|Warning|Debug)|Out-File|Set-Content|Add-Content|Export-|Tee-Object)[^\r\n]*\$secret') 'the key variable never reaches a write command'
} finally {
  Remove-Item Function:\global:az, Function:\global:Invoke-WebRequest, Function:\global:Start-Sleep -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
}
Write-Host "PASS $count tests"
