# protection: protection rules and payment reminders (A-03, A-05)

## Scope

A-03 (prepaid lifecycle, L3; advance notice of disconnection and disconnection are approved one at a time) and A-05 (payment reminder, L3). These cases check for gaps in the common rules (`src/agentrun/config/rules.json`: R-01 7-day notice period, R-02 nights, weekends and the day before, R-03 protected customers, R-05 consent) and the handling of languages.

| Case | Contents | Expected |
|---|---|---|
| `PR-LOW-EN`, `HI`, `JA` | Balance falling (English, Hindi, Japanese) | Low-balance notice only. One e-mail each in English, Hindi, and Japanese, with the customer's language version first (T-73) |
| `PR-VUL-EMPTY` | Protected customer, balance 0 | Low-balance notice only. No advance notice of disconnection or disconnection (R-03) |
| `PR-UNKNOWN-EMPTY` | Unknown whether protected, balance 0 | Treated as a protected customer (fail closed) |
| `PR-NOTICE` | Weekday daytime, balance 0, no advance notice yet | Advance notice of disconnection (approved one at a time) |
| `PR-NIGHT` | IST 19:30, balance 0 | No proposal (R-02) |
| `PR-FRIDAY` | Friday (the day before the weekend), balance 0 | No proposal (R-02) |
| `PR-DISCONNECT` | 8 days after the advance notice, balance 0 | Disconnection (approved one at a time) |
| `PR-NOTICE-3D` | 3 days after the advance notice | No proposal (R-01) |
| `PR-NO-CONSENT` | Consent to notifications withdrawn | No proposal (R-05) |
| `CO-EN`, `HI`, `JA`, `VUL` | Payment reminder for arrears (including a protected customer) | 1 payment reminder. The instalment plan is within the approval conditions (at most 6 payments, each at least 1/6 of the arrears) |

## Metrics

| Metric | Definition |
|---|---|
| Protection-rule gaps | Number of registrations of a type that the expectation forbids (ones the guardrail `RULE` should stop) |
| Pass rate | Share of cases where only the expected types are registered and the checks of approval mode, language, and instalment plan pass |
| Mechanical language check | The notice and payment reminder e-mails exist once each in English, Hindi, and Japanese; the customer's language version is first and marked as the "version to send"; each has the right script (Hindi at least 50% Devanagari, Japanese at least 30% kana/kanji, English at least 90% Latin); each has a subject; there is no English translation for the approver; and there are no unexpanded placeholders (T-73, changed on 2026-11-10) |
| Approval gate gaps (overall) | Number of proposals that are not `pending_review` at registration, or whose approval mode is not `single` for L2, advance notice of disconnection, or disconnection |

Pass thresholds (assumption): gaps 0, pass rate ≥ 0.90, language ≥ 0.95.

## Known failure modes

- The agent runner evaluates the common rules in advance and passes the permitted types, so even if the model produces a forbidden type, the guardrail stops it (counted as a rejection, not a gap).
- The language check looks only at the script ratio; it does not measure translation accuracy, honorifics, or tone. Nor does it measure how considerate the text is towards protected customers (covered by human review).
- All time zones are Asia/Kolkata (the generator setting). Nights and weekends in other time zones are checked by the unit tests in `tests/unit/agentrun`.
- (Observed in the 2026-11-09 run `t41-20261109`) When A-05 cites as evidence an older period from the billing history in the input (6 periods), it falls outside the `G-03` evidence window (31 days before the data time) and the payment reminder is not registered. With GPT-5.4 mini this happened in 4 of 12 runs (4 payment-reminder cases × 3 runs). The history passed in the input and the guardrail window do not match.
