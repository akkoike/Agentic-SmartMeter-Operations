# Build Your AI Coding Agent Harness

> Transcription of the harness overview image (hands-on lab material). The image itself is not included in this repository.

Engineer a governed, evaluative and self-refining path from use case to execution.

**Lab objective:** Engineer the system around the agent.

## The six layers

| # | Layer | Focus | Elements |
|---|---|---|---|
| 01 | Tool layer | What the agent CAN do | Read · Search · Edit · Run |
| 02 | Context layer | What the agent SEES | Problem · Repo · Instructions · Evidence |
| 03 | Execution layer | How the agent RUNS | Roles · Handoffs · Skills · Checkpoints |
| 04 | Permission layer | What the agent CAN'T do | Boundaries · Approvals · Safe operations |
| 05 | Memory layer | What the agent REMEMBERS | Feedback · Decisions · Reusable learning |
| 06 | Loop engineering | How the agent IMPROVES | Evaluate · Route feedback · Refine · Stop |

## The eight-step flow

| Step | Artifact | Action | Result |
|---|---|---|---|
| 1 | `01-problem.md` | Capture use case | Raw input |
| 2 | `02-spec.md` | Refine the problem | Clear specification |
| 3 | `03-spec-analysis.md` | Analyze decisions | Risks, gaps, trade-offs |
| 4 | `04-architecture-review.md` | Stress-test design | Dependencies resolved |
| 5 | `05-plan.md` | Create executable plan | Sequenced work |
| 6 | `06-tasks.md` | Decompose into tasks | Owned execution units |
| 7 | `07-evaluation.md` | Evaluate outputs | Criteria + evidence + verdict |
| 8 | `08-governance.md` | Apply governance | Approval + escalation + audit |

### Evaluation loop

```mermaid
flowchart LR
    E[EVALUATE] --> R[ROUTE FEEDBACK] --> F[REFINE + RE-RUN] --> P[PASS / ESCALATE / LIMIT]
```

`EVALUATE → ROUTE FEEDBACK → REFINE + RE-RUN → PASS / ESCALATE / LIMIT`

## Skills + tools

### Reusable skills

- Problem refinement
- Spec analysis
- Architecture review
- Planning + decomposition
- Evaluation design
- Governance checks
- Loop refinement

### Tools available to agents

| Tool | Purpose |
|---|---|
| READ | Repo + artifacts |
| SEARCH | Code + patterns |
| EDIT | Create + update |
| TERMINAL | Checks + tests |
| WORK IQ | Enterprise work context |
| WEB | External information |

## Output

A governed artifact chain that is evaluated, refined and stopped intentionally.
