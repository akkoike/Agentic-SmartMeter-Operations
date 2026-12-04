---
name: architecture-review
description: Designs and stress-tests the Azure architecture and summarizes it in 04-architecture-review.md. Evaluates the threat model, failure domains, scaling, model selection, and agent orchestration. Use for step 4, or when asked to "review the architecture".
---

# Architecture review (step 4)

Rubric criteria addressed: **A1** (architecture and scalability), **A2** (trade-offs), **A3** (security and responsible AI), **A5** (operations), **A6** (model selection), **A7** (autonomy and orchestration)

## Input

- `02-spec.md`, `03-spec-analysis.md`
- `docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md` (the "design" below): the initial design the user has already written. Do not adopt it as is; verify it from the viewpoints below
- Overview deck `docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md`: slides 17 (production performance requirements; used to verify scaling), 19 (7 principles), 21–25 (comparison of patterns A–D; used as the basis for rejection reasons), 28 (demo configuration diagram; where it conflicts with the design, the design takes precedence)
- As needed, the Azure Well-Architected Framework and Microsoft Learn documentation (consult them with tools and write the URLs as sources)

## Procedure

0. Compare the design's design principles (DP-xx) and main configuration against the FRs/NFRs in `02-spec.md`. Classify each principle as "adopt / modify / reject" and record the decision as D-xx. Summarize instead of transcribing, and cite by chapter number. Also record as a D-xx, citing overview deck slide 25, why pattern D was chosen and A–C rejected (the main reason for pattern C is that it is the most expensive, including circuit costs such as ExpressRoute). "Pattern" refers to configuration options A–D in the overview deck; make operation options 1–3 in design 11.1 (how to run pattern D, including the decision to keep APIM always on with no daily create/delete) a separate D-xx.
1. Draw a component diagram in Mermaid (agents, orchestrator, data stores, integration with the meter head-end / billing system, OT boundary, human approval points). You may start from the design's configuration diagram, but reflect your changes in the diagram.
2. Define the contracts (input/output schemas) between components.
3. Stress-test from the viewpoints below. When you find a problem from any viewpoint, link it to a risk ID in `03-spec-analysis.md`.

| Viewpoint | What to check |
|---|---|
| Scaling | Where the bottleneck is at peak customer counts and meter event volumes (whether the demo configuration can stretch to production scale = overview deck slide 17) |
| Failure domains | What stops when each component fails. Whether degraded operation is possible |
| Threat model | List threats with STRIDE. Countermeasures for identity, data protection, and isolation |
| Data sovereignty | Whether the storage and processing location of all data is in-country |
| AI risk | Countermeasures for grounding, prompt injection, and information leakage |
| Model selection | Compare 2 or more candidates on quality, latency, and cost |
| Orchestration | Which of handoff / reflection / state graph to choose, and why |
| Operations | Observability, resilience patterns, cost per business unit |

## Output template

```markdown
## Differences from the design
| Design principle / chapter | Decision (adopt / modify / reject) | Reason | D-xx |
## Architecture diagram (Mermaid)
## Components and contracts
## Stress test results
| Viewpoint | Finding | Severity | Mitigation | Related risk ID |
## Threat model (STRIDE)
## Model selection
| Candidate | Quality | Latency | Cost / business unit | Adopted or not, and why |
## Reasons for the orchestration pattern
## Architecture decision records (D-xx)
## Open issues
```

## Completion criteria

- All dependencies are resolved (unresolved ones are stated under "Open issues").
- The threat model is explicit (the difference between "excellent" and "good" in A3).
- Rejected patterns and services, with reasons, are present.
- Every design principle (DP-xx) in the design has an adopt / modify / reject decision.
- Each of the design's "remaining items to confirm" (chapter 15) is either resolved or listed under open issues.
