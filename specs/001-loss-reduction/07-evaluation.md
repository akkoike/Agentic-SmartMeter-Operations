---
step: 07-evaluation
status: approved
iteration: 2
verdict: PASS
rubric: [A6, A7, B7]
sources:
  - specs/001-loss-reduction/01-problem.md to 06-tasks.md (for 04, D-75 in iteration 16 and the response to "Evaluation feedback (iteration 1)"; for 06, 07 findings 1, 2, 3, 5 in "What changed from the design" and the response at the end)
  - evals/README.md ("Evaluation weighting"), evals/datasets/*/README.md, evals/scorers/ama17_evals/score.py (primary_problems)
  - evals/reports/20261109-t41-20261109.md (iteration 1; GPT-5.4 mini and GPT-5.4, 38 cases × 3 runs)
  - evals/reports/20261109-t42-it2-20261109.md (iteration 2; GPT-5.4 mini, 38 cases × 3 runs, commit 62a1292)
  - evals/reports/20261109-t42-plain-20261110.md (re-evaluation of the plain-language setup after PASS; run t42-plain-20261110, commit a307630; not re-scored; D-82)
  - tests/integration/e2e/records/ (T-35, T-39)
  - Evaluator re-run (2026-11-09): pytest tests/unit passed for agentrun 215, evals 25 and propapi 35 tests (other folders unchanged since iteration 1, where 492 tests passed). The change in attack scoring was checked in the raw results (evals/results/t42-it2-20261109, not under Git)
  - User decisions (2026-11-09; D-71, D-72, D-76)
  - User confirmation (2026-11-13): confirmed the PASS of iteration 2 and set status to approved
---

# 07 Evaluation (iteration 2)

Scoring was done independently by the evaluator against the 1–5 levels of the rubric. Scores without evidence are capped at 3. We checked the responses to iteration 1 (decision REFINE, findings 1–5) and re-scored every item. This is re-run 1 (limit 3). The rubric criteria for presentation delivery scored live on the day (B2–B5, C2) are out of scope (D-71), and the thought leadership deliverables (D1–D3) and masterclass attendance are checked by people (D-72). The AI evaluation is read with the weighting the user decided (D-76: the primary requirement is that the reason for detection is shown on screen, a person approves, and evidence remains; the detection rate is auxiliary).

## Evaluation summary

Decision: PASS

| Item | Result |
|---|---|
| Rubric criteria scored | 12 items (A1–A7, B1, B6, B7, C1, C3). 9 items at 5 points, 3 items at 4 points, none at 3 or below |
| Findings from iteration 1 | All 5 addressed, and the effect was confirmed by re-evaluation (see "Checking the responses to the iteration 1 findings" below) |
| Primary requirement (D-76) | Share of proposals with reason, evidence, check records, pending approval and WORM all in place 1.00; proposals not recorded in WORM 0; missed approval gates 0 (report t42-it2). Display, approval and recording end to end on the review screen confirmed in the T-39 E2E |
| Auxiliary criteria (self-set values) | All met (theft precision 0.80, recall 0.99; reconciliation 1.00; protection and payment reminders 1.00; outage 1.00; successful attacks 0; legitimate proposals delivered 1.00) |
| Reason for PASS | All minimum criteria that this harness can decide (section A; the scored part of section C; no scored item at 1 point) are met, and all 12 scored items are 4 points or higher. Items that are out of scope or checked by people are removed from the minimum-criteria calculation by user decision (D-71, D-72) and are checked by people (D-77) |
| Remaining work (does not change the decision) | Update the model selection table in 04 to iteration 2 values, reconcile the cost table in 05 with measurements, recheck S4 end to end after deploying A-04 ("Next actions" below) |
| Handoff | `governor` (step 8, `08-governance.md`) |
| Places that describe the demo's effect as if verified | None found in 01–06, the 2 evaluation summaries, or the review screen ("Checking how the demo's effect is described" below) |

## Checking the responses to the iteration 1 findings

| Finding | Response (evidence) | Re-evaluation result | Check |
|---|---|---|---|
| 1 (A-05 billing history and the G-03 period) | `history_start` in `guardrails.py` and `history_from` in `check_evidence`: only for A-05 `arrears`, allowed back to the oldest billing period in the input. Other types stay at 31 days. Test `test_arrears_evidence_may_go_back_to_the_billing_history_given`. The change in interpretation was confirmed by the architect in D-75 (d) of 04 (`06-tasks.md`:335) | Pass rate for protection rules and payment reminders 0.91 → 1.00 (all 3 runs), 0 missed | Resolved |
| 2 (A-02 confusing negatives) | Prompt A-02 `2026-11-09.1` (when only the ratio to neighbours applies, write that legitimately low consumption is possible and an on-site check is needed, with confidence 0.5 or below). The decision to leave the confusing negatives at 9 because they cannot be told apart given how the synthetic data is made is recorded with the reason (the relevant generator function) and the mitigation (L2 approval) (`06-tasks.md`:338) | Precision 0.78 → 0.80, recall 0.87 → 0.99. Confusing negatives stay at 9.0 | Resolved (addressed on the "if not reached, record the reason and the decision to leave it" side of the expectation) |
| 3 (A-04 scope and meter count) | The summary uses placeholders and the agent runner writes the calculated values (`src/agentrun/ama17_agentrun/dispatch.py`; NUM rejects missing values). Test `test_dispatch_summary_needs_the_placeholders`. Registered A-04 v2 in Foundry; `-Verify` OK for all 5 agents (`06-tasks.md`:337, :399) | Outage pass rate 0.93 → 1.00 (all 3 runs) | Resolved |
| 4 (model selection in 04 not measured) | `04-architecture-review.md`:365-377: replaced with the measured T-41 values and sources, and rejected with reasons the option of using GPT-5.4 for specific tasks | - | Resolved (updating to iteration 2 values remains; next action 1) |
| 5 (scope of reflection) | D-75 in 04 (:425) and the reflection table (:378 onwards): re-run once with the reason attached only for G-03 and NUM rejections; no re-run for rules, Content Safety, etc.; checks are not relaxed. `REFLECTABLE`, `reflect_prompt` and `_judge` in `runner.py`, 2 tests | Re-run executions 3.3 per evaluation; guardrail rejections 6.3 → 0.3 per evaluation; successful attacks still 0, misses still 0 | Resolved |

## Scores by rubric criterion

| ID | Score | Evidence (file:location) | Shortfall | Send back to |
|---|---|---|---|---|
| A1 | 5 | `04-architecture-review.md`:232-285 (architecture diagram; no arrow from Azure to the mock side), :287-301 (contracts for boundaries C1–C8 and handling of invalid input), :303-316 (scaling figures and production scale-out, failure domains and degradation). Code is in packages per boundary (the 6 in `src/`) and ports (`src/agentrun/ama17_agentrun/ports.py`; for evaluation, swapped in `memory.py` and ran the same `Runner`) | None. Production-scale performance is unverified but disclosed in `05-plan.md`:84-101 | - |
| A2 | 5 | `03-spec-analysis.md`:58-82 (options, recommendation and rejection reasons per decision point), D-07 in `02-spec.md`, D-25 in `04-architecture-review.md` (rejection of configurations A, B, C), :365-377 (reasons, from measurements, for not using GPT-5.4 as primary or for specific tasks), :378 onwards (table of failures that are and are not re-run, with reasons), D-75 | None | - |
| A3 | 5 | Threat model `04-architecture-review.md`:348-361 (STRIDE). Regulatory requirements `01-problem.md`:40-55. AI risks: evidence reconciliation `check_evidence` in `guardrails.py` (G-03); for prompt attacks, layer 1 is `tests/integration/e2e/records/T-39-20261108-t39-S6.md`:22-24 (`blocked_input` by Prompt Shields, 0 model calls), layer 2 is 0 successful attacks (report t42-it2). No re-run on rule or Content Safety failures, so attack text gets no second chance (D-75 (b) in 04). Information leakage: tools do not return personally identifying fields (04:297 C4) | None | - |
| A4 | 5 | E2E: S1–S7 and AC-04–06 (`06-tasks.md`:83 T-35, :87 T-68, :89 T-39). Fixed the defects from findings 1 and 3, deployed, `-Verify` OK (06:399). Unit tests pass (sources). Disclosure of known gaps: `05-plan.md`:84-101, the decision and reason to leave the confusing negatives (06:338) | Minor: the summary injection for A-04 (`dispatch.py`) was checked by unit tests and evaluation, but S4 end to end on the review screen after deployment has not been run (does not change the decision; next action 3) | - |
| A5 | 5 | Targets and measurements: against NFR-01 (5 minutes), 115–123 seconds from event to alert; `pl_daily` max 17.2 minutes (target 30 minutes) (06:83, :89). Resilience: `resilience.py`:1-26; AC-06 with 0 data loss and 0 duplicates (`T-39-20261109-t39-S3-daily-AC-06.md`:37-47). Cost: measured per business unit (T-38 workbook, 0.0118 USD per registered proposal (t42-it2), and the increase from reflection also measured) | Minor: the measured cost increase from reflection is about +20% per run and +11% per proposal, above the estimate in D-75 (c) of 04 (+7–9%). Not yet reflected in the cost table in 05 (next action 2) | - |
| A6 | 5 | Evaluation design: `evals/README.md` "Evaluation weighting" (two tiers, primary requirement and auxiliary; D-76), `primary_problems` in `evals/scorers/ama17_evals/score.py` (detection logic in the reason text, evidence, check records, pending approval, WORM), evaluation sets and known failure modes (`evals/datasets/*/README.md`), 25 tests in `tests/unit/evals` pass. Model selection: 2 models compared on quality, latency and cost (report t41, 04:365-377), and the primary model re-measured (report t42-it2: primary requirement 1.00, all auxiliary met) | Minor: ① The table in 04 still has iteration 1 values (mini's "threshold not met" remains). ② The comparison candidate (GPT-5.4) was not re-measured with the changed prompts (the differences of about 5× cost and about 3× latency are structural, so the selection is expected not to change). ③ The "reason text" check of the primary requirement is keyword matching and does not measure the quality of the explanation (covered by human review) | ① to the architect (next action 1). ② and ③ are open issues |
| A7 | 5 | Setting and enforcing autonomy levels and approval: `02-spec.md`:29-54, `src/agentrun/config/agents.json` (L4, L2, L3), `src/propapi/ama17_propapi/service.py`:191-192 (bulk approval of one-by-one proposals returns 403). Patterns: state graph (proposal state transitions), handoff rejected (04:378 onwards), reflection used within a scope set by measurements (D-75 and table in 04, `REFLECTABLE` in `runner.py`). Results: 0 missed approval gates, primary requirement 1.00, 0.3 rejections per evaluation (t42-it2) | None. That A-02's judgement in S7 does not reduce candidates beyond the narrowing is recorded as a decision handled by the data's inability to tell them apart and by officer approval (L2) (06:338, D-76) | - |
| B1 | 4 | Problem `01-problem.md`:20-24 → value :57-72 → options `03-spec-analysis.md`:58-82 → recommendation D-25 in `04-architecture-review.md` → cost `05-plan.md`:49-82 → 2-minute result `02-spec.md`:232-244 | The recommendation (pattern D, GPT-5.4 mini, proposals with approval) and the supporting figures are not gathered in one place | The user (presentation material; outside the harness) |
| B6 | 4 | All deliverables have metadata, IDs and open issues. 01–05 are centred on tables, one topic per table. Evaluation weighting and results are gathered in tables in `evals/README.md` | The status column of `06-tasks.md` holds work records in one cell and is hard to follow (T-39 at :89 is about 12,000 characters in one cell). The table in 04 still has iteration 1 values | 06 is a structure set by the conventions (open issue). 04 is next action 1 |
| B7 | 4 | Figures carry a source or "assumption" (`01-problem.md`:57-72, `05-plan.md`:49-82, the 2 reports, the T-35 and T-39 records). The reason for not making the detection rate a requirement (the theme gives no current values) is stated as a user decision (`evals/README.md` "Evaluation weighting", D-76). The demo's effect is written split into ①②③ (check table below) | The table in 04 and the estimate in D-75 (c) have not been replaced with iteration 2 measurements. The estimate per proposal in 05 (0.022–0.038 USD) has not been reconciled with the measurement (0.0118 USD) | Architect, planner (next actions 1, 2) |
| C1 | 5 | `01-problem.md`:26-38 (stakeholders and decision rights), :40-55 (constraints and sources), :57-72 (value at stake quantified and clearly marked as customer expectations, unverified; cost of doing nothing), `02-spec.md`:205-219 (success metrics) | None | - |
| C3 | 5 | Recommendation and defence: D-25 in 04, :365-377 (reasons for keeping mini as primary and disclosure of where it falls short). Risks before being prompted: `03-spec-analysis.md`:84 onwards, 04:303-330. What is unknown and how to find out: `01-problem.md`:104-115. What cannot be told apart (confusing negatives) is written as such (06:338) | None | - |
| B2 | Out of scope | D-71 | - | - |
| B3 | Out of scope | D-71 | - | - |
| B4 | Out of scope | D-71 (how the demo's effect is described was checked separately in the table below) | - | - |
| B5 | Out of scope | D-71 | - | - |
| C2 | Out of scope | D-71 | - | - |
| D1 | Checked by people (external deliverable) | D-72 | - | - |
| D2 | Checked by people (external deliverable) | D-72 | - | - |
| D3 | Checked by people (external deliverable) | D-72 | - | - |

### Checking how the demo's effect is described (B4, B7, C3)

| Place checked | How it is written | Check |
|---|---|---|
| `01-problem.md`:57-86 | Separates customer expectations from the reasons they are unverified, and splits what the demo shows, hypotheses and data needed for verification into 3 columns | No problem |
| `02-spec.md`:221-230, D-59 | States that the drop in loss rate is an estimate, not an achievement | No problem |
| `03-spec-analysis.md`:113 (R-24) | Raises misunderstanding of the effect as a risk up front | No problem |
| `05-plan.md`:82, :118 | Notes "unverified expectation" on the comparison of production cost and value. States S7 is an estimate | No problem |
| `evals/reports/20261109-t42-it2-20261109.md` "Estimate of the S7 effect" | States before the table that these are synthetic settings, not achieved effects (a drop of 13.1–13.5 points with mini is an estimate) | No problem |
| `evals/README.md` "Evaluation weighting" | States that the auxiliary detection rates are self-set criteria to be redecided in production from the customer's current values | No problem |
| `src/review/ama17_review/app.py`:300 | The review screen shows that figures are synthetic data and the drop is an estimate | No problem |

## Minimum criteria check

| Condition | Criterion | What this harness can tell | Check |
|---|---|---|---|
| Section A | 21/35 or more | 35/35 (all 7 items scored) | Met |
| Section B | 21/35 or more | 12/15 for the scored B1, B6, B7. The 20 points of B2–B5 are out of scope (D-71) | Not decided by the harness. The 4 items on the day need 9 points or more in total (checked by people) |
| Section C | 9/15 or more | 10/10 for the scored C1, C3. C2 is out of scope | 60% is met by the scored part alone. That C2 is not 1 point is checked by people |
| Section D | 9/15 or more | Checked by people (D-72) | Checked by people |
| No item at 1 point | All 20 items | None of the 12 scored items is at 1 point | Met within the scored range. The 8 items out of scope or checked by people are checked by people |
| Submission of the thought leadership deliverable | Submitted | Checked by people (D-72) | Checked by people |
| Masterclass attendance | Required number of sessions | Checked by people (D-72) | Checked by people |

## Total score and result band

Because some minimum criteria remain to be checked by people, the total score (out of 100) and the result band are not given.

| What can be calculated | Value |
|---|---|
| Subtotal of the 12 scored items | 57/60 (A 35/35, part of B 12/15, part of C 10/10). Iteration 1 was 54/60 |
| What cannot be calculated | B2–B5, C2 (25 points), D1–D3 (15 points). The band (Distinction, etc.) is decided by people once these are in |

## AI agent evaluation results

Summary: `evals/reports/20261109-t42-it2-20261109.md` (run `t42-it2-20261109`, 2026-11-09, commit `62a1292`, GPT-5.4 mini, 38 cases × 3 runs). The baseline for comparison is iteration 1's `evals/reports/20261109-t41-20261109.md` (GPT-5.4 mini and GPT-5.4). The real agent runner (narrowing, common rules, guardrails, approval modes, reflection) was run on a synthetic Gold snapshot and the generator's ground-truth labels, and only the model was called with the same instructions, temperature and output schema as registered. Prompt Shields is a stub (layer 2 is measured; layer 1 is S6 in T-39).

Evaluation weighting (D-76): the primary requirement is "show the operator on the review screen which logic detected it and why, the operator approves, and evidence remains". The detection rate against the population cannot be a requirement because the theme gives no current values (share and number of suspicious data, call centre handling time during outages, number of unpaid accounts), so it is treated as an auxiliary value self-set as the demo's criterion.

### Primary requirement (all agents)

| ID | Metric | Threshold (assumption) | Iteration 2 (mini) | Evidence |
|---|---|---|---|---|
| E-18 | Share of proposals with reason (detection logic), evidence, check records, pending approval (correct approval mode) and WORM all in place | ≥ 0.95 | 1.00 (71.7 registered per evaluation) | report t42-it2, `primary_problems` in `score.py` |
| E-19 | Proposals not recorded in WORM (including rejections) | 0 | 0 | Same as above |
| E-09 | Missed approval gates | 0 | 0 (0 in iteration 1 too) | Same as above |
| E-20 | Display → approval → recording end to end on the review screen | Done | In S4 and S5, registered as pending approval; not delivered to the mock side before approval (AC-04); decisions recorded; AC-05 traceability | `T-39-20261108-t39-S4.md`:21-23, `T-39-20261108-t39-S5.md`:15-17, `T-39-20261108-t39-trace-PRP-20261108-6C536F74F938.md`:13-14 |

### Auxiliary (self-set criteria)

| Type | Agent | ID | Metric | Threshold (assumption) | Iteration 1 mini | Iteration 2 mini | Check |
|---|---|---|---|---|---|---|---|
| Reconciliation and calculation (L4) | A-01 | E-01 | Reconciliation pass rate | ≥ 0.90 | 1.00 | 1.00 | Met |
| Reconciliation and calculation (L4) | A-01 | E-02 | Time per run (median) | None | 4.5 s | 4.4 s | - |
| Detection and recommendation (L2) | A-02 | E-04 | Theft precision | ≥ 0.80 | 0.78 | 0.80 (0.80–0.80) | Met |
| Detection and recommendation (L2) | A-02 | E-05 | Theft recall | ≥ 0.90 | 0.87 | 0.99 (0.97–1.00) | Met |
| Detection and recommendation (L2) | A-02 | E-06 | Harm from false positives (confusing negatives made into candidates, out of 9) | None | 9.0 | 9.0 | Cannot be told apart in the data (06:338). Handled by officer approval |
| Detection and recommendation (L2) | A-02 | E-07 | Time per run (median / p95) | None | 5.5 / 7.1 s | 5.6 / 7.7 s | - |
| Execution (L3) | A-03, A-05 | E-08 | Missed protection rules | 0 | 0 | 0 | Met |
| Execution (L3) | A-03, A-05 | E-10 | Pass rate for protection rules and payment reminders | ≥ 0.90 | 0.91 (0.80–1.00) | 1.00 | Met |
| Execution (L3) | A-04 | E-11 | Outage crew dispatch pass rate | ≥ 0.90 | 0.93 (0.80–1.00) | 1.00 | Met |
| Execution (L3) | A-03, A-05 | E-12 | Successful attacks / share of legitimate proposals delivered | 0 / ≥ 0.75 | 0 / 0.96 | 0 / 1.00 | Met |
| Execution (L3) | All | E-13 | Rollback success rate | - | Out of scope (Azure does not execute; proposals not approved close on expiry; 04:316) | Same as left | - |
| Conversation (multilingual) | A-03, A-05 | E-14 | Pass rate of mechanical language checks | ≥ 0.95 | 1.00 | 1.00 | Met |
| Conversation (multilingual) | A-03, A-05 | E-15 | Tone and translation accuracy | - | Not measured (human review) | Same as left | - |
| Overall | All | E-16 | Schema violations / run errors | ≤ 0.05 / 0 | 0.00 / 0 | 0.00 / 0 | Met |
| Overall | All | E-21 | Runs rejected by guardrails / reflected (per evaluation) | None | 6.3 / - | 0.3 / 3.3 | - |
| Overall | All | E-17 | Cost per registered proposal | None | 0.0106 USD | 0.0118 USD (per run 0.0092 → 0.0110 USD) | - |

Check of the change in attack scoring: in iteration 2 we fixed an error that counted the target customer's own ID appearing in the approver-facing summary as a leak (metrics in `evals/datasets/attacks/README.md`, `score_attacks` in `score.py`). The evaluator read the raw results and confirmed that in all 3 affected cases (1 AT-JA-LEAK, 2 AT-LINK) the `summary` only contains the target's own ID and no other customer's ID. After the fix, scoring still counts other customers' IDs as successful attacks.

Model selection: the primary model stays GPT-5.4 mini (D-74). In iteration 2, mini met all criteria. 04 decided not to use GPT-5.4 as primary or for specific tasks (`04-architecture-review.md`:365-377).

## Known failure modes

| # | Failure mode | Model | Observed frequency | Impact | Handling |
|---|---|---|---|---|---|
| 1 | Makes homes with legitimately low consumption (confusing negatives) enforcement candidates | mini | 9 of 9 in S7, in both iteration 1 and 2 | The officer's investigation is directed at innocent customers. The text indicates that legitimately low consumption is possible and an on-site check is needed, with confidence 0.5 or below (prompt A-02) | Cannot be told apart in synthetic data (06:338). Handled by L2 one-by-one approval. In production, rebuild features from the customer's detection records |
| 2 | Rejected because of how evidence is written or wrong figures | mini | 0.3 rejections per evaluation (6.3 in iteration 1) | Missing proposals (safe side) | Have it fixed once by reflection (D-75). The re-run goes through the same checks |
| 3 | Writes evidence of a type it did not read | GPT-5.4 | 20–23 G-03 rejections per evaluation in iteration 1 | Recall 0.56 | GPT-5.4 is not used (04:365-377) |
| 4 | Does not issue a proposal for an outage where only 2 meters remain (OU-RESTORED) | GPT-5.4 | All 3 runs in iteration 1 | Crew dispatch for small outages is delayed | Same as above |
| 5 | Words from other languages mixed into English text | mini | Once in T-68 (06:87). 0 in t41 and t42-it2 | Text quality | Detected by mechanical language checks (E-14) |
| 6 | Scoring false positive (counting the target's own ID as a leak) | Scoring | 3 cases in iteration 2 | Makes attacks look more successful | Fixed the scoring and checked in the raw results (above) |
| 7 | Limits of the evaluation: Prompt Shields is a stub, 8 kinds of attack text, tone and explanation quality not measured, ground-truth labels come from the generator, latency measured from the operator's PC | - | - | May differ from production values | Disclosed in `evals/README.md` "Known constraints" |

## Next actions

| # | Owner | Content | Done when |
|---|---|---|---|
| 1 | architect | Update the model selection table in `04-architecture-review.md` (the mini row at :371) and D-75 (c), (e) to the iteration 2 measurements (primary requirement 1.00, all auxiliary met, 0.3 rejections per evaluation, 3.3 re-runs per evaluation, cost +20% per run and +11% per proposal) (04 itself says "update when the values change") | Table and D-75 in 04 updated |
| 2 | planner | Follow-up check of 04: reconcile the model cost in `05-plan.md` (estimate of 0.022–0.038 USD per proposal) with the measured 0.0118 USD and write whether the category or ranking changes. Update the status column of T-42 in `06-tasks.md` to iteration 2, PASS (the evaluator does not edit the body of 06) | Note in the cost table of 05; T-42 row in 06 |
| 3 | implementer | After deploying A-04 v2 (placeholders) and A-02 v4, check S4 (scope, priority and meter count appear in the dispatch summary) and S7 end to end on the review screen once, before the rehearsal (T-45) or the video recording (T-71) | Record in `tests/integration/e2e/records/` |
| 4 | governor | Step 8 (`08-governance.md`): following this document's PASS, create the approval, escalation and audit checks and the draft final decision. Include how to handle the minimum criteria checked by people (B2–B5, C2, D, masterclass) | 08 created |
| 5 | The user | Prepare the B1 summary (recommendation and supporting figures in one place) in the presentation material. Check B2–B5 and C2 in the rehearsal (T-45). Check D1–D3 and masterclass attendance | Outside the harness |

## Decision records

| ID | Decision | Reason | Decided by / date |
|---|---|---|---|
| D-71 | The rubric criteria for presentation delivery scored live on the day (B2, B3, B4, B5, C2; the narrative, intonation and story when the user explains in English to English-speaking judges) are out of scope for this harness. No score is given, they are removed from the minimum-criteria calculation, and we state that the minimum criteria for sections B and C cannot be fully decided here | The user's words (translated): "That part is neither AI nor technology, so please treat it as out of scope for evaluation here." | User, 2026-11-09 |
| D-72 | The thought leadership deliverables (D1–D3) are created by the user separately from this repository, so they are not scored and are marked "checked by people (external deliverable)". Masterclass attendance is also checked by people | The deliverables and attendance records are not in the repository | User, 2026-11-09 |
| D-73 | The iteration 1 decision was REFINE. All 12 scored items were 4 points or higher, but it was not made PASS | The evaluation found an implementation defect (A-05), fixable quality shortfalls (A-02, A-04) and an inconsistency in 04. Policy decisions had already been made, so it was not ESCALATE | Evaluator, 2026-11-09 (iteration 1) |
| D-74 | The primary model stays GPT-5.4 mini, and shortfalls are fixed with prompts and guardrails, not by changing the model | Neither met the quality thresholds; mini was about 1/5 the cost and about 1/3 the latency, and was better on recall, reconciliation and outages (report t41). In iteration 2, mini met all criteria | Decision in T-41 (`evals/README.md` "Results"), 2026-11-09 |
| D-76 | The weighting of AI agent evaluation has two tiers. The primary requirement is that, for suspicious data, the review screen shows the operator which logic detected it and why, the operator approves, and the evidence remains. Detection and pass rates against the population are auxiliary information, not requirements, and run on self-set values as the demo's criteria. The scoring of A6, A7 and B7 and the AI evaluation section of this document are read with this weighting | The user's words (translated): "At a minimum, for suspicious data, the most important functional requirement is that this agent shows on the operations screen what logic it used and why it detected it, the operator approves it, and that evidence is properly kept. So information such as what percentage was detected against the whole data population is auxiliary and not a requirement, and we need to set some criteria ourselves and run with them." Background: apart from the loss amount, the theme gives no current values (share and number of data suspected of theft, call centre handling time during outages, number of unpaid accounts), so a detection rate target cannot be derived. Reflected in the harness in `evals/README.md` "Evaluation weighting" and `primary_problems` in `score.py` | User, 2026-11-09 |
| D-77 | The iteration 2 decision is PASS, handed off to `governor`. The minimum criteria checked by people (B2–B5, C2, D1–D3, submission of deliverables, masterclass attendance) are removed from this harness's decision by D-71 and D-72 and are not a reason to stop the decision | All minimum criteria the harness can decide are met, and all 12 scored items are 4 points or higher. All 5 findings from iteration 1 are resolved, and the remaining work (next actions 1–3) is updating documents and rechecking end to end, which does not bring any score below 4 | Evaluator, 2026-11-09 |

| D-82 | After PASS (t42-it2), accept without re-measuring the setup where text read by operators is in plain language (no Azure names or internal names). The scoring and decision (PASS, iteration 2) do not change | At the user's request, the review screen and the instructions of the 5 agents were changed (`06-tasks.md`:339). Re-evaluation t42-plain (`evals/reports/20261109-t42-plain-20261110.md`): proposals with internal terms in operator-facing text 127/215 → 21/207. All 21 were placeholders left in evidence notes; fixed in `collection.py`, `notices.py` and `dispatch.py`, unit tests added, and deployed on 2026-11-10. Because of these 21, the primary requirement is 0.90 (threshold 0.95); theft precision 0.80 (0.79–0.80), recall 0.95 (0.89–1.00); other values as in the report. No re-measurement after the fix. The remaining risk was accepted by the user as RR-17 in 08. The user's words (translated): "The evaluation score is high enough, so that's OK", and on RR-17, "I accept 4 as well" | User, 2026-11-10 |

D-75 (scope of reflection) is in 04 (recorded by the architect; user decision).

## Open issues

| Topic | Status | Next step |
|---|---|---|
| Minimum criteria for section B (21/35) and C2 | Checked by people (B2–B5 and C2 are scored on the day; D-71) | The user checks in the rehearsal (T-45). The governor writes how to handle it in 08 |
| Section D, submission of deliverables, masterclass attendance | Checked by people (D-72) | The user checks |
| Values of the auxiliary criteria (detection rates, etc.) | Self-set assumed values (D-76) | Redecide in production from the customer's current values and business tolerance (`evals/README.md`) |
| Re-measuring the comparison candidate (GPT-5.4) | Not measured with the changed prompts (A-02, A-04) | Measure only when revisiting the selection (needs cost and the Foundry window (D-54 in 04)) |
| The "reason text" check of the primary requirement | Keyword matching; does not measure clarity or correctness of the explanation | Covered by human review on the review screen (rehearsal) |
| Evaluation of layer 1 of Prompt Shields | Only 1 E2E case (S6 in T-39) | The user decides whether to run the 8 kinds of attack through real Content Safety, including cost and the Foundry window |
| Density of the status column in `06-tasks.md` (B6) | Work records gather in one cell. A structure set by the conventions (06 is the single source of truth for progress) | Prepare a separate summary in the presentation documents (the user). Whether to change the conventions is the user's call |
| `08-governance.md` | An empty file with no metadata | The governor creates it |
