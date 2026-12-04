"""Telemetry of the review screen: Azure Monitor (Application Insights) with the managed identity."""

import logging
import os

LOGGER = "ama17"


def configure_telemetry(credential, env=os.environ, configure=None) -> bool:
    """Send the "ama17" loggers to Application Insights when a connection string is set. Returns whether it is on.

    The level is set to INFO here: under gunicorn nothing sets it, so the effective level is the root's WARNING and the
    INFO records (role switch, S7 launch; D-48) were dropped before reaching the exporter (T-94, 2026-12-01)."""
    if not env.get("APPLICATIONINSIGHTS_CONNECTION_STRING"):
        return False
    if configure is None:
        from azure.monitor.opentelemetry import configure_azure_monitor as configure
    configure(credential=credential, logger_name=LOGGER)
    logging.getLogger(LOGGER).setLevel(logging.INFO)
    return True
