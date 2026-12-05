"""Azure Functions entry point of the runner (func-ama17-agentrun-dev-ins-002; design doc 7.5.1). Function keys protect
the routes (04 D-47); the app is reachable through its private endpoint only.

App settings (set at deployment, T-28; no secrets):
  AMA17_STORAGE_BLOB / AMA17_STORAGE_QUEUE / AMA17_STORAGE_TABLE   endpoints of the proposal store stama17devins002
  AMA17_CONTENT_SAFETY_ENDPOINT                                    Content Safety account
  AMA17_FOUNDRY_PROJECT_ENDPOINT                                   Foundry project
  AMA17_LAKEHOUSE_SQL_ENDPOINT / AMA17_LAKEHOUSE_DATABASE          SQL analytics endpoint of lh_ama17 (T-23)
  AMA17_EVENTHOUSE_URI / AMA17_EVENTHOUSE_DATABASE                 Eventhouse query URI and KQL database ID (outages)
  APPLICATIONINSIGHTS_CONNECTION_STRING                            telemetry, sent with the managed identity
"""

import json
import os
import threading

import azure.functions as func

from ama17_agentrun import telemetry
from ama17_agentrun.http import handle_daily, handle_run, handle_tool

app = func.FunctionApp(http_auth_level=func.AuthLevel.FUNCTION)
_runner = None
_tools = None
_lakehouse = None
_lock = threading.Lock()


def lakehouse():
    global _lakehouse
    with _lock:
        if _lakehouse is None:
            from azure.identity import ManagedIdentityCredential

            from ama17_agentrun.lakehouse import SqlLakehouse

            env = os.environ
            _lakehouse = SqlLakehouse(env["AMA17_LAKEHOUSE_SQL_ENDPOINT"], env["AMA17_LAKEHOUSE_DATABASE"],
                                      ManagedIdentityCredential(), env.get("AMA17_EVENTHOUSE_URI", ""),
                                      env.get("AMA17_EVENTHOUSE_DATABASE", ""))
        return _lakehouse


def tools():
    global _tools
    data = lakehouse()
    with _lock:
        if _tools is None:
            from ama17_agentrun.rules import load_policy
            from ama17_agentrun.tools import Tools

            telemetry.configure()
            _tools = Tools(data, data, load_policy())
        return _tools


def runner():
    global _runner
    data = lakehouse()
    with _lock:
        if _runner is None:
            from azure.identity import ManagedIdentityCredential

            from ama17_agentrun.azure_clients import ContentSafety, FoundryAgents, StorageProposalStore, StorageRunStore
            from ama17_agentrun.config import load_settings
            from ama17_agentrun.rules import load_policy
            from ama17_agentrun.runner import Runner

            telemetry.configure()
            credential = ManagedIdentityCredential()
            env = os.environ
            _runner = Runner(
                load_settings(), load_policy(),
                data,
                FoundryAgents(env["AMA17_FOUNDRY_PROJECT_ENDPOINT"], credential),
                ContentSafety(env["AMA17_CONTENT_SAFETY_ENDPOINT"], credential),
                StorageRunStore(env["AMA17_STORAGE_TABLE"], credential),
                StorageProposalStore(env["AMA17_STORAGE_BLOB"], env["AMA17_STORAGE_QUEUE"], env["AMA17_STORAGE_TABLE"], credential))
        return _runner


def _reply(status: int, payload: dict) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(payload, ensure_ascii=False), status_code=status, mimetype="application/json")


@app.route(route="runs", methods=["POST"])
def runs_http(req: func.HttpRequest) -> func.HttpResponse:
    return _reply(*handle_run(req.get_body(), runner()))


@app.route(route="runs/daily", methods=["POST"])
def runs_daily(req: func.HttpRequest) -> func.HttpResponse:
    return _reply(*handle_daily(req.get_body(), runner()))


@app.route(route="runs/window", methods=["POST"])
def runs_window(req: func.HttpRequest) -> func.HttpResponse:
    """AQ-03: one Activator invocation per time window; the runner reads the meters from the Eventhouse (T-20)."""
    from ama17_agentrun.alerts import EventhouseLowCredit, handle_window

    data = lakehouse()
    return _reply(*handle_window(req.get_body(), runner(), EventhouseLowCredit(data.kusto_uri, data.kusto_database, data.credential)))


@app.route(route="tools/{name}", methods=["GET"])
def tools_http(req: func.HttpRequest) -> func.HttpResponse:
    return _reply(*handle_tool(req.route_params.get("name", ""), dict(req.params), tools()))
