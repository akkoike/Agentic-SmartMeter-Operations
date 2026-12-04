---
description: "Step 01: understand the use case and define the problem"
agent: analyst
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 01: 01-problem.md

Follow the procedure in the `problem-and-spec` skill and create or update `01-problem.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: docs/Case-theme17/theme17.md, docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slides 4–6, 12), docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md (chapters 1, 2, 11), additional information from the user
- Treat numeric targets (loss rate, etc.) as expectations the customer stated, and write them separately from what the demo shows, the hypothesis at scale, and the verification method ("Positioning of the demo" in `.github/copilot-instructions.md`).
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
