"""Glue Spark job: raw transaction events -> curated, deduplicated Parquet.

Deployed by terraform/modules/glue_catalog (aws_s3_object + aws_glue_job).
Terraform passes the job arguments below through `default_arguments`:

    --SOURCE_DATABASE  Glue database of the raw zone (filled by the crawler)
    --SOURCE_TABLE     table created by the crawler from Firehose output
    --TARGET_PATH      s3:// path in the curated zone
    --TARGET_DATABASE  Glue database where the curated table is registered

The job uses Glue job bookmarks (enabled in Terraform) so each run only reads
partitions it has not processed before. It only runs inside AWS Glue: the
`awsglue` library is not installable from PyPI.
"""

import sys

from awsglue.context import GlueContext
from awsglue.job import Job
from awsglue.utils import getResolvedOptions
from pyspark.context import SparkContext
from pyspark.sql import DataFrame, Window
from pyspark.sql import functions as F

ARGS = ["JOB_NAME", "SOURCE_DATABASE", "SOURCE_TABLE", "TARGET_PATH", "TARGET_DATABASE"]


def curate(df: DataFrame) -> DataFrame:
    """Type, validate and deduplicate raw transaction events.

    Firehose delivers at-least-once, so the same transaction_id can arrive
    twice. We keep the latest event per transaction_id.
    """
    typed = (
        df.select(
            F.col("transaction_id").cast("string"),
            F.col("account_id").cast("string"),
            F.col("amount").cast("decimal(18,2)"),
            F.upper(F.col("currency")).alias("currency"),
            F.col("status").cast("string"),
            F.to_timestamp("event_time").alias("event_time"),
        )
        .where(F.col("transaction_id").isNotNull())
        .where(F.col("amount").isNotNull())
    )
    latest_first = Window.partitionBy("transaction_id").orderBy(F.col("event_time").desc())
    return (
        typed.withColumn("_rn", F.row_number().over(latest_first))
        .where(F.col("_rn") == 1)
        .drop("_rn")
        .withColumn("event_date", F.to_date("event_time"))
    )


def main() -> None:
    args = getResolvedOptions(sys.argv, ARGS)
    glue_context = GlueContext(SparkContext.getOrCreate())
    job = Job(glue_context)
    job.init(args["JOB_NAME"], args)

    raw = glue_context.create_dynamic_frame.from_catalog(
        database=args["SOURCE_DATABASE"],
        table_name=args["SOURCE_TABLE"],
        transformation_ctx="raw_transactions",  # required for job bookmarks
    ).toDF()

    if raw.rdd.isEmpty():
        print("No new partitions since the last bookmark; nothing to do.")
        job.commit()
        return

    curated = curate(raw)

    # Dynamic partition overwrite: only the dates present in this batch are
    # replaced, so re-running a failed batch is idempotent.
    spark = glue_context.spark_session
    spark.conf.set("spark.sql.sources.partitionOverwriteMode", "dynamic")
    (
        curated.write.mode("overwrite")
        .partitionBy("event_date")
        .format("parquet")
        .option("compression", "snappy")
        .option("path", args["TARGET_PATH"])
        .saveAsTable(f"{args['TARGET_DATABASE']}.transactions")
    )
    job.commit()


if __name__ == "__main__":
    main()
