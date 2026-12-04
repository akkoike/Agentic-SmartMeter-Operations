"""Azure Functions entry point of the proposal API (func-ama17-propapi-dev-ins-002; design doc 7.6). Function keys
protect the routes (APIM for I-05 and I-06, the review screen for decisions; 04 D-47); private endpoint only.

App settings (set at deployment, T-28; no secrets):
  AMA17_STORAGE_TABLE / AMA17_STORAGE_BLOB            proposal store stama17devins002 (ledger and WORM audit)
  AMA17_EVENTHOUSE_URI / AMA17_EVENTHOUSE_DATABASE    data clock (latest interval in Readings)
  APPLICATIONINSIGHTS_CONNECTION_STRING               telemetry, sent with the managed identity
  AMA17_DEMO_RESET_ENABLED                            "true" turns on POST /api/demo/reset (T-33, dev only)
"""

import json
import logging
import os
import threading

import azure.functions as func

from ama17_propapi.http import handle_ack, handle_decision, handle_demo_reset, handle_list, handle_settings_proposal

app = func.FunctionApp(http_auth_level=func.AuthLevel.FUNCTION)
_service = None
_limits = None
_lock = threading.Lock()


def service():
    global _service
    with _lock:
        if _service is None:
            from azure.identity import ManagedIdentityCredential

            from ama17_propapi.clock import EventhouseClock
            from ama17_propapi.ledger import StorageLedger
            from ama17_propapi.service import ProposalService

            if os.environ.get("APPLICATIONINSIGHTS_CONNECTION_STRING"):
                from azure.monitor.opentelemetry import configure_azure_monitor

                configure_azure_monitor(credential=ManagedIdentityCredential(), logger_name="ama17")
            credential = ManagedIdentityCredential()
            env = os.environ
            _service = ProposalService(StorageLedger(env["AMA17_STORAGE_TABLE"], env["AMA17_STORAGE_BLOB"], credential),
                                       EventhouseClock(env["AMA17_EVENTHOUSE_URI"], env["AMA17_EVENTHOUSE_DATABASE"], credential))
        return _service


def _reply(status: int, payload: dict, headers: dict) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(payload, ensure_ascii=False), status_code=status, headers=headers,
                             mimetype="application/json")


@app.route(route="proposals", methods=["GET"])
def list_proposals(req: func.HttpRequest) -> func.HttpResponse:
    return _reply(*handle_list(dict(req.params), service()))


@app.route(route="proposals/{proposal_id}/ack", methods=["POST"])
def ack_proposal(req: func.HttpRequest) -> func.HttpResponse:
    return _reply(*handle_ack(req.route_params["proposal_id"], req.get_body(), dict(req.headers), service()))


@app.route(route="proposals/{proposal_id}/decision", methods=["POST"])
def approve_proposal(req: func.HttpRequest) -> func.HttpResponse:
    return _reply(*handle_decision(req.route_params["proposal_id"], req.get_body(), dict(req.headers), service()))


@app.route(route="settings/proposals", methods=["POST"])
def settings_proposal(req: func.HttpRequest) -> func.HttpResponse:
    """D-86 (g): a settings change proposal of the review screen, appended to WORM only."""
    return _reply(*handle_settings_proposal(req.get_body(), service()))


@app.route(route="demo/reset", methods=["POST"])
def demo_reset(req: func.HttpRequest) -> func.HttpResponse:
    """T-33 (nb_reset ①): ends the open proposals (expired / failed) and frees the runner's limit slots."""
    global _limits
    enabled = os.environ.get("AMA17_DEMO_RESET_ENABLED", "").strip().lower() == "true"
    if enabled:
        with _lock:
            if _limits is None:
                from azure.identity import ManagedIdentityCredential

                from ama17_propapi.reset import StorageRunLimits

                _limits = StorageRunLimits(os.environ["AMA17_STORAGE_TABLE"], ManagedIdentityCredential())
    return _reply(*handle_demo_reset(req.get_body(), service() if enabled else None, _limits, enabled))


@app.timer_trigger(schedule="0 */5 * * * *", arg_name="timer", run_on_startup=False)
def expire_timer(timer: func.TimerRequest) -> None:
    expired = service().expire()
    logging.getLogger("ama17.propapi").info("expire_timer: %s", "clock unknown" if expired is None else f"{expired} expired")
