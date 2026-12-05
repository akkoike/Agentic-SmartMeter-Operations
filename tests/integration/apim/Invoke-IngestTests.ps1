<#
.SYNOPSIS
  Integration test of the inbound API transformation (I-01 to I-04) inside API Management (T-08, design doc D-Q08).

.DESCRIPTION
  Creates the temporary API ama17-ingest-echo whose operations use the same operation policies as ama17-ingest
  (XSD validation and C# transformation), sends every case of tests/integration/apim/cases/cases.json and compares the
  transformed JSON with the expected JSON. Also measures a ~1 MB I-01 request and checks that a request over 1 MB gets
  413. The echo API needs the pinned client certificate and is deleted at the end; it never forwards to Event Hubs.
  Synthetic data only. The real path to ama17-ingest and Event Hubs is tested from the mock HES/MDMS (fixed NAT IP),
  never from an operator PC (T-17).

  -Plan  Show what the run would create and send. No changes, no requests.
  -CustomerParts  Folder of I-04 parts built from the synthetic data (tests/integration/apim/new_customer_parts.py).
                  Sends every part once (and part 1 three times) and records XML/JSON size and round trip (T-65).
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [switch]$Plan,
  [string]$CustomerParts,
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
. (Join-Path $repo 'infra\scripts\lib\demo-pki.ps1')
$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $repo 'infra\scripts\predeploy\3a-resource-groups.ps1') @context -Verify

$outputs = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\outputs.json") | ConvertFrom-Json
$gateway = $outputs.rxApimGatewayUrl.TrimEnd('/')
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$apimBase = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.ApiManagement/service/$($outputs.rxApimName)"
$caseDir = Join-Path $PSScriptRoot 'cases'
$policyDir = Join-Path $repo 'infra\apim\policies'
$cases = (Get-Content -Raw -LiteralPath (Join-Path $caseDir 'cases.json') | ConvertFrom-Json).cases
$echoApi = 'ama17-ingest-echo'
$operations = @(
  @{ name = 'readings'; url = '/readings'; policy = 'i01-readings.xml' }
  @{ name = 'events'; url = '/events'; policy = 'i02-events.xml' }
  @{ name = 'feeder-readings'; url = '/feeder-readings'; policy = 'i03-feeder-readings.xml' }
  @{ name = 'customers'; url = '/customers'; policy = 'i04-customers.xml' }
)

if ($Plan) {
  Write-Host "CREATE temporary API $echoApi (path /ingest-echo, $($operations.Count) operations, deleted at the end)"
  Write-Host "READ   client certificate ama17-mock-hes-client from $($outputs.mockKeyVaultName) (memory only)"
  Write-Host "SEND   $($cases.Count) cases + 3 x 1 MB + 1 oversize request to /ingest-echo"
  return
}

$script:token = (az account get-access-token --resource https://management.azure.com --subscription $SubscriptionId --query accessToken -o tsv)
function Invoke-Arm([string]$Method, [string]$Path, [object]$Body) {
  $request = @{
    Uri = "$apimBase/$Path$(if ($Path.Contains('?')) { '&' } else { '?' })api-version=2024-05-01"; Method = $Method
    Headers = @{ Authorization = "Bearer $script:token" }; SkipHttpErrorCheck = $true; TimeoutSec = 120
  }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10)); $request.ContentType = 'application/json' }
  $response = Invoke-WebRequest @request
  if ([int]$response.StatusCode -ge 300 -and -not ($Method -eq 'delete' -and [int]$response.StatusCode -eq 404)) {
    throw "ARM $Method $Path failed: HTTP $([int]$response.StatusCode)"
  }
  $text = ([string]$response.Content).TrimStart([char]0xFEFF)
  if ($text) { return $text | ConvertFrom-Json }
}

function Test-JsonEqual($Actual, $Expected, [string]$Path = '$') {
  if ($null -eq $Expected) { if ($null -ne $Actual) { return "$Path expected null" }; return $null }
  if ($Expected -is [System.Collections.IDictionary]) {
    if ($Actual -isnot [System.Collections.IDictionary]) { return "$Path expected an object" }
    $keys = @($Expected.Keys) + @($Actual.Keys) | Sort-Object -Unique
    foreach ($k in $keys) {
      if (-not $Actual.Contains($k)) { return "$Path.$k missing" }
      if (-not $Expected.Contains($k)) { return "$Path.$k unexpected" }
      $diff = Test-JsonEqual $Actual[$k] $Expected[$k] "$Path.$k"
      if ($diff) { return $diff }
    }
    return $null
  }
  if ($Expected -is [System.Collections.IList]) {
    if ($Actual -isnot [System.Collections.IList] -or $Actual.Count -ne $Expected.Count) { return "$Path array length differs" }
    for ($i = 0; $i -lt $Expected.Count; $i++) { $diff = Test-JsonEqual $Actual[$i] $Expected[$i] "$Path[$i]"; if ($diff) { return $diff } }
    return $null
  }
  if ($Expected -is [ValueType] -and $Expected -isnot [bool]) {
    if ([decimal]$Actual -ne [decimal]$Expected) { return "$Path $Actual <> $Expected" }
    return $null
  }
  if ("$Actual" -ne "$Expected") { return "$Path '$Actual' <> '$Expected'" }
  return $null
}

$results = [System.Collections.Generic.List[object]]::new()
function Add-Result([string]$Name, [bool]$Ok, [string]$Detail) {
  $results.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Detail = $Detail })
  Write-Host ("{0}  {1}  {2}" -f $(if ($Ok) { 'OK' } else { 'NG' }), $Name, $Detail)
}

function Send-Xml([string]$Url, [string]$Body, [hashtable]$Options = @{}) {
  $headers = @{ 'X-Request-Id' = [guid]::NewGuid().ToString() }
  if ($Options.ContainsKey('Key')) { $headers['Ocp-Apim-Subscription-Key'] = $Options.Key }
  if ($Options.ContainsKey('NoRequestId')) { $headers.Remove('X-Request-Id') }
  $request = @{
    Uri = $Url; Method = 'Post'; Body = [Text.Encoding]::UTF8.GetBytes($Body); Headers = $headers; SkipHttpErrorCheck = $true
    ContentType = $(if ($Options.ContainsKey('ContentType')) { $Options.ContentType } else { 'application/xml' }); TimeoutSec = 120
  }
  if (-not $Options.ContainsKey('NoCert')) { $request.Certificate = $script:client }
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $response = Invoke-WebRequest @request
  $watch.Stop()
  return @{ Status = [int]$response.StatusCode; Body = [string]$response.Content; Ms = $watch.ElapsedMilliseconds; Headers = $response.Headers; RequestId = [string]$headers['X-Request-Id'] }
}

function New-LargeReadings([int]$Meters, [int]$Intervals) {
  $types = @('importKWh', 'exportKWh', 'voltageV', 'currentA', 'powerFactor', 'balance')
  $sb = [Text.StringBuilder]::new()
  [void]$sb.Append('<?xml version="1.0" encoding="utf-8"?><RequestMessage xmlns="http://iec.ch/TC57/2011/schema/message"><Header><Verb>created</Verb><Noun>MeterReadings</Noun><Revision>1.0</Revision><Timestamp>2026-11-02T01:01:00Z</Timestamp><Source>MOCK-HES-JW</Source><MessageID>HES-JW-LOAD-TEST-0001</MessageID></Header><Payload><MeterReadings xmlns="http://iec.ch/TC57/2011/MeterReadings#">')
  $start = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc)
  for ($m = 1; $m -le $Meters; $m++) {
    [void]$sb.Append("<MeterReading><Meter><mRID>MTR-$('{0:D4}' -f $m)</mRID></Meter>")
    for ($i = 0; $i -lt $Intervals; $i++) {
      $s = $start.AddMinutes(15 * $i).ToString('yyyy-MM-ddTHH:mm:ssZ'); $e = $start.AddMinutes(15 * ($i + 1)).ToString('yyyy-MM-ddTHH:mm:ssZ')
      foreach ($t in $types) {
        $quality = if ($t -eq 'importKWh') { '<ReadingQualities><ReadingQualityType ref="VALID"/></ReadingQualities>' } else { '' }
        [void]$sb.Append("<Readings><timePeriod><start>$s</start><end>$e</end></timePeriod><value>1.2345</value>$quality<ReadingType ref=`"$t`"/></Readings>")
      }
    }
    [void]$sb.Append('</MeterReading>')
  }
  [void]$sb.Append('</MeterReadings></Payload></RequestMessage>')
  return $sb.ToString()
}

$script:client = Import-DemoPfx -Bytes ([Convert]::FromBase64String((az keyvault secret show --vault-name $outputs.mockKeyVaultName `
        --name ama17-mock-hes-client --subscription $SubscriptionId --query value -o tsv)))

try {
  Invoke-Arm 'put' "apis/$echoApi" @{ properties = @{ displayName = 'AMA-17 ingest echo (T-08 test)'; path = 'ingest-echo'; protocols = @('https'); subscriptionRequired = $false } } | Out-Null
  foreach ($op in $operations) {
    Invoke-Arm 'put' "apis/$echoApi/operations/$($op.name)" @{ properties = @{
        displayName = $op.name; method = 'POST'; urlTemplate = $op.url
        request = @{ representations = @(@{ contentType = 'application/xml' }) }
      } } | Out-Null
  }
  Invoke-Arm 'put' "apis/$echoApi/policies/policy" @{ properties = @{ format = 'rawxml'; value = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'echo-api.xml')) } } | Out-Null
  foreach ($op in $operations) {
    Invoke-Arm 'put' "apis/$echoApi/operations/$($op.name)/policies/policy" @{ properties = @{ format = 'rawxml'; value = (Get-Content -Raw -LiteralPath (Join-Path $policyDir $op.policy)) } } | Out-Null
  }
  Start-Sleep -Seconds 20

  foreach ($case in $cases) {
    $url = "$gateway/ingest-echo$($case.path.Substring(3))"
    $r = Send-Xml $url (Get-Content -Raw -LiteralPath (Join-Path $caseDir $case.request))
    $expectedStatus = if ($case.expectedStatus -eq 202) { 200 } else { $case.expectedStatus }
    if ($r.Status -ne $expectedStatus) { Add-Result "echo $($case.name)" $false "HTTP $($r.Status) (expected $expectedStatus): $($r.Body.Substring(0, [Math]::Min(300, $r.Body.Length)))"; continue }
    if ($case.PSObject.Properties['expectedJson'] -and $case.expectedJson) {
      $expected = Get-Content -Raw -LiteralPath (Join-Path $caseDir $case.expectedJson) | ConvertFrom-Json -AsHashtable -DateKind String
      $actual = $r.Body | ConvertFrom-Json -AsHashtable -DateKind String
      # requestId is copied from X-Request-Id into the body (Eventstream Basic reads only the body, D-55).
      $bodyRequestId = if ($actual -is [System.Collections.IDictionary] -and $actual.Contains('requestId')) { [string]$actual['requestId'] } else { '' }
      if ($actual -is [System.Collections.IDictionary]) { $actual.Remove('requestId') }
      $diff = Test-JsonEqual $actual $expected
      $dataType = [string]$r.Headers['X-Echo-DataType']
      $wanted = $case.path.Substring(4)
      if ($diff) { Add-Result "echo $($case.name)" $false $diff }
      elseif ($bodyRequestId -ne $r.RequestId) { Add-Result "echo $($case.name)" $false "body requestId '$bodyRequestId' (expected the X-Request-Id)" }
      elseif ($dataType -ne $wanted) { Add-Result "echo $($case.name)" $false "dataType '$dataType' (expected '$wanted')" }
      else { Add-Result "echo $($case.name)" $true "JSON matches, dataType=$dataType, $($r.Ms) ms" }
    } else {
      Add-Result "echo $($case.name)" $true "HTTP $($r.Status) as expected"
    }
  }

  $large = New-LargeReadings -Meters 240 -Intervals 4
  $size = [Text.Encoding]::UTF8.GetByteCount($large)
  $small = Send-Xml "$gateway/ingest-echo/readings" (Get-Content -Raw -LiteralPath (Join-Path $caseDir 'i01-readings.xml'))
  $timings = foreach ($n in 1..3) { Send-Xml "$gateway/ingest-echo/readings" $large }
  $rows = if ($timings[0].Status -eq 200) { @(($timings[0].Body | ConvertFrom-Json).readings).Count } else { 0 }
  $ok = @($timings | Where-Object { $_.Status -ne 200 }).Count -eq 0 -and $rows -eq 960
  Add-Result 'echo 1MB readings' $ok ("{0:N0} bytes, {1} rows, round trip {2} ms (small request {3} ms)" -f $size, $rows, (($timings | ForEach-Object Ms) -join '/'), $small.Ms)
  $over = Send-Xml "$gateway/ingest-echo/readings" (New-LargeReadings -Meters 260 -Intervals 4)
  Add-Result 'echo over 1MB rejected' ($over.Status -eq 413) "HTTP $($over.Status)"

  if ($CustomerParts) {
    $parts = @(Get-ChildItem -LiteralPath $CustomerParts -Filter 'i04-part-*.xml' | Sort-Object Name)
    foreach ($part in $parts) {
      $xml = Get-Content -Raw -LiteralPath $part.FullName
      $sends = if ($part -eq $parts[0]) { 1..3 } else { 1 }
      $timings = @(foreach ($n in $sends) { Send-Xml "$gateway/ingest-echo/customers" $xml })
      $first = $timings[0]
      $customers = if ($first.Status -eq 200) { @(($first.Body | ConvertFrom-Json).customers).Count } else { 0 }
      $ok = @($timings | Where-Object { $_.Status -ne 200 }).Count -eq 0 -and $customers -gt 0
      Add-Result "echo I-04 $($part.BaseName)" $ok ("XML {0:N0} bytes, JSON {1:N0} bytes, {2} customers, round trip {3} ms" -f
        [Text.Encoding]::UTF8.GetByteCount($xml), [Text.Encoding]::UTF8.GetByteCount($first.Body), $customers, (($timings | ForEach-Object Ms) -join '/'))
    }
  }
} finally {
  Invoke-Arm 'delete' "apis/${echoApi}?deleteRevisions=true" $null | Out-Null
  Write-Host "Removed temporary API $echoApi"
}

$failedCount = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} passed, {1} failed" -f ($results.Count - $failedCount), $failedCount)
if ($failedCount) { throw 'Inbound API integration test failed.' }
