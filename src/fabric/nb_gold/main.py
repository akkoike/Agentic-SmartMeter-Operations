# nb_gold (T-19; design doc 7.4.4, 7.4.5): Silver -> Gold in lh_ama17. Every Gold table is recomputed and overwritten.
# The package ama17_daily is embedded above this cell by infra/scripts/postdeploy/3e-fabric-notebooks.ps1.
from ama17_daily import DailyConfig, gold

cfg = DailyConfig()


def table(name):
    return spark.read.table(name) if spark.catalog.tableExists(name) else None


def overwrite(df, name):
    df.write.format("delta").mode("overwrite").option("overwriteSchema", "true").saveAsTable(name)


readings, feeder, customers = table("silver_readings"), table("silver_feeder"), table("silver_customers")
events, billing = table("silver_events"), table("silver_billing")
if readings is None or feeder is None or customers is None:
    raise RuntimeError("Silver is empty: run nb_silver after readings and a complete customer snapshot have arrived")
if events is None:
    events = spark.createDataFrame([], "eventId string, meterId string, date date, eventType string")
balance = gold.energy_balance(readings, feeder, customers, cfg).cache()
overwrite(balance, "gold_energy_balance")
overwrite(gold.daily_meter(readings, cfg), "gold_daily_meter")
overwrite(gold.prepaid_status(readings, customers, cfg), "gold_prepaid_status")
overwrite(gold.theft_features(readings, events, customers, balance, cfg), "gold_theft_features")
if billing is not None:
    overwrite(gold.arrears(billing, customers), "gold_arrears")
    overwrite(gold.collection_efficiency(billing), "gold_collection_efficiency")
print(balance.groupBy("assetType").count().collect())
