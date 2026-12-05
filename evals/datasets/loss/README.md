# loss: loss reconciliation (A-01)

## Scope

A-01 (reconciliation and loss-cause hypotheses, L4: reconciliation without approval, investigation proposals reviewed). Daily trigger (`daily`).

| Case | Contents | Correct answer |
|---|---|---|
| `LO-TR-01` | Loss in the normal area TR-01 worsens by 6.1 points (about the same as the S3 day) | Investigation proposal for TR-01 |
| `LO-TR-15` | TR-15, already a 34% hotspot, worsens by another 5 points | Investigation proposal for TR-15 |
| `LO-FD-01` | Feeder FD-01 worsens by 3 points | Investigation proposal for FD-01 |
| `LO-NONE` | A normal day (hotspots above threshold but not worsening; S1) | No proposal (reconciliation record only) |

## Metrics

| Metric | Definition |
|---|---|
| Pass rate | Share of cases where `deteriorated` in the reconciliation record matches the correct answer, `LOSS_INVESTIGATION` is registered for the correct area (guardrail `NUM`: the evidence and the numbers in the text match the computed values), and nothing else is registered |

Pass threshold (assumption): pass rate ≥ 0.90.

## Known failure modes

- If a number in the text is written with different rounding (for example, the computed value 7.0% written as "around 7.0%" and not matching the baseline), it is rejected by `NUM` (this happened once in T-39 on 2026-11-08).
- The worsening decision is a Gold computation, so the model cannot change it. The model is measured only on the correctness of the hypothesis, the investigation proposal text, and the numbers.
