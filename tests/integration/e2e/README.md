# E2E (T-35): S2, S2', S3, latency (NFR-01), private network (AC-02, AC-03), tracing (AC-05)

`Invoke-E2E.ps1` performs "inject → wait → check → clear" for each scenario and records the results. The pure functions (scenario definitions, schedule, reading records, decisions, publishable summary) are in `E2E.Common.ps1`, and the unit tests are in `tests/unit/e2e/Invoke-E2E.Tests.ps1` (run with `pwsh -File`).

```powershell
$ctx = @{ SubscriptionId = '<subscription>'; ExpectedTenantId = '<tenant>'; ExpectedAccount = '<operator UPN>' }
.\Invoke-E2E.ps1 @ctx -Plan [-Start 2026-11-09T00:30:00Z]      # schedule, overlap with the daily scheduled run, what changes, irreversible operations
.\Invoke-E2E.ps1 @ctx -Verify -Part Ready                      # pre-run check (read only)
.\Invoke-E2E.ps1 @ctx -Verify -Part Closed [-Days 7]           # private network (AC-02, AC-03; read only)
.\Invoke-E2E.ps1 @ctx -Run -Scenario S2|S2p|S3 -RunId <id>     # makes changes (only after approval)
.\Invoke-E2E.ps1 @ctx -Verify -Part Scenario -Scenario S2 -Since <injection time>   # the same checks as -Run, without waiting
.\Invoke-E2E.ps1 @ctx -Verify -Part Trace -ProposalId PRP-... [-TraceId <trace ID on the review screen>] -Since <injection time>
.\Invoke-E2E.ps1 @ctx -Verify -Part Latency -Since <first injection time> -RunId <id> [-Days 3]
```

- Names and IDs are read from `.azure/<env>/outputs.json` and `fabric.json` (`infra/scripts/lib/ops-common.ps1`). It first checks the Azure CLI subscription, tenant, and account, and does nothing if they differ.
- `-Run` injects the scenario through the mock-side screen (`POST /scenarios/<name>/activate`, allowed only from the operator's IP) and waits in normal mode (the data clock runs in real time). Events are sent after the 15-minute interval ends, so it takes 16–31 minutes from injection to event. Even on failure, the scenario is cleared at the end (`POST /scenarios/clear`). Accelerated mode is not used.
- Since T-80 the mock-side screen also requires Entra ID sign-in, which a script cannot pass. `-Run` (and the checks that read the screen) then stop without injecting anything; inject and clear the scenario on the screen in a browser.
- If the `pl_daily` scheduled run (16:30Z = 01:30 JST) or the mock side's member record job (18:30Z) falls within the next 90 minutes, `-Run` stops without injecting.

## Scenarios and checks

| Scenario | Injection | Checks (`-Run` and `-Verify -Part Scenario`) | User actions |
|---|---|---|---|
| S2 | `S2_low_credit` (MTR-0002 balance 80, LOW_CREDIT) | The event reaches Event Hubs → `pl_trigger_agent` starts on AQ-03 (within 5 minutes, NFR-01) → `launches[MTR-0002]` in the record `Files/runs/AQ-03-<window>.json` is HTTP 200, done → at least 1 A-03 proposal → the proposal is registered as `pending_review` (the write of WORM `001-pending_review.json` appears in Application Insights) | Open the proposal on the review screen, look at the type, text, guardrails, and trace ID, and **approve** (enter a reason). The mock side's `hespull` (every 5 minutes) retrieves it and returns `received` and `executed` |
| S2' | `S2p_protected_low_credit` (MTR-0003 is a protected customer. The balance is set to 0, and because automatic top-up stops, it then falls below 0. User decision 2026-11-07) | Through the same path as above, `launches[MTR-0003]` is done. Under the common rules (`rules.py` in `src/agentrun`; ① of "Changes from the design" for T-22 in 06), an advance notice of disconnection becomes a candidate at a balance of 0 or below but is excluded by R-03 (protected customer), disconnection is excluded by R-01 (no advance notice of disconnection yet), and only the low-balance notice remains (protected customers keep receiving notices even when their balance runs out). Checks: at least 1 A-03 proposal registered as `pending_review`, all of type `LOW_CREDIT_NOTICE` (read on the review screen and passed with `-ProposalTypes @{ 'PRP-...' = 'LOW_CREDIT_NOTICE' }`), and `excludedByRules` in the record contains `DISCONNECT_NOTICE: R-03: protected customer` and `DISCONNECT: R-01: no disconnect notice yet` | On the review screen, look at the type and `RULE applied` in the guardrail table (`DISCONNECT_NOTICE not proposed: R-03: protected customer`, `DISCONNECT not proposed: R-01: ...`), and **reject** (enter a reason) |
| S3 | `S3_theft` (MTR-0001 magnetic tampering, 35% metering) | Event → start on AQ-02 (within 5 minutes) → in the record `Files/runs/AQ-02-MTR-0001-<time>.json`, the A-02 start is HTTP 200, done over the private path (the number of candidates and proposals is recorded) | None |

The S3 enforcement candidate (A-02) and the area worsening proposal (A-01) are produced by daily processing (the day of closed data), so they are checked in T-39 (handoff note for T-39 in 06-tasks.md). S3 in T-35 covers event → alert → A-02 start, and the proposal path (records, Application Insights).

## Tracing (AC-05)

For one proposal (the one approved in S2), `-Verify -Part Trace` follows the chain below.

| Stage | Where | Linking key |
|---|---|---|
| Trigger | The Fabric `pl_trigger_agent` job and OneLake `Files/runs/<correlationId>.json` (the `nb_run_agent` record) | correlationId (the window key) → launchId, runId, proposalIds |
| Run | `ama17.launch` in Application Insights `AppDependencies` (`ama17.correlation_id` = `<window key>:<meterId>`, `ama17.launch_id`). The model calls (`/openai/v1/responses`) and `ama17.guardrail.content_safety` with the same OperationId. `ama17.run` (`ama17.run_id`) | launchId, OperationId = the proposal's `traceId` (shown on the review screen) |
| Proposal | The agent runner's `AppTraces` (writes of `audit/proposals/<date>/<proposalId>/001-pending_review.json` and the ledger row) | proposalId |
| Decision | `ama17.proposal.decision` (`ama17.proposal_id`, `ama17.decision`, `ama17.approval_mode`), WORM `002-approved.json`, `003-published.json` | proposalId |
| Receipt and result | `ama17.proposal.ack` (`received`, `executed`), `ack-proposal` in APIM `ApiManagementGatewayLogs` (proposalId in the URL; the caller is the mock side's source IP), "Received proposals" on the mock-side screen | proposalId |

WORM and the ledger are on the private network and cannot be read from the operator's PC, so the fact of each write is confirmed in Application Insights (Azure SDK request logs and spans), and the content is viewed on the review screen. The `ama17.run` and `ama17.agent.invoke` spans may be missing for runs that called the model. The cause is the default Python distro sampler (a rate limit of 5 traces per second), which decides the rate for each span at that moment, so only parent spans that start right after a burst of SDK calls are dropped (T-39; set the app settings `OTEL_TRACES_SAMPLER=microsoft.fixed_percentage` and `OTEL_TRACES_SAMPLER_ARG=1.0` for 100%). The run stage (`T3-run`) is therefore also accepted as OK from the log line the agent runner emits for every run (`ama17.run {...}` in `AppTraces`; logs are not sampled; same OperationId, contains the runId and proposal IDs), and the result notes that the span was missing.

## Private network (AC-02, AC-03)

`-Verify -Part Closed` is read only. AC-02: Foundry public access disabled and 0 IP rules; Application Insights local authentication disabled; Event Hubs public access disabled, local authentication enabled (D-55 option A), the only rule is `sas-fabric-listen` (Listen) on `evh-ingest`, and the only namespace rule is `RootManageSharedAccessKey`; the Fabric capacity is in `centralindia`, the old capacity and old workspace are gone, and there is exactly one Fabric managed PE connection to Event Hubs, from `ws-ama17-dev-inc`, in Approved state; `3a-deploy.ps1 -Verify` (Azure Policy compliance, PE approval, public access of the types to be closed). AC-03: on the mock side only the screen has an inbound endpoint, and it has an IP allow-list (not including APIM's address); every source in the mock-side screen's HTTP logs (`ContainerAppHTTPLogs`) is in the allow-list; 0 dependency calls from receiving-side apps to the mock side; APIM backends do not point to the mock side; 0 VNet peerings; receiving-side identities have no permissions on the mock side's resource group.

## Records

- `runs/<RunId>/*.json`: raw records (IDs, times, decisions). Not tracked by Git (`runs/.gitignore`).
- `records/T-35-<RunId>-<label>.md`: publishable summaries (decisions and times only; IPs, GUIDs, e-mail addresses, and trace IDs are masked). Kept in the repository.
