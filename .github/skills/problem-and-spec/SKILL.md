---
name: problem-and-spec
description: Steps 1–3 (owned by analyst). From the raw use-case input, creates the problem definition (01-problem.md) and the specification (02-spec.md), then critically analyzes the specification and summarizes decision points, risks, gaps, and trade-offs in 03-spec-analysis.md. Use when asked to "organize the problem", "turn it into a specification", "identify the risks in the specification", or "lay out the trade-offs".
---

# Problem, specification, and specification analysis (steps 1–3)

| Step | Output | Rubric criteria addressed |
|---|---|---|
| 1 | `01-problem.md` | **C1** (discovery and business framing), **B1** (narrative) |
| 2 | `02-spec.md` | **A4** (scope), **A7** (autonomy levels) |
| 3 | `03-spec-analysis.md` | **A2** (trade-offs and design patterns), **B4** (distinguishing known from assumed), **C3** (raising risks proactively) |

Follow `.github/instructions/specs.instructions.md` for metadata, ID assignment, and handling of `docs/`.

## Handling the detailed specification of the demo environment

`docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md` (the "specification" below) is a specification the user has already written. Steps 1–3 are built by checking the theme against the specification.

- Link the specification's IDs (P-xx, C-xx, F-xxx, D-xx, I-xx, R-xx, G-xx) to the deliverable IDs (FR-xx, etc.) in a mapping table and keep them as sources. To distinguish them from the deliverables' `D-xx` (decisions) and `R-xx` (risks), prefix the document name when citing, as in "specification D-01". Summarize; do not transcribe the text.
- Record the Azure services and configuration the specification prescribes as "assumptions the user decided". Their validity is verified in step 4.
- Use the specification's "confirmed" and "remaining items to confirm" (chapter 12) as the basis for separating known from assumed and for gaps.
- State as differences both what the theme requires but the specification lacks, and what the specification has but the theme does not support.

## Step 1: 01-problem.md

Input: `docs/Case-theme17/theme17.md`, the overview deck (slides 4–6 current state, goals, system requirements; 12 Japanese use case), the specification (chapter 1 purpose and scope, chapter 2 assumptions and constraints, chapter 11 out of scope), additional information from the user

1. Read the theme and the specification and extract the problem, goals, constraints, and outcome metrics. Write what the demo proves (specification 1.1) separately from the problem solved in production (theme, overview deck). Use the figures in overview deck slides 4 and 5 (loss rate, targets, expected recovery amount) as "expectations the customer stated (not verified)" with sources, and do not write that the demo achieves them ("Positioning of the demo" in `.github/copilot-instructions.md`).
2. Ask the user about gaps (all at once, with the missing element, why the demo needs it, and a default proposal). If there is no answer, state it explicitly as an "assumption".
3. Write it using the template below.

```markdown
## Problem (one sentence)
## Stakeholders
| Role | Concerns | Definition of success | Decision rights |
## Constraints
| Type (regulation / data sovereignty / OT / budget / timeline) | Content | Source |
## Value at stake, and the cost of doing nothing (expectations the customer stated)
| Metric | Current state stated by the customer | Target stated by the customer | Monetary value | Source / why not verified |
## What the demo shows, and the hypothesis at scale
| Metric | What the demo shows (mechanism, measurement method) | Hypothesis at scale | Data and method needed to verify the hypothesis |
## Out of scope
## Open issues
```

Completion criteria:

- The value the customer stated and the cost of doing nothing are written as **numbers** with sources ("excellent" level of C1).
- It is written separately that those numbers are unverified expectations, and what the demo shows, the hypothesis at scale, and the verification method (B4, C3).

## Step 2: 02-spec.md

Input: `01-problem.md` (reviewed by the user), the specification (chapters 4–10), the overview deck (slide 6 per-agent requirements, 16 upstream and downstream communication, 17 performance requirements)

1. Break the specification's functional specification, interfaces, non-functional requirements, and acceptance criteria down into FR-xx / NFR-xx, with a mapping table to the specification's IDs.
2. Link each FR to a problem and outcome metric in `01-problem.md`. For an FR that does not link, write the reason or move it out of scope.
3. Use the specification's acceptance criteria (chapter 10) as the FRs' acceptance conditions. Fill in what is missing and mark it "supplement".
4. For NFRs, write the demo target values next to the production target values (overview deck slide 17), and mark production values not verified in the demo as "production only".

```markdown
## Agent list
| Agent | Business it handles | Autonomy level (L2/L3/L4) | Operations that need human approval |
## Mapping to the specification
| FR/NFR ID | Specification ID and chapter | Difference (added / changed / none) |
## Functional requirements (FR-xx) — always with acceptance conditions
## Non-functional requirements (NFR-xx) — security, data sovereignty, availability, latency, cost (as numbers)
## Success metrics (measurement method and frequency)
## The "so what" shown in the demo (the result shown within 2 minutes)
## Open issues
```

Completion criteria:

- Every FR has acceptance conditions.
- Every FR/NFR maps to a specification ID or carries the "added" mark.
- Every operation that harms customers states whether human approval is required.

## Step 3: 03-spec-analysis.md

Input: `01-problem.md`, `02-spec.md`, the specification (chapter 2 assumptions and constraints, chapter 12 confirmation results and remaining items to confirm), the overview deck (slides 8–13 market research and compliance, 18 constraints kept in production)

1. For each requirement in the specification, check "is it really needed?", "can it be measured?", and "is it consistent?".
2. Identify the design decision points and compare **at least 2 options** for each.
3. List risks from the viewpoints of technology, regulation, operations, and AI (grounding, injection, information leakage, harm from false positives).
4. List assumptions the specification does not state (gaps) and classify each as "known" or "assumption". Include every "remaining item to confirm" from the specification as a gap.
5. State as decision points or risks where the demo's assumptions (synthetic data, Data Zone Standard deployment of generative AI, availability in Indian regions, etc.) conflict with production constraints (data sovereignty, etc.).
6. Use the market research with the positioning written in the "Primary sources" table of the repository-wide instructions. Check only whether the common rules of the global standard (specification 5.5.1) cover restrictions on disconnection time windows, exclusion of people needing special care, and recording of choices and consent. Do not turn country-specific schemes or reporting deadlines into demo gaps or risks (write them as a process to check per country at production rollout).

```markdown
## Decision points
| ID | Issue | Options | Recommendation | Rejected options and reasons |
## Risks
| ID | Description | Impact (high/medium/low) | Likelihood | Mitigation | Residual risk |
## Gaps (known / assumption)
| Item | Category | Basis or verification method |
## Proposed send-backs to the specification
## Open issues
```

Completion criteria:

- Every decision point has "rejected options and reasons".
- There are at least 3 AI-specific risks.
- The impact of false positives (e.g. suspecting a customer who is not stealing power) and the mechanism that limits it are described.
