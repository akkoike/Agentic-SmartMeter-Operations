"""OpenTelemetry for the runner (G-07, FR-18, A5). Spans go to Application Insights with the managed identity, because
local authentication is disabled there (04 D-39; the app needs Monitoring Metrics Publisher). Without a connection
string (unit tests, local runs) the global tracer provider is used as it is.

Attributes carry IDs, counts, tokens and verdicts only; no customer data and no generated text (personal data stays out
of the logs). The trace ID of the run span is stored with each proposal (traceId), so a proposal leads to its trace."""

import logging
import os
import threading

from opentelemetry import trace

_configured = False
_lock = threading.Lock()
log = logging.getLogger("ama17.agentrun")


def configure() -> None:
    global _configured
    with _lock:
        if _configured or not os.environ.get("APPLICATIONINSIGHTS_CONNECTION_STRING"):
            _configured = True
            return
        from azure.identity import ManagedIdentityCredential
        from azure.monitor.opentelemetry import configure_azure_monitor

        configure_azure_monitor(credential=ManagedIdentityCredential(), logger_name="ama17")
        _configured = True


def tracer() -> trace.Tracer:
    return trace.get_tracer("ama17.agentrun")


def trace_id() -> str:
    context = trace.get_current_span().get_span_context()
    return format(context.trace_id, "032x") if context.is_valid else ""
