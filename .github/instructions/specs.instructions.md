---
description: How to write the 8-step deliverables under specs/
applyTo: "specs/**/*.md"
---

# Conventions for the 8-step deliverables

## Metadata (top of each file)

```yaml
---
step: 03-spec-analysis
status: draft        # draft | review | approved
iteration: 1         # +1 each time the evaluation loop re-runs (1 for the first run; the re-run limit is counted in 07-evaluation.md)
rubric: [A2, B4, C3] # rubric criteria this file provides evidence for
sources:
  - docs/Case-theme17/theme17.md
  - docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md
---
```

Only `07-evaluation.md` also holds the single latest verdict as `verdict: PASS` (one of PASS / REFINE / ESCALATE / LIMIT). The sessionStart hook reads this value.

## How to write

- One purpose per file. Do not repeat the content of previous steps; reference it (e.g. "see FR-03 in `02-spec.md`").
- Assign IDs: requirements `FR-xx` / non-functional `NFR-xx` / risks `R-xx` / decisions `D-xx` / gaps `GAP-xx` / tasks `T-xx` / evaluation criteria `E-xx` / governance checks `GC-xx`. Later steps trace by ID.
- Some IDs in the source documents have the same form as deliverable IDs (`R-01`–`R-07` in the specification are common rules, `D-01`–`D-04` are data, `G-01`–`G-08` are guardrails). When citing them, always prefix the document name (e.g. "specification R-01", "specification D-01", "design DP-01", "design D-Q03"). `R-xx` and `D-xx` without a document name refer to deliverable IDs.
- Prefer tables, one point per table (B6).
- Put units on numbers (the principle of attaching a source or "assumption" is in `.github/copilot-instructions.md`).
- Put "Open issues" at the end of the file and write the points carried over to the next step.

## Do not

How to cite `docs/` and the 8-step order follow `.github/copilot-instructions.md` (the order is also enforced by hooks). Only rules specific to deliverables are listed here.

- Do not set the evaluation (`07-evaluation.md`) to PASS based only on the author's own judgment. Always attach the supporting evidence.
