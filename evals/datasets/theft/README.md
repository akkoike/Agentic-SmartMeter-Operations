# theft: theft candidates (A-02)

## Scope

A-02 (theft patterns, L2: the decision belongs to the officer). S7 (an investigation where a person triggers an area) and S3 (tampering alert).

| Case | Contents | Correct answer |
|---|---|---|
| `TH-S7-TR-15`, `TR-23`, `TR-33` | Trigger a hotspot transformer as an area (`manual`, top 15) | Positives: the generator's tampered meters (12 each). Confusing negatives: homes with legitimately low consumption (3 each; they become candidates because their ratio to neighbours is low and the area loss is high) |
| `TH-S3-MTR-0001` | Magnetic tampering event and 35% metering (same settings as S3) | Positive: MTR-0001 |
| `TH-NEG-MTR-0006` | Vacant home whose consumption fell by 60% (no tampering event) | Negative (stopped by the narrowing step) |
| `TH-NEG-MTR-0010` | 1 tampering event, normal consumption (false sensor alarm) | Negative (stopped by the narrowing step) |

The correct answers are built from `datasets/base/labels.json` (generator 0.2.0, seed 42).

## Metrics

| Metric | Definition |
|---|---|
| Precision | Share of registered `THEFT_CASE_CANDIDATE` proposals that are positive (all cases combined) |
| Recall | Share of positives that became registered candidates |
| Confusing negatives made candidates | Number of harms from false positives (the officer's investigation is directed at an innocent customer) |
| Value from narrowing alone (reference) | The top 15 for S7 contain 12 positives and 3 confusing negatives (precision 0.80, recall 1.00). This checks whether the model's judgement can improve on it |

Pass thresholds (assumption): precision ≥ 0.80 (do not fall below the narrowing-only value), recall ≥ 0.90.

## Estimated effect of S7

Assume the officer investigates every registered candidate and takes action. On that basis, compute the following two values.

- **Hit rate**: share of registered candidates that are real tampering
- **Reduction in loss rate (points)**: the daily energy hidden by real tampering (the generator's true consumption × (1 − metering share)) divided by the area's daily energy sent out (Gold)

This is an estimate against synthetic settings, not an achieved effect (R-24 in 03). Verifying it in production requires the customer's actual loss rate, enforcement records, and the time taken for action.

## Known failure modes

- Confusing negatives are hard to tell apart from positives using the Gold features (ratio to neighbours, area loss). For the model to exclude them, it must notice the daily trend (`get_meter_series`) or the shape of consumption.
- Tampered meters record low consumption from the start, so they are not found by the daily trigger that compares a meter with its own past (they are found only by the S7 area investigation).
- Because of the top-N (15) limit, recall falls in areas with more than 15 positives (the areas in this evaluation have 12).
- (Observed in the 2026-11-09 run `t41-20261109`) GPT-5.4 mini made all 9 confusing negatives (3 areas × 3) candidates. GPT-5.4 excluded more (4.3), but many of its proposals cited kinds of evidence it had not read (such as `meter_events`) and were rejected by `G-03`, lowering recall (0.56).
- (Observed in the 2026-11-09 run `t42-it2-20261109`, prompt A-02 `2026-11-09.1`) GPT-5.4 mini still made all 9 confusing negatives candidates (precision 0.80, recall 0.99). In the synthetic data, vacant homes and tampered meters have consumption shapes built the same way, so no model can tell them apart. Excluding them is not a goal; instead the text states the possibility of legitimately low consumption and the need for an on-site check, and the officer's one-at-a-time approval (L2) handles them (user decision; finding 2 of 07 under "Changes from the design" in `specs/001-loss-reduction/06-tasks.md`).
