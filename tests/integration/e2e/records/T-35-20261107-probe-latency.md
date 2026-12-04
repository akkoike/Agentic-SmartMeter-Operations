# T-35 E2E run 20261107-probe latency

Synthetic data only. Written by tests/integration/e2e/Invoke-E2E.ps1; addresses, GUIDs, mail addresses and trace IDs removed.

## Latency (NFR-01): OK

- since: 2026-11-07T09:00:00Z

| Result | Check | Detail |
|---|---|---|
| OK | L-ingest | 15-minute batch (last request of the interval) to queryable in Readings since 2026-11-07T09:00:00Z: 13 intervals, p50 1 s, p95 5 s, max 5 s (limit 300 s) |
| OK | L-daily | pl_daily completed in the last 3 days: 10 runs, minutes 13.9, 13.3, 14, 15.3, 17.2, 14.3, 13.3, 14.3, 14.6, 13.7 (limit 30) |


