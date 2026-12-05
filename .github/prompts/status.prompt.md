---
description: "Progress check: show the status of the 8 steps and the tasks (06-tasks.md), and the next move"
argument-hint: "Target spec folder name (default: 001-loss-reduction). Add \"verify\" to also check the state on Azure"
---

# Progress check

Target folder: specs/${input:spec:001-loss-reduction} (specs/001-loss-reduction if not given)

Check the following in order and report them in tables. Do not edit any files.

1. 8 steps: the `status` and `iteration` of each file `01`–`08`, and the latest verdict in `07-evaluation.md`.
2. Tasks: run `node .github/hooks/scripts/tasks.cjs <target folder>/06-tasks.md` and show the number done per phase, the tasks in progress, the tasks ready to start, and the blocked tasks.
3. Only when "verify" is given: for the phase 3 tasks whose status is `done`, run the relevant scripts in `infra/scripts/predeploy/` (resource groups) and `infra/scripts/postdeploy/` with `-Verify` (read-only), and report differences between the records and the state on Azure.
4. Next move: propose one prompt to run next (`/01-problem`–`/08-governance`, `/implement`) and its target (task ID). If there are blocked tasks, show the decisions needed first.
