---
name: planning-decomposition
description: Creates the execution plan (05-plan.md) from the reviewed architecture and breaks it down into tasks with owners (06-tasks.md). Use for steps 5 and 6, or when asked to "make a plan" or "break it down into tasks".
---

# Planning and task breakdown (steps 5 and 6)

Rubric criteria addressed: **A4** (implementation completeness), **A5** (cost model), **B3** (demo), **B5** (time management)

## Input

- `02-spec.md`, `04-architecture-review.md`
- `docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md` (chapter 11 cost design, chapter 12 deployment and operations design, chapter 13 test design). For principles modified or rejected in `04-architecture-review.md`, the decisions in 04 take precedence
- The overview deck (slide 25 production annual cost estimate and the expected figure after optimization). Write the demo's monthly cost and production's annual cost separately, and derive the cost per business unit

## Procedure for 05-plan.md

1. Decide the milestones. Make the first milestone "the minimal configuration that can show an end-to-end result in a 2-minute demo".
2. Express each milestone's completion criteria with FR/NFR IDs from `02-spec.md`.
3. Estimate costs (Azure monthly + model usage fees + cost per business unit). State the assumptions.
4. Write what will not be implemented (known gaps) first ("excellent" in A4 requires proactive disclosure).

```markdown
## Milestones
| # | Name | Completion criteria (FR/NFR IDs) | Due |
## Demo scenario (2 minutes) and fallback when it breaks
## Cost estimate
| Item | Monthly | Per business unit | Assumptions |
## Known gaps (not implemented)
## Open issues
```

## Procedure for 06-tasks.md

1. Break the milestones down into tasks. Each task should be small enough to finish in one agent run (or half a day). Align the dependencies of implementation tasks with the "Order of work" and "Deployment stages" in the `implementation` skill.
2. Give each task a phase (`1`, `2`, `3a`–`3h`, `4`; `-` for non-implementation tasks), an owner (a person or agent name; `implementer` for code, IaC, and test tasks, `evaluator` for the evaluation harness), dependency tasks, and how to confirm it is done.
3. Make deployment stages 3a–3h and phase 4 each at least one task (so that data-plane work is not dropped). In 3a, make "creating the 2 resource groups with the Azure CLI" and "deploying with Bicep" separate tasks. The confirmation method for phase 3 is the script with `-Verify`.
4. Start the status with one of `not started` / `in progress` / `done` / `blocked` (the hook aggregates them). Separate dependency task IDs with commas.

```markdown
## Tasks
| ID | Phase | Task | Owner | Depends on | FR/NFR | How to confirm done | Status |
## What was not implemented / what changed from the design (recorded by implementer)
## Open issues (send-backs from evaluation and governance are also added here)
```

## Completion criteria

- Every FR maps to at least one task.
- Every task has a confirmation method (tests, evaluation, visual check, etc.).
- Deployment stages 3a–3h and phase 4 each have tasks.
