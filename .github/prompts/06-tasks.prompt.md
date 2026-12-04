---
description: "Step 06: break the plan down into tasks with owners"
agent: planner
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 06: 06-tasks.md

Follow the procedure in the `planning-decomposition` skill and create or update `06-tasks.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 05-plan.md
- Precondition: `05-plan.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
