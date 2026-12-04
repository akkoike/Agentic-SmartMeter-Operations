---
description: "Step 05: create an executable plan and cost estimate"
agent: planner
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 05: 05-plan.md

Follow the procedure in the `planning-decomposition` skill and create or update `05-plan.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 02-spec.md, 04-architecture-review.md, docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md (chapters 11–13), docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slide 25)
- Precondition: `04-architecture-review.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
