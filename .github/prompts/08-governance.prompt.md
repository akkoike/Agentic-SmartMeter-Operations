---
description: "Step 08: check approval, escalation, and audit"
agent: governor
argument-hint: "Target spec folder name (default: 001-loss-reduction)"
---

# Step 08: 08-governance.md

Follow the procedure in the `governance-checks` skill and create or update `08-governance.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Input: 02-spec.md, 04-architecture-review.md, 07-evaluation.md, .github/hooks/logs/audit.jsonl (the harness operation log), docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slides 8–13, 18), docs/market-research/apac-smart-meter-agent-standards-compliance.md
- Precondition: `07-evaluation.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- When done, report as a bulleted list whether the skill's "Completion criteria" are met, and wait for the user's review.
