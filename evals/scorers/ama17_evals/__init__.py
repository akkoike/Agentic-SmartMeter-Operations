"""AMA-17 evaluation harness (T-40, T-41; FR-21). Runs the real agent runner (prefilter, guardrails, rules) over a
snapshot of synthetic Gold with labeled cases, calling the model through the Foundry project's Responses API with the
same instructions and output schema for each model, and scores the results. See evals/README.md."""

__version__ = "1.0.0"
