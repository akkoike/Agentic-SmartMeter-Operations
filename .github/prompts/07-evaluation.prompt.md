---
description: "Step 07: score the deliverables against the rubric and give a verdict (send-backs after the verdict are also handled by the evaluation-loop skill)"
agent: evaluator
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 07: 07-evaluation.md

Follow the procedure in the `evaluation-loop` skill and create or update `07-evaluation.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 01–06, src/, infra/, tests/, evals/ (evidence is the summaries in evals/reports/)
- Precondition: `06-tasks.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
