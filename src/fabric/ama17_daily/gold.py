"""Silver -> Gold (nb_gold; design doc 7.4.4, spec 6.6, 04 D-67). Every Gold table is recomputed from Silver on each
run (the data is small: 2,000 meters x 30 days), so the notebook overwrites them. Dates are UTC (data time)."""

from pyspark.sql import DataFrame, Window
from pyspark.sql import functions as F

from .config import DailyConfig

def _day():
    return F.datediff(F.col("date"), F.lit("1970-01-01"))


def _meter_map(silver_customers: DataFrame) -> DataFrame:
    return silver_customers.select("meterId", "transformerId", "feederId").dropDuplicates(["meterId"])


def energy_balance(silver_readings: DataFrame, silver_feeder: DataFrame, silver_customers: DataFrame,
                   cfg: DailyConfig = DailyConfig()) -> DataFrame:
    """gold_energy_balance: per transformer or feeder and date, supplied and metered energy, loss and loss rate
    (loss / supplied, spec 6.6), "threshold exceeded" (recorded only), the baseline (mean loss rate of the previous
    `baseline_days` days, the day itself excluded) and the deterioration in points against it (04 D-67 (a))."""
    meters = silver_readings.join(_meter_map(silver_customers), "meterId")
    metered = (meters.groupBy(F.col("transformerId").alias("assetId"), "date")
               .agg(F.sum("importKWh").alias("meteredKWh"), F.countDistinct("meterId").alias("meters"))
               .unionByName(meters.groupBy(F.col("feederId").alias("assetId"), "date")
                            .agg(F.sum("importKWh").alias("meteredKWh"), F.countDistinct("meterId").alias("meters"))))
    supplied = (silver_feeder.groupBy("assetId", "assetType", "date")
                .agg(F.sum("suppliedKWh").alias("suppliedKWh"), F.count("*").alias("intervals")))
    days = Window.partitionBy("assetId").orderBy(_day()).rangeBetween(-cfg.baseline_days, -1)
    balance = (supplied.join(metered, ["assetId", "date"])
               .withColumn("lossKWh", F.col("suppliedKWh") - F.col("meteredKWh"))
               .withColumn("lossRate", F.col("lossKWh") / F.col("suppliedKWh"))
               .withColumn("thresholdExceeded", F.col("lossRate") > F.lit(cfg.loss_threshold))
               .withColumn("baselineDays", F.count("lossRate").over(days))
               .withColumn("baselineLossRate", F.when(F.col("baselineDays") >= cfg.min_baseline_days, F.avg("lossRate").over(days))))
    return (balance
            .withColumn("deteriorationPoints", (F.col("lossRate") - F.col("baselineLossRate")) * 100)
            .withColumn("deteriorated", F.coalesce(F.col("deteriorationPoints") >= F.lit(cfg.deterioration_points), F.lit(False)))
            .select("assetId", "assetType", "date", "suppliedKWh", "meteredKWh", "lossKWh", "lossRate", "thresholdExceeded",
                    "baselineLossRate", "baselineDays", "deteriorationPoints", "deteriorated", "meters", "intervals"))


def daily_meter(silver_readings: DataFrame, cfg: DailyConfig = DailyConfig()) -> DataFrame:
    """gold_daily_meter: per meter and date, kWh, missing rate, peak demand (kW) and the ratio to its own baseline."""
    days = Window.partitionBy("meterId").orderBy(_day()).rangeBetween(-cfg.baseline_days, -1)
    daily = (silver_readings.groupBy("meterId", "date")
             .agg(F.sum("importKWh").alias("kWh"), F.avg((F.col("sourceQuality") == "MISSING").cast("double")).alias("missingRate"),
                  F.max(F.col("importKWh") * 60 / F.col("intervalMinutes")).alias("maxDemandKW")))
    return daily.withColumn("baselineRatio", F.col("kWh") / F.avg("kWh").over(days))


def prepaid_status(silver_readings: DataFrame, silver_customers: DataFrame, cfg: DailyConfig = DailyConfig()) -> DataFrame:
    """gold_prepaid_status: latest balance of each prepaid meter and the days it lasts at the recent consumption."""
    latest = (silver_readings.where(F.col("balance").isNotNull())
              .withColumn("_n", F.row_number().over(Window.partitionBy("meterId").orderBy(F.col("intervalStart").desc())))
              .where("_n = 1").select("meterId", "balance", F.col("intervalStart").alias("balanceAt")))
    last_day = silver_readings.agg(F.max("date").alias("d")).collect()[0]["d"]
    spending = (silver_readings.where(F.col("date") > F.date_sub(F.lit(last_day), cfg.spending_days))
                .groupBy("meterId").agg((F.sum("importKWh") / F.countDistinct("date") * cfg.tariff_inr_per_kwh).alias("dailyCost")))
    prepaid = silver_customers.where(F.col("paymentType") == "PREPAID")
    return (prepaid.select("customerId", "meterId", "vulnerableFlag", "consent", "lastNoticeAt", "preferredLanguage", "timeZone")
            .withColumn("consentJson", F.to_json("consent"))  # the SQL analytics endpoint does not show array columns
            .join(latest, "meterId", "left").join(spending, "meterId", "left")
            .withColumn("daysLeft", F.when(F.col("dailyCost") > 0, F.col("balance") / F.col("dailyCost"))))


def collection_efficiency(silver_billing: DataFrame) -> DataFrame:
    """gold_collection_efficiency: per billing period whose due date has passed (as of the snapshot), paid / billed."""
    due = silver_billing.where(F.col("dueDate") < F.to_date("snapshotAt"))
    return (due.groupBy("billingPeriod")
            .agg(F.sum("billedAmount").alias("billedAmount"), F.sum("paidAmount").alias("paidAmount"), F.count("*").alias("bills"))
            .withColumn("collectionEfficiency", F.col("paidAmount") / F.col("billedAmount")))


def arrears(silver_billing: DataFrame, silver_customers: DataFrame) -> DataFrame:
    """gold_arrears: per postpaid customer, arrears, days past due, language, payment type and collection efficiency."""
    due = silver_billing.where(F.col("dueDate") < F.to_date("snapshotAt"))
    per_customer = (due.groupBy("customerId")
                    .agg(F.max("daysPastDue").alias("maxDaysPastDue"),
                         (F.sum("paidAmount") / F.sum("billedAmount")).alias("collectionEfficiency")))
    return (silver_customers.where(F.col("paymentType") == "POSTPAID")
            .select("customerId", "meterId", "arrearsAmount", "lastNoticeAt", "preferredLanguage", "paymentType", "vulnerableFlag")
            .join(per_customer, "customerId", "left"))


def theft_features(silver_readings: DataFrame, silver_events: DataFrame, silver_customers: DataFrame, balance: DataFrame,
                   cfg: DailyConfig = DailyConfig()) -> DataFrame:
    """gold_theft_features: per meter and date over the last `peer_days` days, tamper events, the ratio to its own
    baseline, peerRatio (its consumption against the mean of the other meters of the same transformer; 04 request 28) and
    the loss rate of its transformer. The score is a demo heuristic (assumption), not a model."""
    window = Window.partitionBy("meterId").orderBy(_day()).rangeBetween(-(cfg.peer_days - 1), 0)
    daily = daily_meter(silver_readings, cfg).join(_meter_map(silver_customers), "meterId")
    rolling = daily.withColumn("windowKWh", F.sum("kWh").over(window))
    peers = Window.partitionBy("transformerId", "date")
    rolling = (rolling.withColumn("_total", F.sum("windowKWh").over(peers)).withColumn("_n", F.count("*").over(peers))
               .withColumn("peerRatio", F.when(F.col("_n") > 1, F.col("windowKWh") / ((F.col("_total") - F.col("windowKWh")) / (F.col("_n") - 1)))))
    tamper = (silver_events.where(F.col("eventType").isin("COVER_OPEN", "MAGNETIC_TAMPER"))
              .groupBy("meterId", "date").agg(F.count("*").alias("_events")))
    zone = balance.where(F.col("assetType") == "TRANSFORMER").select(F.col("assetId").alias("transformerId"), "date",
                                                                     F.col("lossRate").alias("zoneLossRate"))
    features = (rolling.join(tamper, ["meterId", "date"], "left").fillna({"_events": 0})
                .withColumn("tamperEvents", F.sum("_events").over(window))
                .join(zone, ["transformerId", "date"], "left"))
    score = (F.greatest(F.lit(0.0), 1 - F.coalesce(F.col("peerRatio"), F.lit(1.0))) * 0.5
             + F.least(F.col("tamperEvents"), F.lit(1)) * 0.3
             + F.least(F.lit(1.0), F.greatest(F.lit(0.0), F.coalesce(F.col("zoneLossRate"), F.lit(0.0)) - cfg.loss_threshold) * 5) * 0.2)
    return (features.withColumn("score", score)
            .select("meterId", "transformerId", "date", "tamperEvents", F.col("baselineRatio").alias("consumptionRatio"),
                    "peerRatio", "zoneLossRate", "score"))
