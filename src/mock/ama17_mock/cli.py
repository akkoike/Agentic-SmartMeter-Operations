"""Entry point of the ama17-mock image (design doc 6.1). Settings come from environment variables:

  AMA17_TABLE_ENDPOINT   Table endpoint of the mock storage account (managed identity; empty = in-memory store)
  AMA17_SWITCH_TIME      end of the backfill (ISO 8601 UTC), printed by nb_backfill (T-66); default = generator end
  AMA17_RETENTION_DAYS   days to keep sent rows (default 3)
  AMA17_MAX_INTERVALS    intervals per simulate run (default 8)
  AMA17_PUSH_MAX_INTERVALS  intervals per hespush run (default 4: about 20 requests, inside APIM's 60 per minute)
  AMA17_INGEST_URL       base URL of the APIM inbound API, e.g. https://<apim>.azure-api.net/v1 (hespush, custpush)
  AMA17_KEYVAULT_URL     mock-side Key Vault holding the client certificate and the APIM subscription key
  AMA17_CLIENT_CERT_SECRET  secret name of the client certificate (default ama17-mock-hes-client)
  AMA17_APIM_KEY_SECRET  secret name of the APIM subscription key (default ama17-mock-hes-apim-key)
  AMA17_PROPOSALS_URL    base URL of the proposal API (I-05, I-06); default AMA17_INGEST_URL

  python -m ama17_mock simulate --mode normal|accelerated --seed 42
  python -m ama17_mock hespush --seed 42
  python -m ama17_mock custpush --seed 42
  python -m ama17_mock hespull --seed 42
  python -m ama17_mock serve --port 8000
"""

import argparse
import json
import os
import sys
from dataclasses import asdict, replace
from datetime import datetime, timezone

from ama17_data import GeneratorConfig, generate

from .pull import ProposalPuller, ground_truth
from .push import CustomerPusher, HesPusher
from .scenarios import ScenarioLibrary
from .sender import request_from_key_vault, sender_from_key_vault
from .simulate import Simulator
from .store import AzureTableStore, MemoryStore


def _parse(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def build_simulator(seed: int) -> Simulator:
    endpoint = os.environ.get("AMA17_TABLE_ENDPOINT", "")
    store = AzureTableStore(endpoint) if endpoint else MemoryStore()
    switch = os.environ.get("AMA17_SWITCH_TIME")
    dataset = generate(replace(GeneratorConfig(), seed=seed))
    return Simulator(store, dataset, ScenarioLibrary(), _parse(switch) if switch else None,
                     int(os.environ.get("AMA17_RETENTION_DAYS", "3")), int(os.environ.get("AMA17_MAX_INTERVALS", "8")))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="ama17_mock")
    sub = parser.add_subparsers(dest="command", required=True)
    sim = sub.add_parser("simulate")
    sim.add_argument("--mode", choices=("normal", "accelerated"), default=None,
                     help="switch the data clock before running (kept in the state table)")
    sim.add_argument("--seed", type=int, default=GeneratorConfig.seed)
    srv = sub.add_parser("serve")
    srv.add_argument("--seed", type=int, default=GeneratorConfig.seed)
    srv.add_argument("--port", type=int, default=8000)
    for name in ("hespush", "custpush", "hespull"):
        sub.add_parser(name).add_argument("--seed", type=int, default=GeneratorConfig.seed)
    args = parser.parse_args(argv)
    simulator = build_simulator(args.seed)
    cert_secret = os.environ.get("AMA17_CLIENT_CERT_SECRET", "ama17-mock-hes-client")
    key_secret = os.environ.get("AMA17_APIM_KEY_SECRET", "ama17-mock-hes-apim-key")
    if args.command == "hespull":
        request, key = request_from_key_vault(os.environ["AMA17_KEYVAULT_URL"], cert_secret, key_secret)
        base = os.environ.get("AMA17_PROPOSALS_URL") or os.environ["AMA17_INGEST_URL"]
        truth = ground_truth(simulator.dataset, simulator.active_scenario())
        result = ProposalPuller(simulator.store, request, base, key, truth).run(datetime.now(timezone.utc))
        print(json.dumps(asdict(result)))
        return 1 if result.failures else 0
    if args.command in ("hespush", "custpush"):
        sender = sender_from_key_vault(os.environ["AMA17_INGEST_URL"], os.environ["AMA17_KEYVAULT_URL"], cert_secret,
                                       key_secret)
        now = datetime.now(timezone.utc)
        generated_until = simulator.state().next_interval
        if args.command == "hespush":
            result = HesPusher(simulator.store, simulator.dataset, sender, simulator.switch_time,
                               max_intervals=int(os.environ.get("AMA17_PUSH_MAX_INTERVALS", "4"))).run(generated_until, now)
            summary = {k: v for k, v in asdict(result).items() if k != "sent"}
        else:
            result = CustomerPusher(simulator.dataset, sender).run(generated_until, simulator.active_scenario(), now,
                                                                   simulator.store)
            summary = {k: v for k, v in asdict(result).items() if k != "parts"}
        print(json.dumps(summary, default=str))
        return 1 if summary["failure"] else 0
    if args.command == "simulate":
        now = datetime.now(timezone.utc)
        if args.mode and simulator.clock(now).mode != args.mode:
            simulator.set_mode(args.mode, now)
        result = simulator.run(now)
        print(json.dumps({"intervals": result.intervals, "transactions": result.transactions,
                          "seconds": round(result.seconds, 2), "dataTime": result.data_time.isoformat(),
                          "deleted": result.deleted}))
        return 0
    import uvicorn

    from .app import create_app

    uvicorn.run(create_app(simulator), host="0.0.0.0", port=args.port)
    return 0


if __name__ == "__main__":
    sys.exit(main())
