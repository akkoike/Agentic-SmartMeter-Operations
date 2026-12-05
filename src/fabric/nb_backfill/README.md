# nb_backfill (loading the past 30 days, T-66)

A notebook that creates the past 30 days of data with the generator (the `ama17_data` wheel, T-63) and loads it into Eventhouse `RawIngest`. The `RawIngest` update policy (T-62) routes it to `Readings` and `FeederReadings`, and it appears in Bronze through OneLake availability and shortcuts. It corresponds to design document 7.4.5 and D-66 (c) in 04.

## Flow

1. `ensure_dataset`: writes the dataset and manifest to `Files/backfill/<version>-seed<seed>-<end time>-<days>d-<meters>m/` in `lh_ama17`. If a manifest with the same version and configuration exists, it is reused without regeneration (this makes reruns after `nb_reset` faster).
2. `write_messages`: reshapes the 15-minute values and grid metering values into contract C2 messages (the same shape as the JSON that APIM sends to Event Hubs) and writes them per UTC day to `c2/c2-YYYYMMDD.jsonl`. `requestId` is `backfill-<runId>` and the `batchId` prefix is `bf-<runId>`.
3. Each daily file is ingested one at a time with `.ingest async into table RawIngest`. On this capacity only one ingestion command can run at a time (`CapacityPolicy/Ingestion`). Sending in parallel fails with throttling (Throttled), so the notebook waits for each file to finish and, if throttled, waits and retries.
4. Days already in `RawIngest` are skipped. Each file is a single ingestion (all or nothing), so rerunning after a failure loads only the missing days.
5. The run record (Python version, generator version, manifest SHA-256, counts, seconds per stage) is written to `Files/backfill/reports/report-<runId>.json`.

Events (I-02) and member records (I-04) are not included. The generator's dataset has no event file, and member records are sent through I-04.

## Running

```powershell
$c = @{ SubscriptionId = '<id>'; ExpectedTenantId = '<id>'; ExpectedAccount = '<upn>' }
.\infra\scripts\postdeploy\3e-fabric-notebooks.ps1 @c -Notebook nb_backfill -Plan     # show what will be created or updated
.\infra\scripts\postdeploy\3e-fabric-notebooks.ps1 @c -Notebook nb_backfill           # create or update the notebook definition
.\infra\scripts\postdeploy\3e-fabric-notebooks.ps1 @c -Notebook nb_backfill -Run      # run and wait for completion
.\infra\scripts\postdeploy\3e-fabric-notebooks.ps1 @c -Notebook nb_backfill -Verify   # check the counts in Eventhouse
```

The demo reset order is `nb_reset` → `nb_backfill` → all parts of I-04 → `pl_daily`.

## Handing over the switch time

The mock side's live data starts at the end of the backfill (the switch time). If the two do not line up, Eventhouse ends up with gaps or duplicates.

- The switch time is `end` in the generator configuration (default `2026-11-02T00:00:00Z`). `nb_backfill` writes it to `switchTime` in the run record.
- The mock side passes the environment variable `AMA17_MOCK_SWITCH_TIME` at deployment (`infra/main.bicepparam`) to `AMA17_SWITCH_TIME` of the Container Apps job. If unset, the generator's `end` is used, so with the default configuration no setting is needed.
- If you change the generator configuration (`end`, `days`), set the `switchTime` value in `AMA17_MOCK_SWITCH_TIME` and redeploy the infrastructure.

## Refilling missing live intervals (`nb_backfill_gap`, T-31)

Intervals after the switch time where live data did not reach Eventhouse (for example, while Eventstream had no destination; open issue #21 in `06-tasks.md`) are filled with `nb_backfill_gap`.

- Only 15-minute intervals with no data at all are rebuilt, advancing one interval at a time from the state at the switch time, as the mock side does. This is limited to periods when no scenario was injected (the effects of a scenario cannot be reproduced by the generator alone).
- Intervals that are only partly present are reported, not filled, to avoid duplicates. `requestId` is `backfill-gap-<runId>`.
- Bronze reflects RawIngest into OneLake (target 5 minutes), so confirm the Bronze update with `3e-fabric-notebooks.ps1 -Notebook nb_backfill_gap -Verify` before running `nb_silver`. The full reset is `infra/scripts/postdeploy/3g-demo-data.ps1`.

## Checking that the generator matches

Confirm that the manifest SHA-256 for the same version and configuration matches on Fabric (Linux) and locally (Windows) (D-66 in 04). The generator always writes LF line endings. The values for the 0.2.0 default configuration (30 days, 2,000 meters) are in the T-66 row of `06-tasks.md`.
