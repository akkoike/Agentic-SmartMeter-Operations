---
description: Conventions for the evaluation harness (evals/) (rubric criteria A6, B7)
applyTo: "evals/**"
---

# Evaluation harness conventions

- Put evaluation sets in `evals/datasets/`, scoring scripts in `evals/scorers/`, raw logs and individual outputs of runs in `evals/results/` (not tracked by Git), and result summaries in `evals/reports/` (tracked by Git).
- For each run, write a summary to `evals/reports/<YYYYMMDD>-<evaluation set name>.md`. It contains the metrics table, pass/fail, the reproduction information below, and the names of the relevant files in `evals/results/`. Do not write raw outputs or values that can identify customers (they stay in the public repository).
- Evaluation sets contain only synthetic or anonymized data. Do not include information about real customers.
- For each evaluation set, describe the target agent, metric definitions, pass thresholds, and known failure modes in a README.
- For model selection, compare at least 2 candidates on the same evaluation set and tabulate quality, latency, and cost (per business unit).
- Make results reproducible (record the model name and version, prompt version, random seed, and run date and time).
- In `07-evaluation.md`, write only the result summary and references to `evals/reports/`; do not paste raw logs. Do not reference only `evals/results/`, so that the evidence can be followed in the public repository too.
