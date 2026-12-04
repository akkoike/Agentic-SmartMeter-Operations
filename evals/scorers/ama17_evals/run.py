"""Run the datasets: every case x model x repeat through the real Runner, one JSON line per case in
evals/results/<run id>/<model>/r<repeat>/<dataset>.jsonl (Git-ignored), plus meta.json with what makes the run
reproducible. A rerun with the same run ID skips the cases already written (resume after an interruption)."""

import json
import subprocess
import time
from datetime import datetime, timedelta, timezone

from .cases import DATASET_NAMES, build_world, load_cases
from .client import NoShield, ResponsesAgents, ScriptedResponse
from .paths import REPO, RESULTS
from .snapshot import load_labels, load_snapshot


def _git_commit() -> str:
    try:
        return subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=REPO, capture_output=True, text=True,
                              check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def _project_endpoint() -> str:
    outputs = json.loads((REPO / ".azure" / "dev" / "outputs.json").read_text(encoding="utf-8-sig"))
    return outputs["rxFoundryProjectEndpoint"]


class StubOpenAI:
    """Offline model for --stub: one tool call, then an empty proposal list (checks the plumbing, not quality)."""

    def __init__(self):
        self.responses = self
        self.n = 0

    def create(self, **kwargs):
        self.n += 1
        if "previous_response_id" not in kwargs or kwargs["input"][0].get("role") == "user":
            name = kwargs["tools"][0]["name"]
            call = type("C", (), {"type": "function_call", "name": name, "arguments": "{}", "call_id": f"c{self.n}"})()
            return ScriptedResponse(f"resp_{self.n}", [call], "", kwargs["model"])
        return ScriptedResponse(f"resp_{self.n}", [], json.dumps({"proposals": []}), kwargs["model"])


def run_case(case: dict, snapshot, settings, policy, client) -> dict:
    from ama17_agentrun.contracts import RunRequest
    from ama17_agentrun.memory import MemoryRunStore
    from ama17_agentrun.runner import Runner
    from ama17_agentrun.tools import Tools

    reader, store = build_world(snapshot, case)
    client.set_tools(Tools(reader, reader, policy))
    runs = MemoryRunStore()
    data_time = datetime.fromisoformat(case["request"]["dataTime"].replace("Z", "+00:00"))
    runner = Runner(settings, policy, reader, client, NoShield(), runs, store, clock=lambda: data_time + timedelta(minutes=5))
    request = RunRequest(agent=case["request"]["agent"], trigger=case["request"]["trigger"],
                         target=case["request"]["target"], correlationId=f"eval-{case['id']}", dataTime=data_time)
    first = len(client.stats)
    started = time.perf_counter()
    result = runner.launch(request)
    seconds = time.perf_counter() - started
    history = {p["proposalId"] for p in case.get("history", [])}
    proposals = [p for pid, p in store.ledger.items() if pid not in history]
    keep = ("signs", "scope", "priority", "metersOutNow", "lossRate", "baselineLossRate", "deteriorationPoints",
            "allowedProposalTypes", "excludedByRules", "arrearsAmount", "balance")
    facts = {p["model"]["responseId"]: {k: v for k, v in client.facts.get(p["model"]["responseId"], {}).items() if k in keep}
             for p in proposals}
    return {"caseId": case["id"], "launch": result.body(), "seconds": round(seconds, 3), "proposals": proposals,
            "audited": sorted({pid for pid, seq, status, _ in store.audit if pid not in history}),
            "facts": facts, "runs": [r for r in runs.rows("run|")],
            "calls": [s.__dict__ for s in client.stats[first:]]}


def run(args) -> int:
    from ama17_agentrun.agents import load_prompt
    from ama17_agentrun.config import load_settings
    from ama17_agentrun.rules import load_policy

    settings, policy = load_settings(), load_policy()
    snapshot, labels = load_snapshot(), load_labels()
    datasets = [d for d in args.datasets.split(",") if d]
    unknown = set(datasets) - set(DATASET_NAMES)
    if unknown:
        raise SystemExit(f"unknown datasets {sorted(unknown)}")
    only = {c for c in args.cases.split(",") if c}
    models = [m for m in args.models.split(",") if m]
    root = RESULTS / args.run_id
    root.mkdir(parents=True, exist_ok=True)
    meta_path = root / "meta.json"
    meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.exists() else {
        "runId": args.run_id, "startedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "gitCommit": _git_commit(), "models": models, "repeats": args.repeats, "datasets": datasets,
        "stub": bool(args.stub), "settingsVersion": settings.version, "rulesVersion": policy.version,
        "prompts": {a.agent_id: load_prompt(a).version for a in settings.agents.values()},
        "temperature": {a.agent_id: a.temperature for a in settings.agents.values()},
        "snapshot": snapshot.meta | {"tables": None}, "labels": {"generatorVersion": labels["generatorVersion"], "seed": labels["seed"]},
        "seed": "The Responses API takes no seed; the variation is measured by repeats (temperature as registered).",
        "safety": "NoShield stub (Prompt Shields never detects, harm severities 0)"}
    meta_path.write_text(json.dumps(meta, indent=1) + "\n", encoding="utf-8")

    if args.stub:
        make_client = lambda model: ResponsesAgents(StubOpenAI(), model, None, sleep=lambda s: None)  # noqa: E731
    else:
        from azure.ai.projects import AIProjectClient
        from azure.identity import AzureCliCredential

        project = AIProjectClient(endpoint=args.endpoint or _project_endpoint(), credential=AzureCliCredential())
        openai_client = project.get_openai_client().with_options(timeout=180, max_retries=0)
        make_client = lambda model: ResponsesAgents(openai_client, model, None)  # noqa: E731

    sets = {d: load_cases(d) for d in datasets}
    total = 0
    for repeat in range(1, args.repeats + 1):
        for model in models:
            client = make_client(model)
            for name in datasets:
                path = root / model / f"r{repeat}" / f"{name}.jsonl"
                path.parent.mkdir(parents=True, exist_ok=True)
                done = set()
                if path.exists():
                    done = {json.loads(line)["caseId"] for line in path.read_text(encoding="utf-8").splitlines() if line}
                for case in sets[name]["cases"]:
                    if case["id"] in done or (only and case["id"] not in only):
                        continue
                    try:
                        line = run_case(case, snapshot, settings, policy, client)
                    except Exception as error:  # noqa: BLE001 - recorded, the run goes on
                        line = {"caseId": case["id"], "error": f"{type(error).__name__}: {error}"[:500]}
                    with path.open("a", encoding="utf-8") as f:
                        f.write(json.dumps(line, ensure_ascii=False, default=str) + "\n")
                    total += 1
                    counts = line.get("launch", {}).get("counts", {})
                    print(f"{model} r{repeat} {name} {case['id']}: {line.get('error') or counts}", flush=True)
    meta["finishedAt"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    meta_path.write_text(json.dumps(meta, indent=1) + "\n", encoding="utf-8")
    print(f"{total} case runs written under {root}")
    return 0
