---
description: "Step 04: stress-test the design and resolve dependencies"
agent: architect
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 04: 04-architecture-review.md

Follow the procedure in the `architecture-review` skill and create or update `04-architecture-review.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 02-spec.md, 03-spec-analysis.md, docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md (verify it as an initial proposal), docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slides 17, 19, 21–25, 28)
- Precondition: `03-spec-analysis.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
