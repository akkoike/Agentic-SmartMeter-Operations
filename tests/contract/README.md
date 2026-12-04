# Contract test (contract C2, T-67)

Checks that the mock-side path (live) and the loading of past data (`nb_backfill`) deliver the same JSON to Bronze for the same interval ((c)② of D-66 in 04).

```powershell
.venv\Scripts\python -m pytest tests/contract -q   # requires the .NET SDK (skipped if missing)
```

## The two paths compared

| Path | How it is built |
|---|---|
| Live (via APIM) | The mock meter (`ama17_mock.simulate`) writes to Table, and `hespush` (`ama17_mock.push`) builds the CIM XML. That XML is run through the C# of the same policies that are deployed (`infra/apim/policies/i01` to `i03`) using the local .NET harness (`tests/unit/apim/harness/policy_harness.py`) |
| Past data (`nb_backfill`) | Rows from the generator with the same version, seed, and configuration, wrapped with `ama17_data.contract.iter_messages` |

The target is 3 intervals of the default configuration (2,000 meters). The S3 scenario is injected from the 2nd interval, so normal values, missing values (`MISSING`), `ESTIMATED` on recovery, balances, and events (`MAGNETIC_TAMPER`) are included.

## How they are compared (`ama17_data.contract.comparable`)

- For each kind of data (`readings`, `feeder-readings`, `events`), the rows of all batches are merged into one, sorted by row identifier (`meterId` + `intervalStart` for meter readings, `assetId` + `intervalStart` for grid metering values, `eventId` for events), and compared. How messages are split into batches is not compared
- Fields determined by the path (`requestId`, `batchId`, `sentAt`) are not compared. `hesId` and `schemaVersion` are compared
- Numbers are compared as decimal values (`0` and `0.0`, `412.50` and `412.5` are equal). Presence of keys, strings, and booleans are compared for exact match

The test also confirms that changing one generator (in the test, the noise on one side is changed by 0.1%) makes the comparison fail. In real operation, the mock-side image and `nb_backfill` use the same wheel version (T-17, T-66) and reconcile the manifest hashes.
