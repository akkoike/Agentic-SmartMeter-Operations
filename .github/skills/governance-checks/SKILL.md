---
name: governance-checks
description: Checks the approval, escalation, and audit mechanisms and summarizes them in 08-governance.md. Verifies human approval gates, data sovereignty, consumer protection, responsible AI, and audit trails. Use for step 8, or when asked to "check governance".
---

# Governance checks (step 8)

Rubric criteria addressed: **A3** (security, compliance, responsible AI), **A7** (guardrails), **C3** (intellectual honesty)

## Input

- `02-spec.md`, `04-architecture-review.md`, `07-evaluation.md`
- `.github/hooks/logs/audit.jsonl` (the harness operation log; not tracked by Git)
- The overview deck `docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md` (slides 8–13 market research and compliance, 18 constraints kept in production) and `docs/market-research/apac-smart-meter-agent-standards-compliance.md`. Their positioning is as in the "Primary sources" table of the repository-wide instructions (country-specific information is not a demo check item; write it as a process to check per country before production rollout). They are not legal opinions, so state that the original texts must be checked before production

## Checklist

| # | Item | How to check |
|---|---|---|
| GC-01 | Every operation that harms customers has a human approval gate | Compare the agent table in `02-spec.md` with the implementation |
| GC-02 | The approver, approval deadline, and handling on expiry are decided | Definition of the approval flow |
| GC-03 | Consumption data and customer data stay in-country | Region settings in IaC, data flow |
| GC-04 | The boundary with the OT network is separated | Network design |
| GC-05 | Consumer protection (notice periods, care for vulnerable people) takes precedence over automated processing | Rule definitions and tests |
| GC-06 | Records that meet the evidence standard for enforcement are kept | Fields of the case data |
| GC-07 | The reasons for AI decisions are recorded and can be explained | Log design |
| GC-08 | The escalation path (to whom, when, and how to raise) is defined | Operating procedures |
| GC-09 | Operations of the harness itself are in the audit log (executed operations as `decision: executed`, operations denied by a hook as `decision: deny`) | `audit.jsonl` |
| GC-10 | The publication target (the public repository eventually pushed to) contains no internal material or secrets (also check `evals/reports/`) | Check `git ls-files` and the history |
| GC-11 | Every deployed resource (including the 2 resource groups created with the Azure CLI) has the tags `SecurityControl=Ignore` and `CostControl=Ignore` | Check the IaC and the resource group creation script, and reconcile actual resources with `az group show --query tags`, `az resource list --tag SecurityControl=Ignore`, etc. |
| GC-12 | Recording of consent and purpose of use, the time windows when disconnection is allowed, and exclusion of people needing special care are implemented as rules (configuration values) | Rule definitions and their mapping to the constraints in overview deck slide 18 |
| GC-13 | The common rules (no-disconnection time windows, notice periods, protected customers, consent, etc.) are held as configuration values, not code, in a form that can be overridden per country code (the demo does not include country-specific values; the positioning of the market research is in the "Primary sources" table of the repository-wide instructions) | Configuration files and tests of the override mechanism |

## Output template

```markdown
## Check results
| # | Result (OK / NG / N/A) | Evidence | Response |
## Approval matrix
| Operation | Autonomy level | Approver | Deadline | On expiry |
## Escalation path
## Location of the audit trail
## Residual risks and risk owners
## Final decision (approve / approve with conditions / send back)
```

## Completion criteria

- Every NG item has a response policy or a risk owner.
- The final decision becomes `status: approved` only after a human (the user) has reviewed it. The agent does not set approved on its own.

## Send-back

When the final decision is "send back", return it to the owner according to the cause of the NG (use the `governor` agent's handoffs). Specification gaps go to `analyst` (02, 03), design gaps to `architect` (04), implementation gaps to `implementer` (written under "Open issues" in `06-tasks.md`). After the fixes, `evaluator` re-evaluates, and that re-run counts toward the evaluation loop count (`iteration` in `07-evaluation.md`).
