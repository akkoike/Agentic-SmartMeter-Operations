# nb_silver (T-19; design doc 7.4.4, 7.4.5): Bronze -> Silver in lh_ama17. Run by pl_daily or by hand.
# The package ama17_daily is embedded above this cell by infra/scripts/postdeploy/3e-fabric-notebooks.ps1.
from delta.tables import DeltaTable

from ama17_daily import silver


def merge(df, table, keys):
    """MERGE INTO with the Silver keys of design doc 7.4.4 (creates the table on the first run)."""
    if not spark.catalog.tableExists(table):
        df.write.format("delta").saveAsTable(table)
        return
    condition = " and ".join(f"t.{k} = s.{k}" for k in keys)
    DeltaTable.forName(spark, table).alias("t").merge(df.alias("s"), condition) \
        .whenMatchedUpdateAll().whenNotMatchedInsertAll().execute()


raw = spark.read.table("bronze_raw").cache()
merge(silver.readings(raw), "silver_readings", ["meterId", "intervalStart"])
merge(silver.events(raw), "silver_events", ["eventId"])
merge(silver.feeder(raw), "silver_feeder", ["assetId", "intervalStart"])
customers = silver.customers(raw).cache()
if customers.limit(1).count():  # only a complete snapshot replaces the customers (SCD1, 02-spec D-69)
    customers.write.format("delta").mode("overwrite").option("overwriteSchema", "true").saveAsTable("silver_customers")
    merge(silver.billing(customers), "silver_billing", ["customerId", "billingPeriod"])
counts = {t: spark.read.table(t).count() for t in ("silver_readings", "silver_events", "silver_feeder", "silver_customers")
          if spark.catalog.tableExists(t)}
print(counts)
