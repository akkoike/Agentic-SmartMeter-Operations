"""HTTP handling of the proposal API, free of azure.functions so the unit tests call it directly. Returns
(status, body, headers)."""

import logging

from .service import ApiError, ProposalService

log = logging.getLogger("ama17.propapi")


def _error(error: ApiError) -> tuple[int, dict, dict]:
    return error.status, {"error": error.message}, {}


def handle_list(params: dict, service: ProposalService) -> tuple[int, dict, dict]:
    try:
        return 200, service.list_published(params.get("status"), params.get("limit"), params.get("after")), {}
    except ApiError as error:
        return _error(error)


def handle_ack(proposal_id: str, body: bytes, headers: dict, service: ProposalService) -> tuple[int, dict, dict]:
    try:
        item, tag = service.ack(proposal_id, body, _header(headers, "If-Match"))
        return 200, item, {"ETag": tag}
    except ApiError as error:
        return _error(error)
    except Exception:  # noqa: BLE001
        log.exception("ack failed")
        return 500, {"error": "ack failed"}, {}


def handle_decision(proposal_id: str, body: bytes, headers: dict, service: ProposalService) -> tuple[int, dict, dict]:
    try:
        item, tag = service.decide(proposal_id, body, _header(headers, "If-Match"))
        return 200, item, {"ETag": tag}
    except ApiError as error:
        return _error(error)
    except Exception:  # noqa: BLE001
        log.exception("decision failed")
        return 500, {"error": "decision failed"}, {}


def handle_settings_proposal(body: bytes, service: ProposalService) -> tuple[int, dict, dict]:
    """POST /api/settings/proposals (D-86 (g)): recorded in WORM only."""
    try:
        return 201, service.propose_setting(body), {}
    except ApiError as error:
        return _error(error)
    except Exception:  # noqa: BLE001
        log.exception("settings proposal failed")
        return 500, {"error": "settings proposal failed"}, {}


def handle_demo_reset(body: bytes, service: ProposalService, limits, enabled: bool) -> tuple[int, dict, dict]:
    """POST /api/demo/reset (T-33). 404 unless enabled (AMA17_DEMO_RESET_ENABLED), so the route does not exist in an
    environment that did not turn it on."""
    from pydantic import ValidationError

    from .reset import ResetRequest, demo_reset

    if not enabled:
        return 404, {"error": "not found"}, {}
    try:
        request = ResetRequest.model_validate_json(body)
    except ValidationError as error:
        fields = sorted({str(e["loc"][0]) for e in error.errors() if e["loc"]})
        return 400, {"error": f"invalid reset request: {', '.join(fields) or 'body'}"}, {}
    try:
        return 200, demo_reset(service, limits, request), {}
    except ApiError as error:
        return _error(error)
    except Exception:  # noqa: BLE001
        log.exception("demo reset failed")
        return 500, {"error": "demo reset failed"}, {}


def _header(headers: dict, name: str) -> str | None:
    return next((v for k, v in headers.items() if k.lower() == name.lower()), None)
