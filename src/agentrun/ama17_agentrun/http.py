"""HTTP handling of the runner, kept free of azure.functions so the unit tests call it directly.

POST /runs        one C3 request -> 200 (done or duplicate), 400 (C3 violation), 429 (launches per hour), 500
POST /runs/daily  {"dataTime", "correlationId", "agents"?}: the daily launch of A-01, A-02, A-03 and A-05 after Gold
                  (pl_daily), one C3 launch per agent with correlationId "<correlationId>:<agent>"
"""

import json
import logging

from pydantic import ValidationError

from .contracts import RunRequest
from .runner import Runner, RunRejected

DAILY_AGENTS = ("A-01", "A-02", "A-03", "A-05")
log = logging.getLogger("ama17.agentrun")


def _errors(error: ValidationError) -> list[str]:
    return [f"{'.'.join(str(p) for p in e['loc'])}: {e['msg']}" for e in error.errors()[:10]]


def handle_run(body: bytes, runner: Runner) -> tuple[int, dict]:
    try:
        request = RunRequest.model_validate_json(body)
        result = runner.launch(request)
    except ValidationError as error:
        return 400, {"error": "invalid request", "details": _errors(error)}
    except RunRejected as error:
        return 400, {"error": str(error)}
    except Exception:  # noqa: BLE001 - details go to the log, not to the caller
        log.exception("launch failed")
        return 500, {"error": "launch failed"}
    return result.http_status, result.body()


def handle_daily(body: bytes, runner: Runner) -> tuple[int, dict]:
    try:
        raw = json.loads(body or b"{}")
        if not isinstance(raw, dict):
            return 400, {"error": "the body must be a JSON object"}
        if not isinstance(raw.get("correlationId"), str) or not raw["correlationId"]:
            return 400, {"error": "correlationId is required"}
        agents = raw.get("agents") or list(DAILY_AGENTS)
        if not isinstance(agents, list) or set(agents) - set(DAILY_AGENTS):
            return 400, {"error": f"agents must be a subset of {list(DAILY_AGENTS)}"}
        requests = [RunRequest.model_validate({"agent": a, "trigger": "daily", "dataTime": raw.get("dataTime"),
                                               "correlationId": f"{raw.get('correlationId')}:{a}"}) for a in agents]
    except (ValueError, TypeError, ValidationError) as error:
        return 400, {"error": "invalid request", "details": _errors(error) if isinstance(error, ValidationError) else [str(error)]}
    results = {}
    for request in requests:
        status, payload = handle_run(request.model_dump_json(by_alias=True).encode(), runner)
        results[request.agent] = {"httpStatus": status, **payload}
    worst = max(r["httpStatus"] for r in results.values())
    return (200 if worst < 500 else 500), {"launches": results}


def handle_tool(name: str, params: dict[str, str], tools) -> tuple[int, dict]:
    """GET /tools/{name} (C4). 400 for malformed input; the error text never echoes data."""
    from .tools import ToolError

    try:
        return 200, tools.call(name, dict(params))
    except ToolError as error:
        return 400, {"error": str(error)}
    except Exception:  # noqa: BLE001
        log.exception("tool %s failed", name)
        return 500, {"error": "tool failed"}
