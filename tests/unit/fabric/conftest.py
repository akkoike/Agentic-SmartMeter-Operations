"""Local Spark for the daily processing tests (T-19). Spark 4.0 like Fabric Runtime 2.0; data enters through JSON Lines
files so that only the JVM runs (Python workers fail on this Windows setup). Spark's launch scripts cannot handle the
repository path (spaces, non-ASCII), so Spark runs through an ASCII junction to the repository:

    New-Item -ItemType Junction -Path $env:USERPROFILE\\ama17-repo -Target <repository>

and a portable JDK 17 under .data/tools/jdk-17* (Git-ignored). The tests are skipped when either is missing.
"""

import json
import os
import sys
import tempfile
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
for path in (REPO / "src" / "data", REPO / "src" / "mock", REPO / "src" / "fabric"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

ASCII_REPO = Path(os.environ.get("AMA17_ASCII_REPO", Path.home() / "ama17-repo"))


def _spark_environment() -> str | None:
    """Sets JAVA_HOME and SPARK_HOME through the ASCII junction; returns why Spark cannot run, or None."""
    try:
        import pyspark
    except ImportError:
        return "pyspark is not installed (pip install 'pyspark>=4.0,<4.1')"
    root = ASCII_REPO if ASCII_REPO.exists() else REPO
    if not str(root).isascii() or " " in str(root):
        return f"no ASCII junction to the repository at {ASCII_REPO}"
    jdks = sorted((root / ".data" / "tools").glob("jdk-17*"))
    if not jdks and not os.environ.get("JAVA_HOME"):
        return "no JDK 17 under .data/tools"
    if jdks:
        os.environ["JAVA_HOME"] = str(jdks[-1])
    os.environ["SPARK_HOME"] = str(root / Path(pyspark.__file__).parent.relative_to(REPO))
    return None


@pytest.fixture(scope="session")
def spark():
    reason = _spark_environment()
    if reason:
        pytest.skip(reason)
    from pyspark.sql import SparkSession

    session = (SparkSession.builder.master("local[4]").appName("ama17-daily-tests")
               .config("spark.sql.shuffle.partitions", "8").config("spark.ui.enabled", "false")
               .config("spark.sql.session.timeZone", "UTC").config("spark.driver.memory", "3g").getOrCreate())
    session.sparkContext.setLogLevel("ERROR")
    yield session
    session.stop()


def raw_rows(messages, customers=None, snapshot_at=None, snapshot_id="MDMS-JW-TEST-SNAP", parts=None):
    """RawIngest rows as OneLake mirrors them: one row per message, arrays as JSON text."""
    rows = []
    for m in messages:
        row = {k: m[k] for k in ("dataType", "requestId", "batchId", "hesId", "sentAt", "schemaVersion")}
        for key in ("readings", "events", "feederReadings"):
            row[key] = json.dumps(m[key]) if key in m else None
        row["EventEnqueuedUtcTime"] = m["sentAt"]
        rows.append(row)
    if customers is not None:
        chunks = parts or [customers]
        for number, chunk in enumerate(chunks, start=1):
            rows.append({"dataType": "customers", "requestId": "r", "batchId": None, "hesId": "MOCK-HES-JW",
                         "sentAt": snapshot_at, "schemaVersion": "1.1", "snapshotId": snapshot_id, "partNumber": number,
                         "partCount": len(chunks), "snapshotAt": snapshot_at, "customers": json.dumps(chunk),
                         "EventEnqueuedUtcTime": snapshot_at})
    return rows


RAW_SCHEMA = ("dataType STRING, requestId STRING, batchId STRING, hesId STRING, sentAt TIMESTAMP, schemaVersion STRING, "
              "readings STRING, events STRING, feederReadings STRING, snapshotId STRING, partNumber INT, partCount INT, "
              "snapshotAt TIMESTAMP, customers STRING, EventEnqueuedUtcTime TIMESTAMP")


def load_raw(spark, rows):
    folder = tempfile.mkdtemp(prefix="ama17raw")
    path = os.path.join(folder, "raw.jsonl")
    with open(path, "w", encoding="utf-8") as f:
        for row in rows:
            f.write(json.dumps(row) + "\n")
    return spark.read.schema(RAW_SCHEMA).json(path).cache()
