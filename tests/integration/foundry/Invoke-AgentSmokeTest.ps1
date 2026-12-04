<#
.SYNOPSIS
  Smoke test of Foundry Agent Service standard setup (T-10, design doc D-Q03).

.DESCRIPTION
  Exercises the three BYO dependencies of the project capability host with synthetic data:
    Storage    - uploads a small text file,
    AI Search  - builds a vector store from it (AI Search Basic),
    Cosmos DB  - runs a thread with an agent without tools (the demo agents use OpenAPI tools, not file_search) and
                 reads it back.
  Informational checks, reported but not failing the test (06-tasks open issue #13): a file_search run (failed with
  server_error in T-10) and agent traces in Application Insights (D-39: local auth is disabled there). Everything the
  test creates (file, vector store, agents, threads) is deleted at the end.

  The Foundry account has no public access. Run it only while the account temporarily allows this PC's public IP
  (AMA17_FOUNDRY_TEST_IPS at deployment) and with the corporate VPN disconnected, so requests leave from that IP.
  The signed-in operator needs the Foundry User role (formerly Azure AI User) on the account (-Plan shows whether it is missing; the run
  assigns it).

  -Plan  Show what the run would create and send. No changes, no requests to the data plane.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][guid]$SubscriptionId,
  [Parameter(Mandatory)][guid]$ExpectedTenantId,
  [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedAccount,
  [switch]$Plan,
  [string]$Model = 'gpt-54-mini',
  [ValidatePattern('^[a-z0-9-]+$')][string]$Env = 'dev'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$context = @{ SubscriptionId = $SubscriptionId; ExpectedTenantId = $ExpectedTenantId; ExpectedAccount = $ExpectedAccount }
& (Join-Path $repo 'infra\scripts\predeploy\3a-resource-groups.ps1') @context -Verify

$outputs = Get-Content -Raw -LiteralPath (Join-Path $repo ".azure\$Env\outputs.json") | ConvertFrom-Json
$endpoint = $outputs.rxFoundryProjectEndpoint
$api = 'api-version=2025-05-01'
$rxGroup = $env:AMA17_RG ?? 'AMA-17-Dev-rg'
$accountId = "/subscriptions/$SubscriptionId/resourceGroups/$rxGroup/providers/Microsoft.CognitiveServices/accounts/$($outputs.rxFoundryName)"
# Formerly named 'Azure AI User'.
$aiUserRole = 'Foundry User'

$operatorId = (az ad signed-in-user show --query id -o tsv --only-show-errors)
$hasRole = [bool](az role assignment list --assignee $operatorId --scope $accountId --role $aiUserRole --subscription $SubscriptionId --query '[0].id' -o tsv --only-show-errors)
$network = az resource show --ids $accountId --subscription $SubscriptionId --query '{access:properties.publicNetworkAccess, rules:length(properties.networkAcls.ipRules)}' -o json --only-show-errors | ConvertFrom-Json

if ($Plan) {
  Write-Host "Project endpoint: $endpoint"
  Write-Host "Account public access: $($network.access) (IP rules: $($network.rules))"
  if (-not $hasRole) { Write-Host "ASSIGN $aiUserRole on the Foundry account to the signed-in operator" } else { Write-Host "OK  operator has $aiUserRole" }
  Write-Host "CREATE file (synthetic text), vector store, 2 agents (${Model}: no tools, file_search), 2 threads; RUN; DELETE all"
  Write-Host 'READ   Application Insights for agent traces (last 30 minutes)'
  return
}
if ($network.access -ne 'Enabled') { throw 'The Foundry account is closed. Redeploy with AMA17_FOUNDRY_TEST_IPS set to this PC''s public IP first.' }

if (-not $hasRole) {
  Write-Host "Assigning $aiUserRole on the Foundry account to the signed-in operator ..."
  az role assignment create --assignee-object-id $operatorId --assignee-principal-type User --role $aiUserRole `
    --scope $accountId --subscription $SubscriptionId --only-show-errors --output none
  if ($LASTEXITCODE -ne 0) { throw 'Role assignment failed.' }
  Start-Sleep -Seconds 60
}

$token = az account get-access-token --resource https://ai.azure.com --query accessToken -o tsv --only-show-errors
$headers = @{ Authorization = "Bearer $token" }
function Invoke-Agents([string]$Method, [string]$Path, [object]$Body) {
  $request = @{ Uri = "$endpoint/$Path$(if ($Path.Contains('?')) { '&' } else { '?' })$api"; Method = $Method; Headers = $headers; TimeoutSec = 120 }
  if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10)); $request.ContentType = 'application/json' }
  for ($i = 1; $i -le 6; $i++) {
    try { return Invoke-RestMethod @request }
    catch {
      $status = [int]$_.Exception.Response.StatusCode
      if ($status -in 401, 403 -and $i -lt 6) { Write-Host "  HTTP $status, waiting for role propagation ($i/6) ..."; Start-Sleep -Seconds 30; continue }
      throw "Agents $Method $Path failed: HTTP $status $($_.ErrorDetails.Message)"
    }
  }
}

$results = [System.Collections.Generic.List[object]]::new()
function Add-Result([string]$Name, [bool]$Ok, [string]$Detail, [switch]$Info) {
  $results.Add([pscustomobject]@{ Name = $Name; Ok = ($Ok -or $Info) })
  $label = if ($Ok) { 'OK' } elseif ($Info) { 'INFO' } else { 'NG' }
  Write-Host ("{0}  {1}  {2}" -f $label, $Name, $Detail)
}

function Invoke-Thread([string]$AgentId, [string]$Question) {
  $thread = Invoke-Agents 'Post' 'threads' @{}
  $script:threads += $thread.id
  Invoke-Agents 'Post' "threads/$($thread.id)/messages" @{ role = 'user'; content = $Question } | Out-Null
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $run = Invoke-Agents 'Post' "threads/$($thread.id)/runs" @{ assistant_id = $AgentId }
  for ($i = 0; $i -lt 60 -and $run.status -in 'queued', 'in_progress'; $i++) { Start-Sleep -Seconds 3; $run = Invoke-Agents 'Get' "threads/$($thread.id)/runs/$($run.id)" $null }
  $watch.Stop()
  $answer = ''
  if ($run.status -eq 'completed') {
    $messages = Invoke-Agents 'Get' "threads/$($thread.id)/messages?order=desc&limit=1" $null
    $answer = ($messages.data[0].content | Where-Object type -eq 'text' | ForEach-Object { $_.text.value }) -join ' '
  }
  $runError = if ($run.PSObject.Properties['last_error'] -and $run.last_error) { $run.last_error | ConvertTo-Json -Compress } else { '' }
  return @{ Thread = $thread.id; Status = $run.status; Error = $runError; Answer = $answer; Seconds = $watch.Elapsed.TotalSeconds }
}

$created = @{}
$script:agents = @()
$script:threads = @()
$started = [DateTime]::UtcNow
$folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Path $folder | Out-Null
try {
  $file = Join-Path $folder 'ama17-smoke-feeder-notes.txt'
  Set-Content -LiteralPath $file -Encoding utf8 -Value @(
    'Synthetic note for the AMA-17 demo (no real data).'
    'Transformer TR-01 on feeder FD-01 supplies three residential meters: MTR-0001, MTR-0002 and MTR-0003.'
    'The expected technical loss for TR-01 is between 6 and 8 percent of the energy supplied.'
  )
  $upload = Invoke-RestMethod -Uri "$endpoint/files?$api" -Method Post -Headers $headers -Form @{ purpose = 'assistants'; file = Get-Item -LiteralPath $file } -TimeoutSec 120
  $created.file = $upload.id
  Add-Result 'Storage: file uploaded' ([bool]$upload.id) $upload.id

  $store = Invoke-Agents 'Post' 'vector_stores' @{ name = 'ama17-smoke'; file_ids = @($upload.id) }
  $created.vectorStore = $store.id
  for ($i = 0; $i -lt 40 -and $store.status -eq 'in_progress'; $i++) { Start-Sleep -Seconds 5; $store = Invoke-Agents 'Get' "vector_stores/$($store.id)" $null }
  Add-Result 'AI Search: vector store built' ($store.status -eq 'completed' -and $store.file_counts.completed -eq 1) "status=$($store.status)"

  $plain = Invoke-Agents 'Post' 'assistants' @{
    model = $Model; name = 'ama17-smoke-plain'; instructions = 'Reply with one short English sentence.'
  }
  $script:agents += $plain.id
  $r = Invoke-Thread $plain.id 'Say hello to the AMA-17 demo.'
  Add-Result 'Cosmos DB: thread run completed (no tools)' ($r.Status -eq 'completed' -and $r.Answer) "status=$($r.Status) $($r.Error) ($($r.Seconds.ToString('0.0')) s) $($r.Answer)"
  $reloaded = Invoke-Agents 'Get' "threads/$($r.Thread)" $null
  Add-Result 'Thread can be read back' ($reloaded.id -eq $r.Thread) $r.Thread

  $searcher = Invoke-Agents 'Post' 'assistants' @{
    model = $Model; name = 'ama17-smoke-file-search'
    instructions = 'Answer in one short English sentence using only the attached notes.'
    tools = @(@{ type = 'file_search' }); tool_resources = @{ file_search = @{ vector_store_ids = @($store.id) } }
  }
  $script:agents += $searcher.id
  $r = Invoke-Thread $searcher.id 'What is the expected technical loss range for transformer TR-01?'
  Add-Result 'file_search run (not used by the demo agents)' ($r.Status -eq 'completed' -and $r.Answer -match '6' -and $r.Answer -match '8') "status=$($r.Status) $($r.Error) $($r.Answer)" -Info
} finally {
  foreach ($id in $script:agents) { try { Invoke-Agents 'Delete' "assistants/$id" $null | Out-Null } catch { Write-Host "cleanup: $_" } }
  foreach ($id in $script:threads) { try { Invoke-Agents 'Delete' "threads/$id" $null | Out-Null } catch { Write-Host "cleanup: $_" } }
  if ($created.ContainsKey('vectorStore')) { try { Invoke-Agents 'Delete' "vector_stores/$($created.vectorStore)" $null | Out-Null } catch { Write-Host "cleanup: $_" } }
  if ($created.ContainsKey('file')) { try { Invoke-Agents 'Delete' "files/$($created.file)" $null | Out-Null } catch { Write-Host "cleanup: $_" } }
  Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
  Write-Host 'Deleted the test file, vector store, agent and thread'
}

# Agent traces (D-39: Application Insights accepts only Entra ID ingestion; the Foundry connection uses the key).
$workspace = az resource show --ids $outputs.rxLogAnalyticsId --subscription $SubscriptionId --query properties.customerId -o tsv --only-show-errors
$laToken = az account get-access-token --resource https://api.loganalytics.io --query accessToken -o tsv --only-show-errors
$query = "union isfuzzy=true AppDependencies, AppRequests, AppTraces | where TimeGenerated > datetime($($started.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ssZ'))) | summarize n=count() by AppRoleName, Type"
$traceRows = @()
for ($i = 1; $i -le 6 -and $traceRows.Count -eq 0; $i++) {
  Start-Sleep -Seconds 30
  $body = @{ query = $query; timespan = 'PT2H' } | ConvertTo-Json
  $traceRows = @((Invoke-RestMethod -Method Post -Uri "https://api.loganalytics.io/v1/workspaces/$workspace/query" -Headers @{ Authorization = "Bearer $laToken" } -ContentType 'application/json' -Body $body).tables[0].rows)
}
Add-Result 'Agent traces reached Application Insights' ($traceRows.Count -gt 0) (($traceRows | ForEach-Object { $_ -join ':' }) -join ', ') -Info

$failedCount = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} passed, {1} failed" -f ($results.Count - $failedCount), $failedCount)
if ($failedCount) { throw 'Agent Service smoke test failed.' }
