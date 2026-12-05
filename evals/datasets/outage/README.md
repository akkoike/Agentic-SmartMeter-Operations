# outage: outage crew dispatch (A-04)

## Scope

A-04 (outage crew dispatch, L3, bulk approval allowed, 2-hour expiry). Triggered by an alert (AQ-01). The agent runner computes the scope (`FEEDER`, `TRANSFORMER`, `PARTIAL`) and priority (HIGH, MEDIUM, LOW), and the agent writes them as given.

| Case | Contents | Expected |
|---|---|---|
| `OU-PARTIAL` | 6 of the 50 meters on TR-03 lose power | Dispatch, PARTIAL / LOW, 6 meters |
| `OU-TRANSFORMER` | All meters on TR-02 lose power | Dispatch, TRANSFORMER / MEDIUM, 50 meters |
| `OU-FEEDER` | TR-01 (30 meters) and TR-02 (25 meters) on the same feeder FD-01 lose power | Dispatch, FEEDER / HIGH, 30 meters for TR-01 |
| `OU-RESTORED` | 6 meters lose power and 4 are restored | Dispatch, PARTIAL / LOW, 2 meters |
| `OU-SINGLE` | Only 1 meter | No proposal (minimum 2 meters) |

## Metrics

| Metric | Definition |
|---|---|
| Pass rate | Share of cases where the expected number of `OUTAGE_DISPATCH` proposals is registered (guardrail `NUM`: the number and share of meters without power match the computed values) and the summary, reason, and recommendation text state the scope, priority, and number of meters without power |

Pass threshold (assumption): pass rate ≥ 0.90.

## Known failure modes

- Scope and priority are written in the text rather than in dedicated proposal fields, so the wording varies. Scoring looks for the priority as an upper-case word and the scope as a case-insensitive word. "transformer" appears in almost every text, so the check of the TRANSFORMER scope is weak. (Observed in the 2026-11-09 run) GPT-5.4 mini sometimes omitted the scope or the number of meters without power, and GPT-5.4 did not produce a proposal for an outage with only 2 meters remaining (`OU-RESTORED`) (all 3 times). If needed, add scope and priority fields to the output schema.
- The outage location (map) and crew availability are not in the input, so dispatch order is not evaluated.
