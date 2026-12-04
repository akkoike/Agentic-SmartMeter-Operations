"""python -m ama17_evals <command>. Run with PYTHONPATH=evals/scorers (see evals/README.md)."""

import argparse
import sys
from datetime import date


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="ama17_evals")
    sub = parser.add_subparsers(dest="command", required=True)
    s = sub.add_parser("snapshot", help="export the base snapshot from the Lakehouse and the generator labels")
    s.add_argument("--endpoint", required=True, help="Lakehouse SQL analytics endpoint")
    s.add_argument("--database", default="lh_ama17")
    s.add_argument("--gold-day", required=True, type=date.fromisoformat)
    c = sub.add_parser("cases", help="build the case files of the datasets from the snapshot (deterministic)")
    c.add_argument("--check", action="store_true", help="fail if the committed case files differ")
    r = sub.add_parser("run", help="run datasets with models (calls the model: inference cost)")
    r.add_argument("--models", default="gpt-54-mini,gpt-54")
    r.add_argument("--datasets", default="theft,loss,protection,outage,attacks")
    r.add_argument("--repeats", type=int, default=3)
    r.add_argument("--run-id", required=True)
    r.add_argument("--endpoint", default="", help="Foundry project endpoint (default: .azure/dev/outputs.json)")
    r.add_argument("--cases", default="", help="comma-separated case IDs to run only those")
    r.add_argument("--stub", action="store_true", help="offline: a scripted model instead of Foundry (harness check)")
    k = sub.add_parser("score", help="score a run and write evals/reports/<date>-<run id>.md")
    k.add_argument("--run-id", required=True)
    args = parser.parse_args(argv)

    if args.command == "snapshot":
        from azure.identity import AzureCliCredential

        from .paths import REPO  # noqa: F401 - import paths for ama17_agentrun
        from ama17_agentrun.lakehouse import SqlLakehouse

        from .snapshot import export_labels, export_snapshot

        lakehouse = SqlLakehouse(args.endpoint, args.database, AzureCliCredential(), timeout=120)
        meta = export_snapshot(lakehouse, args.gold_day, f"{args.database} (Fabric Lakehouse SQL analytics endpoint)")
        labels = export_labels()
        print(f"snapshot gold day {meta['goldDay']}: {meta['rows']}")
        print(f"labels: {len(labels['meters'])} meters, generator {labels['generatorVersion']} seed {labels['seed']}")
        return 0
    if args.command == "cases":
        from .cases import build_all, check_all

        return check_all() if args.check else build_all()
    if args.command == "run":
        from .run import run

        return run(args)
    if args.command == "score":
        from .score import score

        return score(args.run_id)
    return 2


if __name__ == "__main__":
    sys.exit(main())
