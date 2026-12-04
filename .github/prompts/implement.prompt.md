---
description: "Implementation: implement and verify the tasks in 06-tasks.md in order (between steps 6 and 7)"
agent: implementer
argument-hint: "Target spec folder name (default: 001-loss-reduction) and the task ID to start (optional)"
---

# Implementation: tasks in 06-tasks.md

Follow the procedure in the `implementation` skill and implement the tasks in `06-tasks.md` in the target folder.

- Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)
- Task: ${input:task:Task ID (e.g. T-01)} (if not given, the next task whose dependencies are all done)
- Input: 06-tasks.md, 05-plan.md, 04-architecture-review.md, 02-spec.md, docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md (chapters 3–13), docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md (chapters 5–7)
- Precondition: `06-tasks.md` is not empty. If it is empty, do not work; tell the user to run the previous step first.
- Order: follow the skill's "Order of work" (local development → IaC → deployment → E2E tests). Deploy to Azure (Bicep, app code, Fabric items) only after showing the content and getting the user's approval.
- After each task, report the changed files, the verification results, and the status in `06-tasks.md`, and wait for the user's review.
