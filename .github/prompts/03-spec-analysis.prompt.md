---
description: "Step 03: analyze decision points, risks, gaps, and trade-offs"
agent: analyst
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 03: 03-spec-analysis.md

Follow the procedure in the `problem-and-spec` skill and create or update `03-spec-analysis.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 01-problem.md, 02-spec.md, docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md (chapters 2, 12), docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slides 8–13, 18)
- Precondition: `02-spec.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
