"""Bronze -> Silver (nb_silver). Input is bronze_raw (RawIngest of the Eventhouse made available in OneLake): one row per
APIM message, arrays as JSON text (dynamic columns) or as arrays. Every function returns the de-duplicated rows; the
notebook MERGEs them into the Silver Delta tables with the keys of design doc 7.4.4. Dates are UTC (data time)."""

from pyspark.sql import DataFrame, Window
from pyspark.sql import functions as F
from pyspark.sql import types as T

READING = T.StructType([
    T.StructField("meterId", T.StringType()), T.StructField("intervalStart", T.StringType()),
    T.StructField("intervalMinutes", T.IntegerType()), T.StructField("importKWh", T.DoubleType()),
    T.StructField("exportKWh", T.DoubleType()), T.StructField("voltageV", T.DoubleType()),
    T.StructField("currentA", T.DoubleType()), T.StructField("powerFactor", T.DoubleType()),
    T.StructField("quality", T.StringType()), T.StructField("balance", T.DoubleType()),
])
EVENT = T.StructType([
    T.StructField("eventId", T.StringType()), T.StructField("meterId", T.StringType()),
    T.StructField("occurredAt", T.StringType()), T.StructField("eventType", T.StringType()),
    T.StructField("severity", T.StringType()), T.StructField("attributes", T.MapType(T.StringType(), T.StringType())),
])
FEEDER = T.StructType([
    T.StructField("assetId", T.StringType()), T.StructField("assetType", T.StringType()),
    T.StructField("intervalStart", T.StringType()), T.StructField("suppliedKWh", T.DoubleType()),
])
BILL = T.StructType([
    T.StructField("billingPeriod", T.StringType()), T.StructField("billedKWh", T.DoubleType()),
    T.StructField("billedAmount", T.DoubleType()), T.StructField("dueDate", T.StringType()),
    T.StructField("paidAmount", T.DoubleType()), T.StructField("daysPastDue", T.IntegerType()),
])
CONSENT = T.StructType([T.StructField(n, T.StringType()) for n in
                        ("type", "legalBasis", "purpose", "grantedOn", "expiresOn", "withdrawnOn")])
CUSTOMER = T.StructType([
    T.StructField("customerId", T.StringType()), T.StructField("meterId", T.StringType()),
    T.StructField("transformerId", T.StringType()), T.StructField("feederId", T.StringType()),
    T.StructField("paymentType", T.StringType()), T.StructField("tariffCode", T.StringType()),
    T.StructField("vulnerableFlag", T.BooleanType()), T.StructField("consent", T.ArrayType(CONSENT)),
    T.StructField("preferredLanguage", T.StringType()), T.StructField("timeZone", T.StringType()),
    T.StructField("arrearsAmount", T.DoubleType()), T.StructField("lastNoticeAt", T.StringType()),
    T.StructField("billingHistory", T.ArrayType(BILL)), T.StructField("remarks", T.StringType()),
])
DELIVERY = ("EventEnqueuedUtcTime", "sentAt")


def _array(df: DataFrame, column: str, element: T.StructType):
    """The array column as array<element>, whether OneLake stored the dynamic column as JSON text or as an array."""
    if isinstance(df.schema[column].dataType, T.StringType):
        return F.from_json(F.col(column), T.ArrayType(element))
    return F.col(column).cast(T.ArrayType(element))


def _delivery(df: DataFrame) -> list[str]:
    return [c for c in DELIVERY if c in df.columns]


def _latest(df: DataFrame, keys: list[str]) -> DataFrame:
    """Later deliveries win: Event Hubs enqueue time, then the HES send time, then the batch ID."""
    order = [F.col(c).desc_nulls_last() for c in _delivery(df)] + [F.col("batchId").desc()]
    window = Window.partitionBy(*keys).orderBy(*order)
    return df.withColumn("_n", F.row_number().over(window)).where("_n = 1").drop("_n")


def _explode(raw: DataFrame, data_type: str, column: str, element: T.StructType) -> DataFrame:
    keep = ["batchId", "requestId", *_delivery(raw)]
    return (raw.where(F.col("dataType") == data_type)
            .select(*keep, F.explode(_array(raw, column, element)).alias("x"))
            .select("x.*", *keep))


def readings(raw: DataFrame) -> DataFrame:
    """silver_readings: one row per (meterId, intervalStart). A MISSING interval gets the mean of the nearest valid
    values before and after it (linear interpolation at the midpoint) and quality ESTIMATED; sourceQuality keeps the
    quality as received (design doc 7.4.4)."""
    rows = _latest(_explode(raw, "readings", "readings", READING).withColumn("intervalStart", F.to_timestamp("intervalStart")),
                   ["meterId", "intervalStart"])
    by_meter = Window.partitionBy("meterId").orderBy("intervalStart")
    valid = F.when(F.col("quality") != "MISSING", F.col("importKWh"))
    before = F.last(valid, ignorenulls=True).over(by_meter.rowsBetween(Window.unboundedPreceding, -1))
    after = F.first(valid, ignorenulls=True).over(by_meter.rowsBetween(1, Window.unboundedFollowing))
    missing = F.col("quality") == "MISSING"
    return (rows.withColumn("sourceQuality", F.col("quality"))
            .withColumn("importKWh", F.when(missing, F.coalesce((before + after) / 2, before, after, F.lit(0.0)))
                        .otherwise(F.col("importKWh")))
            .withColumn("quality", F.when(missing, F.lit("ESTIMATED")).otherwise(F.col("quality")))
            .withColumn("date", F.to_date("intervalStart"))
            .select("meterId", "intervalStart", "date", "intervalMinutes", "importKWh", "exportKWh", "voltageV", "currentA",
                    "powerFactor", "quality", "sourceQuality", "balance", "batchId", "requestId"))


def events(raw: DataFrame) -> DataFrame:
    """silver_events: one row per eventId."""
    rows = _latest(_explode(raw, "events", "events", EVENT).withColumn("occurredAt", F.to_timestamp("occurredAt")), ["eventId"])
    return (rows.withColumn("date", F.to_date("occurredAt"))
            .select("eventId", "meterId", "occurredAt", "date", "eventType", "severity", "attributes", "batchId", "requestId"))


def feeder(raw: DataFrame) -> DataFrame:
    """silver_feeder: one row per (assetId, intervalStart)."""
    rows = _latest(_explode(raw, "feeder-readings", "feederReadings", FEEDER)
                   .withColumn("intervalStart", F.to_timestamp("intervalStart")), ["assetId", "intervalStart"])
    return (rows.withColumn("date", F.to_date("intervalStart"))
            .select("assetId", "assetType", "intervalStart", "date", "suppliedKWh", "batchId", "requestId"))


def complete_snapshots(raw: DataFrame) -> DataFrame:
    """Snapshots whose parts 1..partCount have all arrived (02-spec D-69), with their time."""
    parts = raw.where(F.col("dataType") == "customers").select("snapshotId", "partNumber", "partCount", "snapshotAt")
    return (parts.groupBy("snapshotId")
            .agg(F.countDistinct("partNumber").alias("parts"), F.max("partCount").alias("partCount"),
                 F.min("partCount").alias("minPartCount"), F.max("snapshotAt").alias("snapshotAt"))
            .where((F.col("parts") == F.col("partCount")) & (F.col("partCount") == F.col("minPartCount")))
            .select("snapshotId", "snapshotAt"))


def customers(raw: DataFrame) -> DataFrame:
    """silver_customers (SCD1): the customers of the latest complete snapshot. A snapshot with a missing part never
    becomes the latest."""
    latest = complete_snapshots(raw).orderBy(F.col("snapshotAt").desc(), F.col("snapshotId").desc()).limit(1)
    parts = raw.where(F.col("dataType") == "customers").join(latest.select("snapshotId"), "snapshotId")
    parts = _latest(parts, ["snapshotId", "partNumber"])
    return (parts.select("snapshotId", "snapshotAt", F.explode(_array(parts, "customers", CUSTOMER)).alias("c"))
            .select("c.*", "snapshotId", "snapshotAt"))


def upsert(existing: DataFrame, incoming: DataFrame, keys: list[str]) -> DataFrame:
    """MERGE semantics on DataFrames (incoming rows replace existing rows with the same keys). The notebook does the
    same with a Delta MERGE on these keys; this function lets the unit tests check the result without Delta."""
    both = existing.withColumn("_incoming", F.lit(0)).unionByName(incoming.withColumn("_incoming", F.lit(1)))
    window = Window.partitionBy(*keys).orderBy(F.col("_incoming").desc())
    return both.withColumn("_n", F.row_number().over(window)).where("_n = 1").drop("_n", "_incoming")


def billing(silver_customers: DataFrame) -> DataFrame:
    """silver_billing: one row per (customerId, billingPeriod) from the billingHistory of the latest snapshot. The
    notebook MERGEs on that key, so receiving the same six periods again does not duplicate them."""
    return (silver_customers.where(F.col("paymentType") == "POSTPAID")
            .select("customerId", "meterId", "snapshotId", "snapshotAt", F.explode("billingHistory").alias("b"))
            .select("customerId", "meterId", "b.*", "snapshotId", "snapshotAt")
            .withColumn("dueDate", F.to_date("dueDate"))
            .dropDuplicates(["customerId", "billingPeriod"]))
