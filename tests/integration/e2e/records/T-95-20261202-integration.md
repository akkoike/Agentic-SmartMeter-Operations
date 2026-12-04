# T-95 integration run 2026-12-01/02 (D-86 stage 3: roles with Fabric running)

Synthetic data only. Written by hand from the browser checks (Playwright), the scripts named in each check and
Application Insights; addresses, GUIDs, mail addresses and trace IDs removed. One operator account holds the seven
app roles and acts as one role at a time with the demo role switch (04 D-86 (h)).

## Scenarios and decisions

| Result | Scenario | Proposal | Approver role (acted as) | Hand-off (mock HES/MDMS) |
|---|---|---|---|---|
| OK | S2 `S2_low_credit` (injected 20:31:45Z, event 20:46:27Z) | PRP-20261201-4DA0768D124F LOW_CREDIT_NOTICE (A-03) | B HeadEnd.Operator, approved 20:53Z | pulled 20:55Z, received and executed |
| OK | S4 `S4_outage` (injected 20:54Z, 6 POWER_OUTAGE 21:16:26Z) | PRP-20261201-5CCDD0C0DFA2 OUTAGE_DISPATCH (A-04) | A ControlRoom.Approver, approved 21:24Z | received and carried out 21:25Z; shown to C Field.Dispatcher on `/outage` (no decision form) |
| OK (note 1) | S5 `S5_arrears` (injected 21:25Z, customers MDMS-JW-20261201-2115-SNAP 4/4 parts, pl_daily A-05 25.6 min) | PRP-20261201-34D0B80703C9 COLLECTION_MESSAGE (A-05, from the scheduled pl_daily of 16:30Z) | F Collections.Approver, approved 22:16Z | pulled 22:20Z, received and executed |
| OK | S7 (E starts the investigation of TR-12 from `/theft`, 20:32:54Z) | 13 THEFT_CASE_CANDIDATE (A-02); PRP-20261201-15F39220EBB6 approved, PRP-20261201-3C5A87F4AB9F rejected | E Vigilance.Approver, 20:36Z | approved one pulled 20:40Z, received and executed |
| OK | S3 `S3_theft`, accelerated mode 22:17Z..00:08Z (data 2026-12-01 22:15Z..2026-12-03 02:00Z); Gold 2026-12-02: TR-01 loss 13.1 % (+6.1 points, deteriorated) | PRP-20261203-8000FD3D09E6 LOSS_INVESTIGATION (A-01) and PRP-20261203-1E0BAD261E68 THEFT_CASE_CANDIDATE MTR-0001 (A-02), launch `3e-fabric-run-agent.ps1 -Route daily -Agents A-01,A-02 -DataTime 2026-12-03T00:30:00Z` (4.6 min) | D EnergyAudit.Approver 00:47Z, E Vigilance.Approver 00:48Z | both pulled 00:50Z and answered (LOSS_INVESTIGATION executed; THEFT failed: "no tampering" by the mock's ground truth) |

## Checks

| Result | Check | Detail |
|---|---|---|
| OK | ① wrong role refused | on the review screen, before the proposal API: D and B on a theft candidate 403, F (cannot view `/theft`) 403, A on a prepaid notice 403, C on the dispatch 403, G on a reminder 403, E on the loss investigation 403; a decision sent through another page (`/energy` for a theft candidate) 404. The proposals stayed `pending_review`, and no refused attempt reached the proposal API (Application Insights: only the 7 accepted decisions) |
| OK | ① tampered cookie | role cookie set to a role the token does not hold (`Vigilance.Approver.Fake`): 403 "Choose a role" |
| OK | ② hand-off | every approved proposal was pulled by the mock `hespull` (I-05) within 5 minutes and answered (received, then executed or failed); C sees the hand-off steps on `/outage` |
| OK | ③ WORM decision record | the record of decisions on the screen (read from the WORM-backed history) shows "as <role>" for every decision; the `ama17.proposal.decision` spans carry `ama17.acting_role` equal to the approver role of each type (7 of 7). `page` and `roleSwitch` are written with the operator (unit tests of T-90; not shown on the screen) |
| OK | ④ settings proposals | D (reconciliation) SET-20261201-321B08F2CC62 and G (protection) SET-20261201-203EB784FE40: one blob each in `audit/settings/2026/12/01/`, no ledger (Table) write, the values on `/settings` unchanged; E: `/settings` 403 and the proposal 403 |
| OK | reset | `demo-reset.ps1`: nb_reset `gap-reset-202612020118` ok (18 intervals rebuilt from 2026-12-01T20:30Z, 0 duplicated), nb_backfill 3.4 min, open proposals closed (every inbox empty afterwards); step ④ stopped once (note 3) and was finished by hand: customers MDMS-JW-20261202-0130-SNAP 4/4 parts, pl_daily A-01 24.2 min |
| NG (note 4) | `demo-reset.ps1 -Verify` | all OK except the collection efficiency 66.89 % (generator summary 80.44 %) |
| OK | `3a-deploy.ps1 -Verify` | all OK (`AMA17_ROLE_SWITCH = true`, no old `AMA17_*_IDS`) |
| OK | stop | `demo-power.ps1 -Action Stop` 02:34Z; `-Verify`: capacity Paused, four mock jobs Suspended |

## Notes

1. S5: the A-05 run of the S5 launch (`e2e-s5-202612012150`) found 220 candidates and ran none (`skippedByQuota` 220): the scheduled pl_daily of 16:30Z had already used the day's A-05 quota (28 reminders). The approval by F used one of those reminders; no new reminder for MTR-0016 was made.
2. The first role switch after the screen sat idle seemed lost three times. Resolved in T-98 (2026-12-02): not a fault of the screen. None of those requests reached the review screen (no entry in its HTTP and access restriction logs); the browser automation ran them in the other tab (the mock screen) after tab switches. A real click on `/role` after 10 idle hours, and scripted requests, switched the role every time.
3. `demo-reset.ps1` step ④ stopped while waiting for the customers: the SQL analytics endpoint still referenced a Bronze file that the reset had replaced ("underlying location does not exist"). The next read a few minutes later was fine. The daily A-01 of the scheduled run (16:56Z) and of the reset (02:16Z) also read an older Gold day (2026-11-15, 2026-11-30) while Gold already held later days: the endpoint's metadata lags behind nb_gold (as in T-39).
4. Collection efficiency: the generator's billing data has six periods; the 825 bills of 2026-10 (due 2026-11-15) have no payment. On 2026-11-09 that period was not yet due (5 periods, 80.44 %); since 2026-11-15 it counts (0 %), so the check fails and every postpaid customer of that period looks in arrears (A-05: 220 candidates). Time-dependent, not caused by T-95.
