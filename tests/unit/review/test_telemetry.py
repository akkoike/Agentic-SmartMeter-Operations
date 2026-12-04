"""Telemetry of the review screen (T-94): the INFO records of the role switch and the S7 launch reach the exporter."""

import logging

import pytest

from ama17_review.telemetry import LOGGER, configure_telemetry


class Capture(logging.Handler):
    def __init__(self):
        super().__init__()
        self.messages = []

    def emit(self, record):
        self.messages.append(record.getMessage())


@pytest.fixture
def ama17_logger():
    logger = logging.getLogger(LOGGER)
    level, handlers = logger.level, list(logger.handlers)
    logger.setLevel(logging.NOTSET)
    yield logger
    logger.setLevel(level)
    logger.handlers[:] = handlers


def test_info_records_reach_the_exporter_handler(ama17_logger):
    capture = Capture()
    calls = []

    def fake_configure(credential, logger_name):
        # like configure_azure_monitor: an exporter handler on the named logger, the level left as it is
        calls.append((credential, logger_name))
        logging.getLogger(logger_name).addHandler(capture)

    assert configure_telemetry("cred", {"APPLICATIONINSIGHTS_CONNECTION_STRING": "InstrumentationKey=x"}, fake_configure)
    logging.getLogger("ama17.review").info("role switch by object %s to %s", "oid", "Vigilance.Approver")
    assert calls == [("cred", LOGGER)]
    assert capture.messages == ["role switch by object oid to Vigilance.Approver"]


def test_off_without_a_connection_string(ama17_logger):
    calls = []
    assert not configure_telemetry("cred", {}, lambda **kw: calls.append(kw))
    assert calls == []
