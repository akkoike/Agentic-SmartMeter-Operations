# Operations scripts (T-33)

Scripts for operations repeated in the demo. Each has `-Plan` (only shows what would be done) and `-Verify` (read-only checks), and gives the same result however many times it is run. Runs that change Azure or Fabric are performed only after the `-Plan` result is approved.

- Names and IDs are not written in code; they are read from `.azure/<env>/outputs.json` (capacity name `rxFabricCapacityName`, mock-side environment `mockEnvironmentId`, Event Hubs, Key Vault, APIM, etc.) and `.azure/<env>/fabric.json` (workspace ID, Lakehouse, KQL database). The capacity name and the Fabric connection can also be passed as parameters (`-CapacityName`, `-ConnectionId` / `-ConnectionName`).
- Each script first checks that the Azure CLI subscription, tenant, and account are the approved ones, and does nothing if they differ.
- Common arguments (`$ctx` below):

```powershell
$ctx = @{ SubscriptionId = '<subscription>'; ExpectedTenantId = '<tenant>'; ExpectedAccount = '<operator UPN>' }
```

| Script | Contents |
|---|---|
| `demo-power.ps1 -Action Stop|Start` | Start and stop (Fabric capacity and mock-side jobs) |
| `demo-reset.ps1` | Data reset (`nb_reset` → reload of `nb_backfill` → switch time → all parts of I-04 → `pl_daily`) |
| `demo-daily.ps1` | Immediate run of daily processing (`3e-fabric-alerts.ps1 -RunDaily`) |
| `demo-certs.ps1` | Certificate check (expiry and thumbprint match) |
| `evh-sas-rotate.ps1` | Rotation of the Event Hubs SAS keys |
| `../postdeploy/3e-fabric-reset.ps1` | The `nb_reset` path (managed PE) and creating and running the notebook (called from `demo-reset.ps1`) |

Unit tests: `tests/unit/infra/ops-*.Tests.ps1` (run with `pwsh -File`), `tests/unit/propapi/test_reset.py`, `tests/unit/fabric/test_reset.py`, `tests/unit/mock/test_reset.py`.

## Start and stop (`demo-power.ps1`)

```powershell
.\demo-power.ps1 @ctx -Action Stop -Plan    # show only
.\demo-power.ps1 @ctx -Action Stop          # suspend the 4 mock-side jobs → wait for running executions to finish → suspend the capacity
.\demo-power.ps1 @ctx -Action Start         # resume the capacity and wait for Active → re-enable the Eventstream sources and destinations → resume the jobs → confirm that receiving resumed (up to -CheckMinutes, default 30 minutes)
.\demo-power.ps1 @ctx -Verify               # whether everything is running (Eventstream Running with recent receipts) or everything is stopped; a mix is NG. When running, NG if the member-record snapshot is 6 or more days old (T-97; see "After a long stop" below)
```

- Suspending the capacity also suspends the Eventstream sources and destinations, and resuming the capacity does not re-enable them automatically (Learn "Capacity consumption for Microsoft Fabric eventstreams"; on 2026-11-07 they actually stayed Paused). `-Action Start` makes them resume reading from where they stopped with `POST /v1/workspaces/{id}/eventstreams/{id}/resume` (`startType: WhenLastStopped`).
- The stop order is "sending side (mock side) → receiving side (capacity)", and start is the reverse. Nothing is sent while stopped, so no data is lost even if stopped longer than the Event Hubs retention (1 day). The mock side's data clock follows real time, so after resuming, `metersim` creates the elapsed intervals (8 intervals per run) and `hespush` sends them (4 intervals per run) to catch up. After a 1-day stop, catching up takes about 25 minutes.
- While the capacity is stopped, the `pl_daily` schedule and the alerts do not run (they are recorded as failures).
- Suspending and resuming jobs uses Container Apps job `suspend` / `resume` (API 2026-07-01), and the capacity uses `suspend` / `resume` on `Microsoft.Fabric/capacities` (2023-11-01). Redeploying Bicep does not change the suspended state of the jobs.

### After a long stop (6 days or more; T-97)

`custpush` for member records (I-04) does not send while stopped either. For customers with arrears, the mock side sets `lastNoticeAt` (the latest reminder) 1–7 days before the snapshot's data date (T-70; `NOTICE_MAX_DAYS` in `src/mock/ama17_mock/push.py`). The reminder interval is 14 days (`REMINDER_DAYS`). So if the data time of the latest snapshot is **6 days (14 − 7 − 1) or more** older than the data clock, those reminders pass the interval, and A-05 in the next daily processing makes every customer with arrears (248) a candidate. In T-95, after a stop from around 11-16, the scheduled `pl_daily` (16:30Z) right after the restart on 12-01 read the snapshot from around 11-16, created 28 reminders, and skipped the other 220 because of the daily limit (the next scheduled `custpush` was at 18:30Z).

After a stop of 6 days or more, do the following in order:

1. Start with `-Action Start`. At the end, a `WARN` appears if the member-record snapshot is old (not NG, because catching up is still in progress).
2. Wait for catching up (`metersim` and `hespush` create and send the elapsed intervals; about 25 minutes per day).
3. Run `custpush` once (`Send-CustomerSnapshot` in `ops-common.ps1`, or `demo-reset.ps1`).
4. Run daily processing (`demo-daily.ps1`). Finish step 3 before the scheduled `pl_daily`.

When running, `-Verify` compares the data time of the latest snapshot in Eventhouse `CustomerSnapshots` (`MDMS-JW-yyyyMMdd-HHmm-SNAP` in `snapshotId`) with the data clock (the latest `intervalStart` in `Readings` + 15 minutes; the same as the daily data time of `nb_run_agent`). A gap of 6 days or more is NG, and it shows the steps above. When stopped, this is not checked. The threshold is `$script:CustomerSnapshotMaxAgeDays` in `ops-common.ps1`; `tests/unit/mock/test_push.py` checks that it matches the value in `push.py`.

## Data reset (`demo-reset.ps1`)

The T-31 order (`3g-demo-data.ps1`) plus cleanup of what remains after a demo (`nb_reset`).

```powershell
.\demo-reset.ps1 @ctx -Plan       # order, names, current status
.\demo-reset.ps1 @ctx -DryRun     # have the mock side and nb_reset report only "what they would change" (jobs are not stopped)
.\demo-reset.ps1 @ctx             # run
.\demo-reset.ps1 @ctx -Verify     # 3g-demo-data.ps1 -Verify, the latest nb_reset report is ok, the jobs are running, the switch time
```

**Checking the collection rate (T-97):** each time the mock side sends member records (I-04), it creates bills based on that snapshot's data time (the 6 months before the month of the data time, with payments up to that day; a given month's bill amount and payments stay the same when the base changes). So `3g-demo-data.ps1 -Verify` does not compare the collection rate with the fixed 80.44% (the generator summary, based on 2026-11-02). It compares it with the value the local generator calculates (`python -m ama17_data collection` in `src/data`, run with the `.venv` Python) based on the latest snapshot (the data time in `snapshotId` of `silver_customers`). As in Gold, the periods counted are those due before the snapshot date, including periods outside the window that remain in Silver (for example 2026-05 as of December). The tolerance is 0.1 points overall and 0.3 points per period (with the same generator the values should match; the only difference is the 2 unpaid periods of S5, about 0.06 points overall and about 0.13 points per period. If periods without payments were counted, the overall rate would be off by 10 points or more). The check is in `infra/scripts/lib/demo-billing.ps1` and the unit test is `tests/unit/infra/demo-billing.Tests.ps1`. The same `-Verify` checks that the local generator version equals the mock-side image version.

| Order | Processing | Expected duration |
|---|---|---|
| 1 | Suspend the mock side's `metersim`, `hespush`, and `hespull`, and wait for running executions and in-flight messages (`-SettleMinutes`, default 5 minutes) | 6–8 minutes |
| 2 | ③ Mock-side reset: run the `custpush` job once with the different command `python -m ama17_mock.reset --resume-at <T>` (T = the start of the current 15-minute interval). Clears scenarios, deletes rows from T onwards and unsent rows, recalculates the generator state at T (prepaid balance, automatic top-up) as normal, sets the data clock to normal (real time), and sets the send position to T | 2–4 minutes |
| 3 | ①② `nb_reset` (`3e-fabric-reset.ps1 -Run -Until <T>`). See "nb_reset" below | 20–45 minutes (mostly waiting for Bronze to be re-emitted; measure and record on the first run) |
| 4 | Resume the 3 jobs (normal live data continues from T) | 1 minute |
| 5 | `nb_backfill` (reloads the saved dataset; ingests only missing days) | About 2.5 minutes |
| 6 | Switch time: check that `AMA17_SWITCH_TIME` of the mock-side jobs (if empty, the generator's end) equals the end of `nb_backfill`. If not, stop (set `AMA17_MOCK_SWITCH_TIME` and redeploy with `3a-deploy.ps1`) | — |
| 7 | ④ All parts of I-04: run `custpush` once (scenarios are already cleared, so these are normal member records). Wait `-SyncMinutes` (default 20 minutes; T-37 showed that waiting 20 minutes or more is reliable), then wait until all parts of the new snapshot are visible in `bronze_raw` through the SQL analytics endpoint. Before each read (every 2 minutes), sync the SQL analytics endpoint metadata (`refreshMetadata`; on failure, print one `WARN` line and continue). Transient read failures (`SqlException`, timeout, dropped connection) print one `RETRY` line and are read again in the next round (T-99; see "SQL analytics endpoint sync delay" below) | 21–60 minutes |
| 8 | `pl_daily` (`demo-daily.ps1`, default `-Agents A-01`) | About 15 minutes |

The whole run takes about 70–130 minutes.

**Irreversible operations:** soft delete in Eventhouse (`.delete table ... records`; cannot be undone), closing unprocessed proposals (they remain in WORM but cannot be reopened), and deleting rows from the mock-side tables. `DELETE` on Silver and Gold Delta tables can be undone while the Delta history (time travel) remains.

### nb_reset (`src/fabric/nb_reset`, `src/fabric/ama17_reset`)

| Requirement | Processing |
|---|---|
| ① Unprocessed proposals | `POST /api/demo/reset` on the proposal API (`src/propapi/ama17_propapi/reset.py`). Moves `pending_review`, `approved`, and `published` to `expired`, and `received` to `failed`, by transitions allowed in specification 5.6 (the reason and operator are written to WORM first; C8). It never moves anything towards approval, publication, or execution. It deletes the `open` rows (one unprocessed proposal per target and type) and `quota-*` rows (count limits) in the agent runner's Table `runs`. Run records and `correlation` are kept |
| ② Live data in scenario intervals | Compares each interval in the last `-ScanDays` (default 7 days, never before the switch time) with the generator's normal values (count, sum of kWh and balance, grid kWh, 0 events), deletes everything from the first differing interval (or T) onwards from Eventhouse (`Readings`, `FeederReadings`, `MeterEvents`, `RawIngest`), Bronze, Silver, and dated Gold, rebuilds [that interval, T) with normal values, and ingests it into `RawIngest` (`requestId` is `backfill-gap-reset-<time>`). `RawIngest` cannot be deleted while OneLake availability (Bronze) is enabled (Learn "Turn on OneLake availability"), so it is disabled once, deleted, re-enabled so that Bronze is re-emitted, and the script waits until the `bronze_raw` count equals `RawIngest`. Bronze is empty during that time, so avoid running at the `pl_daily` scheduled time (01:30 JST) |
| ③ Mock-side state | `ama17_mock.reset` in step 2 |
| ④ Member records | `custpush` and the sync wait in step 7 |

Path: the proposal store and the 2 Functions apps are on the private network (PE only), so they cannot be written from the operator's PC. `nb_reset` runs as a Fabric notebook and calls the proposal API through the managed PE `mpe-func-propapi` (created and approved by `3e-fabric-reset.ps1`). The function key is read, as the operator running the notebook, from the Key Vault secret `propapi-fabric-key` through `mpe-kv-ama17` (only users in `fabricRunnerPrincipalIds` can read it; same pattern as D-33). The route exists only when the app setting `AMA17_DEMO_RESET_ENABLED=true` (`enableDemoReset` in `infra/main.bicep`; demo environment only), and the body must contain `confirm: "DEMO-RESET"`, a reason, and an operator. It is not exposed through APIM.

First-time preparation (after approval): `3a-deploy.ps1` (`enableDemoReset` and the secret) → `3b-app-code.ps1` (proposal API) → `3b-mock-image.ps1` (image including `ama17_mock.reset`) and `3a-deploy.ps1` (new image) → `3e-fabric-reset.ps1` (managed PE and notebook) → `3e-fabric-reset.ps1 -Verify`.

## Immediate run of daily processing (`demo-daily.ps1`)

```powershell
.\demo-daily.ps1 @ctx -Plan
.\demo-daily.ps1 @ctx                    # pl_daily (nb_silver → nb_gold → nb_run_agent daily), default -Agents A-01
.\demo-daily.ps1 @ctx -Agents A-01,A-02,A-03
.\demo-daily.ps1 @ctx -Verify            # the latest pl_daily is Completed
```

The workspace, Lakehouse, and KQL database names are looked up in Fabric from the IDs in `fabric.json` and passed to `3e-fabric-alerts.ps1 -RunDaily`.

### SQL analytics endpoint sync delay (T-99)

The agent runner (`src/agentrun/ama17_agentrun/lakehouse.py`) reads Gold through the SQL analytics endpoint of Lakehouse `lh_ama17`. The endpoint's metadata sync can lag behind `nb_gold` writes. In T-95, A-01 in the scheduled run (16:56Z) and after the reset (02:16Z) read 11-15 and 11-30, although the Lakehouse had 12-01 and 12-02. Also, in step ④ of the reset, the endpoint still referred to the Bronze Parquet files that `nb_reset` had replaced, so reading `bronze_raw` failed with "the underlying location does not exist" and the script stopped (reading again a few minutes later succeeded). Measures:

- **Daily processing (route daily of `nb_run_agent`):** before POSTing to the agent runner, sync the metadata of the SQL analytics endpoint of `lh_ama17` in the same workspace (Fabric REST `POST /v1/workspaces/{workspaceId}/sqlEndpoints/{sqlEndpointId}/refreshMetadata`; the endpoint ID is `properties.sqlEndpointProperties.id` of the Lakehouse. It is called with the token of the user running the notebook (in a pipeline, the user who last modified it), so that user needs Contributor or higher on the workspace). For a 202 long-running operation, it checks the status of `x-ms-operation-id` at the `Retry-After` interval and waits up to 5 minutes. If the sync fails or times out, the run still starts (so the daily reconciliation does not stop; at worst it reads the previous Gold day as before), and this is recorded.
- **Items added to the record (`Files/runs/<correlationId>.json`):** `sqlEndpointSync` (`status` = `ok` / `partial` (some tables failed) / `failed`; `tables` = counts per state (`Success`, `Failure`, `NotRun`); `failed` = failed tables and error codes; `goldEnergyBalance` = the state of `gold_energy_balance` and the last time it was synced; `seconds`; `error` on failure), `lakehouseGoldDate` (the latest day of `gold_energy_balance` read directly from Delta with Spark; as in the agent runner, the largest day on or before the day before the data time), and `goldCheck` (`lakehouse` = the former, `runner` = `record.goldDate` in the A-01 response, `match`). If `goldCheck.match` is `false`, A-01 read old Gold, so run `demo-daily.ps1` again after the endpoint catches up.
- **Reset (step ④ of `demo-reset.ps1`, `Send-CustomerSnapshot` in `ops-common.ps1`):** call `refreshMetadata` before reading, and read again after transient failures within the wait limit (`-SyncMinutes` + 40 minutes). If it still cannot read at the limit, it stops with the last error. Non-transient failures, such as an expired sign-in, stop immediately.

## Certificates (`demo-certs.ps1`, D-52 in 04)

```powershell
.\demo-certs.ps1 @ctx -Verify                          # by default, whether they are valid beyond the end (UTC) of the presentation date 2027-01-10
.\demo-certs.ps1 @ctx -Plan -PresentationDate 2027-01-10
```

What is checked: the demo CA (`ama17-demo-ca`) and the client certificate (`ama17-mock-hes-client`) are in the mock-side Key Vault and valid beyond the presentation date; the client certificate chains to the CA and can be used for client authentication; the APIM named value `mock-hes-client-thumbprint` equals the client certificate's thumbprint; and the latest `hespush` run succeeded (it passes APIM mutual TLS). Only the public certificates (`cer`) and the named value are read; private keys are not read.

### How to recreate them

1. `..\postdeploy\3c-mtls.ps1 @ctx -Plan -RenewBefore 2027-01-11` (client certificates that expire before the presentation date are targeted for reissue; those expiring within 30 days are always targeted)
2. `..\postdeploy\3c-mtls.ps1 @ctx -RenewBefore 2027-01-11`: reissues the client certificate in Key Vault and updates the named value `mock-hes-client-thumbprint` to the new thumbprint (done in the same run, so the mismatch lasts a few seconds). If the CA expires before the presentation date, the CA must also be recreated (`3c-mtls.ps1` creates the CA only when none exists; in that case consult the architect)
3. Restart the mock side: the jobs read the certificate from Key Vault on every run, so the new certificate is used from the next run. For the screen app, use `az containerapp revision restart` (or wait for it to scale back to 0)
4. `3c-mtls.ps1 @ctx -Verify` and `demo-certs.ps1 @ctx -Verify`: confirm that `hespush` sends get 202 (the run succeeds). If the probe API was used, finish with `3c-mtls.ps1 -RemoveProbe`

## Rotating the Event Hubs SAS keys (`evh-sas-rotate.ps1`, (d)(e) of D-55 in 04)

The two keys of the rule `sas-fabric-listen` (Listen only) are used alternately, and the Fabric connection always holds only one of them. Pass to `-RenewKey` **the side the connection is not currently using** (shown by the last row of "SAS key rotation record" in 06-tasks.md).

```powershell
.\evh-sas-rotate.ps1 @ctx -ConnectionName '<connection display name>' -RenewKey SecondaryKey -Plan
.\evh-sas-rotate.ps1 @ctx -ConnectionName '<connection display name>' -RenewKey SecondaryKey
.\evh-sas-rotate.ps1 @ctx -ConnectionName '<connection display name>' -Verify
```

1. ① Regenerate the unused key (`az eventhubs eventhub authorization-rule keys renew ... --output none`; the CLI is not allowed to display the key)
2. ② Get that key into a variable only with `keys list --query secondaryKey -o tsv`, and update the credentials of the Fabric connection (`PATCH /v1/connections/{id}`, Basic, `skipTestConnection: true`; the connection test is skipped because Event Hubs has no public path). The variable is cleared immediately. If the API does not accept it, the script stops without going on to ④ (the old key is still valid) and shows the portal procedure. **In the 2026-11-07 run, the API returned `SkipTestConnectionNotSupported` (HTTP 400) for the EventHub connection**, so ② is done by the operator in the portal. The connection settings in "Manage connections and gateways" have no option to skip the connection test, and saving runs the test over the public path and fails with "Invalid connection credentials". The reliable path is to **create a new connection and switch the source**: in Eventstream `es_ingest`, "Edit" > settings panel of the source `src-evh-ingest` > "Create new", enter the namespace `evhns-ama17-dev-ins-001` and event hub `evh-ingest` (the existing connection is selected automatically, so set "Connection" back to "Create new connection"). Enter the connection name (for example `conn-ama17-evh-ingest-sas-<n>`) and the key name `sas-fabric-listen`; the operator pastes the new key, leaves "Skip test connection" checked, and presses "Create". Leave the Eventstream without publishing, and switch the source connection with `postdeploy\3e-fabric-ingest.ps1 -ConnectionName <new connection name>` (the source is recreated and does not inherit the Event Hubs read position; fill the intervals that arrived during the switch with `nb_backfill_gap`). Delete the old connection. **Record of the 2026-11-07 failure**: ① we thought the key had been replaced via "Edit connection" → "Connect" inside "Add source", but the new key could not read (either it was not saved or the pasted value was wrong), and a few minutes after ④ regenerated the primary key, receiving stopped (11:47Z to 13:30Z; Event Hubs diagnostic logs showed `invalidsignature`, about 700 UserErrors per 5 minutes). The ③ check had passed by counting reads on a link that had been open since before the regeneration. ③ now also looks at reads after `-SettleMinutes` (default 10 minutes) and at `UserErrors` being 0. ② With the second new connection, `invalidsignature` also continued. Copy the key from the "Primary key" (or "Secondary key") of `sas-fabric-listen` under "Shared access policies" of the event hub `evh-ingest`, not the namespace. It is not the "Connection string" or the `RootManageSharedAccessKey` key. The operator pastes the key; the key never passes through screen automation (Playwright) or records. Then run with `-AfterPortalUpdate` to perform ③ ④ ⑤ (this mode does not read the key):

   ```powershell
   .\evh-sas-rotate.ps1 @ctx -ConnectionName '<connection display name>' -RenewKey SecondaryKey -AfterPortalUpdate
   ```
3. ③ Confirm that the Eventstream source is Running and that Event Hubs `OutgoingMessages` is greater than 0 after the update (waiting up to `-CheckMinutes`). If this cannot be confirmed, do not go on to ④
4. ④ Regenerate the key that was in use until then to invalidate the old key, and do ③ again
5. ⑤ Write the displayed `RECORD` line (date, rule, key swap, result; the key value is not included) into "SAS key rotation record" in 06-tasks.md (the parent updates it)

When: after the demo (required, T-56), and when the users of the connection or the operators change. **If a leak is suspected**, run `-Emergency` immediately (regenerate both keys, accept that receiving stops, and fix the connection with the new PrimaryKey). If fixed within the Event Hubs retention of 1 day, no data is lost.

Keys are never shown on screen or written to output, files, or transcripts (`tests/unit/infra/ops-sas-rotation.Tests.ps1` checks that a fake key value does not appear in any output stream, transcript, error, or temporary folder, that renew runs with `--output none`, and that the key is sent only to the Fabric connection update).

## Removal and return to the private network ((f) of D-55 in 04, T-57)

The order for ending the SAS deviation (all steps are performed after the user's approval; deletions are run by the user).

1. Confirm that receiving can be stopped (stop the mock side with `demo-power.ps1 -Action Stop`). If replacing it with the production form (option B: extended feature level and workspace identity, VNet injection of the streaming connector), confirm receiving with the new source before continuing
2. Delete the Fabric connection (Fabric "Manage connections and gateways", or `DELETE /v1/connections/{connectionId}`). If an Eventstream source references it, remove the source first
3. Delete the rule `sas-fabric-listen` (`az eventhubs eventhub authorization-rule delete -g <rg> --namespace-name <namespace> --eventhub-name <hub> --name sas-fabric-listen`). Incremental Bicep deployment does not delete rules, so delete it explicitly
4. Set `infra/modules/event-hubs.bicep` back to `disableLocalAuth: true` and stop it creating the rule (the Bicep is changed in T-57), then redeploy with `3a-deploy.ps1 -Plan` (what-if) → approval → `3a-deploy.ps1`. Also remove the Azure Policy exemption `ama17-d55-eventhubs-localauth`
5. `3a-deploy.ps1 -Verify`: local authentication disabled, 0 rules on the hub, and the only namespace rule is `RootManageSharedAccessKey`
6. If also removing the demo reset path: redeploy with `enableDemoReset = false` in `infra/main.bicepparam` (the route returns 404; Bicep does not delete the secret `propapi-fabric-key`, so delete it), and delete the managed PE `mpe-func-propapi` and the notebook `nb_reset` in Fabric
