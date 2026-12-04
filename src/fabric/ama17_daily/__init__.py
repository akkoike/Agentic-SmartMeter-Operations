"""Daily processing of the AMA-17 demo (T-19; design doc 7.4.4, spec 6.6). PySpark with built-in functions only (no
Python UDFs), so the same code runs in the Fabric notebooks nb_silver / nb_gold and in local unit tests."""

from .config import DailyConfig

__all__ = ["DailyConfig"]
