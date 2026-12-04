---
description: "Step 02: refine the problem into a specification with acceptance criteria"
agent: analyst
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 02: 02-spec.md

Follow the procedure in the `problem-and-spec` skill and create or update `02-spec.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 01-problem.md, docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md (chapters 4–10), docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slides 6, 16, 17)
- Precondition: `01-problem.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
