# ama17-data (sample data generator)

A generator that creates synthetic data for the demo (smart meter 15-minute values, events, grid metering values, member records, and bills). It runs on the standard library only. All values are synthetic data based on assumptions, not customer figures.

## Usage

```powershell
$env:PYTHONPATH = 'src/data'
.venv\Scripts\python -m ama17_data generate --out .data/sample   # 2,000 meters, 30 days (output goes to .data/, which is not tracked by Git)
```

The output `manifest.json` contains the generator version, configuration, counts, and the SHA-256 of each file. The mock side (T-17) and `nb_backfill` (T-66) run with the same version, seed, and configuration and reconcile their manifests (D-66 in 04). Line endings are always written as LF regardless of OS, so the hashes match on Windows and Linux (Fabric, containers).

## Wheel and version

- The version is defined only by `__version__` in `ama17_data/__init__.py`. `pyproject.toml` and the manifest read this value.
- If you make a change that alters the generated values, bump the version and add the new version's fingerprint to `PINNED` in `tests/unit/data/test_version_pin.py`. Do not rewrite the fingerprints of existing versions. If you change values without bumping the version, this test fails.
- The wheel is pure Python with no dependencies (`py3-none-any`) and requires Python 3.11 or later (Fabric Spark Runtime 1.3 uses 3.11; Runtime 2.0 uses 3.13).

```powershell
.\src\data\build-wheel.ps1           # builds src/data/dist/ama17_data-<version>-py3-none-any.whl
.\src\data\build-wheel.ps1 -Verify   # runs the unit tests in 3.11 and 3.13 environments containing only the wheel, and checks that the output matches src
```

`-Verify` uses `uv` (`requirements-dev.txt`) to create verification environments in `.data/wheel-test/`. Nothing is deployed to Azure.

## Contract C2 (`ama17_data.contract`)

Builds messages in the same shape as the JSON that APIM sends to Event Hubs after validating and reshaping the I-01 to I-03 CIM XML (policies: `infra/apim/policies/i01-readings.xml`, `i02-events.xml`, `i03-feeder-readings.xml`).

- `interval_messages` / `iter_messages`: messages for one interval (or a period). I-01 is one batch per feeder per interval (up to 500 meters), I-03 is one message per interval, and I-02 covers only intervals that have events.
- `backfill_ids(run_id)`: the `requestId` (`backfill-<runId>`) and `batchId` prefix (`bf-<runId>`) for `nb_backfill`.
- `comparable(messages)`: for the contract test (T-67). Ignores fields determined by the path (`requestId`, `batchId`, `sentAt`) and how messages are split into batches, and compares numbers as decimal values.

The default `sentAt` is the end time of the interval (an assumption for loading past data; live sending uses the send time).

## Billing and the data time (T-97)

Postpaid bills cover the `billing_periods` (6) months before the month of the base time (`as_of`), with payments up to that day.

- The default base of `Dataset.billing()` is the generator's end (`config.end`, 2026-11-02). The outputs (`billing.jsonl`, the summary collection rate of 80.44%, and the version 0.2.0 fingerprint) are the same as before T-97.
- Each time the mock-side `custpush` sends member records, it creates bills, `arrearsAmount`, and `daysPastDue` with `Dataset.customers_at(<data time>)` (for example, in December, 2026-06 to 2026-11; the 2026-10 period is paid according to the payment pattern, and the 2026-11 period is not yet due). It does not rewrite the generator's customers.
- For the same customer and month, the bill amount, due date, and payments (amount and date) are the same whatever the base time. The 6 months of the default window (2026-05 to 2026-10) keep the 0.2.0 random sequence (one per customer, used in period order); other months use a per-month random sequence `rng(seed, "billing", meterId, "YYYY-MM")`. The base time decides only "whether it was paid by that day".
- `python -m ama17_data collection --as-of <data time> [--due-before <date>] [--periods 2026-05,...]` outputs the collection rate for that base (periods due before `--due-before`) as JSON. `infra/scripts/postdeploy/3g-demo-data.ps1 -Verify` uses it.
- Bills for a changed base time are pinned by `PINNED_AS_OF` in `tests/unit/data/test_version_pin.py`.
