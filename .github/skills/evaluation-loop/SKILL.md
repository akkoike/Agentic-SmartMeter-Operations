---
name: evaluation-loop
description: Step 7 and the evaluation loop (owned by evaluator). Scores deliverables and the implementation against the rubric (A1–D3) and summarizes criteria + evidence + verdict in 07-evaluation.md, designs the evaluation harness for the AI agents (evals/), and controls send-backs and re-runs according to the verdict (PASS / REFINE / ESCALATE / LIMIT). Use when asked to "evaluate", "score with the rubric", "apply the evaluation results", or "run the loop".
---

# Evaluation and loop control (step 7)

`EVALUATE → ROUTE FEEDBACK → REFINE + RE-RUN → PASS / ESCALATE / LIMIT`

Rubric criteria addressed: **A6** (AI evaluation), **A7** (deliberate use of the reflection pattern), **B7** (evidence), **C2** (restate feedback accurately before acting on it), and self-scoring on all rubric criteria

## Input

- `specs/NNN-*/01–06`, `src/`, `infra/`, `tests/`, `evals/` (use the Git-tracked summaries in `evals/reports/` as evidence; use the raw logs in `evals/results/` only for local checks)

## 1. Evaluation (07-evaluation.md)

1. **Evaluate the deliverables:** for each rubric criterion, give 1–5 points against the rubric's description. Always attach evidence (the file and the relevant location) to the score. Without evidence, the score is 3 or lower. Flag any place that describes the demo's effect (loss-rate reduction, etc.) as if verified as a shortfall in B4, B7, and C3 ("Positioning of the demo" in `.github/copilot-instructions.md`).
2. **Minimum bar check:** 60% or more in each section (A ≥ 21, B ≥ 21, C ≥ 9, D ≥ 9), and no item with 1 point.
3. **Total score and outcome band:** only when the minimum bar is met, show the total score (out of 100) and the rubric's outcome band (step 2 of "How the outcome is determined"). Of the rubric's minimum requirements, submission of the thought leadership deliverable and attendance at the masterclass cannot be checked by this harness, so write "checked by a human".
4. **Evaluate the AI agents (evals/):** define metrics per agent.

| Agent type | Example metrics |
|---|---|
| Reconciliation and calculation (L4) | Reconciliation accuracy, processing time, exception detection rate |
| Detection and recommendation (L2) | Precision and recall, number of harms caused by false positives |
| Execution (L3) | Zero rule violations, share that went through human approval, rollback success rate |
| Conversation (multilingual) | Accuracy per language, tone, no prohibited expressions |

5. **Verdict:**

| Verdict | Condition |
|---|---|
| PASS | All minimum bars are met and the target rubric criteria score 4 or higher |
| REFINE | There are fixable shortfalls (specify the step to send back to; send implementation shortfalls back to `implementer`, with the feedback written under "Open issues" in `06-tasks.md`) |
| ESCALATE | A human decision is needed (interpretation of policy, budget, regulation, etc.) |
| LIMIT | The number of re-runs has reached the limit (3) |

Write exactly one verdict in the metadata field `verdict`, and write the same value in the "Verdict:" line of the body (the sessionStart hook reads it).

```markdown
## Evaluation summary
Verdict: (one of PASS, REFINE, ESCALATE, LIMIT)
## Scores by rubric criterion
| ID | Score | Evidence (file:location) | Shortfall | Send back to |
## Minimum bar check
## Total score and outcome band (only when the minimum bar is met)
## AI agent evaluation results (references to evals/reports)
## Known failure modes
## Next actions
```

## 2. Loop control (handling the verdict)

| Verdict | Action |
|---|---|
| PASS | Hand off to the `governor` agent and move on to step 8 |
| REFINE | Add 1 to `iteration` in the target file and in `07-evaluation.md`, pass the feedback in the format below, and re-run. Set the steps after the target (including 07 and 08) back to `status: draft` |
| ESCALATE | Stop work and ask the user to decide. Put the questions, with options, into a single message |
| LIMIT | Stop work and report to the user the unresolved shortfalls and their effect on the evaluation |

Re-runs are counted per spec folder as `iteration` of `07-evaluation.md` − 1. If shortfalls remain once re-runs have reached 3 (`iteration` is 4), decide LIMIT instead of REFINE.

Add the feedback under "Open issues" at the end of the target file with the heading below (for send-backs to implementation, under "Open issues" in `06-tasks.md`).

```markdown
### Evaluation feedback (iteration N)
- Restated feedback: (restate the evaluator's point accurately in your own words)
- Target rubric criterion: A2
- Current state: (what is missing, with evidence)
- Expected: (what would make it 4 points or more)
```

## Completion criteria

- Every score has evidence.
- The verdict and its reason are stated (the metadata `verdict` and the "Verdict:" line in the body match).
- For REFINE, all feedback is recorded in the target files and the number of re-runs does not exceed the limit.
