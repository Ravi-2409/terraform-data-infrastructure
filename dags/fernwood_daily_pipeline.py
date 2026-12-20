"""Daily pipeline DAG deployed to MWAA by terraform/modules/orchestration.

    crawl raw zone -> curate transactions (Glue Spark) -> (downstream marts)

The DAG only orchestrates: compute runs in Glue. Resource names follow the
Terraform naming convention <project>-<environment>-<key>; the environment is
read from an Airflow Variable so the same file works in dev and prod.
It needs the apache-airflow-providers-amazon package, which MWAA preinstalls.
"""

from __future__ import annotations

from datetime import datetime, timedelta

from airflow import DAG
from airflow.models import Variable
from airflow.providers.amazon.aws.operators.glue import GlueJobOperator
from airflow.providers.amazon.aws.operators.glue_crawler import GlueCrawlerOperator

ENV = Variable.get("platform_environment", default_var="dev")
PREFIX = f"fernwood-{ENV}"

default_args = {
    "owner": "data-platform-team",
    "retries": 2,
    "retry_delay": timedelta(minutes=5),
}

with DAG(
    dag_id="fernwood_daily_pipeline",
    start_date=datetime(2026, 1, 1),
    schedule="0 2 * * *",  # 02:00 UTC
    catchup=False,
    max_active_runs=1,
    default_args=default_args,
    tags=["platform", "glue"],
) as dag:
    crawl_raw = GlueCrawlerOperator(
        task_id="crawl_raw_transactions",
        config={"Name": f"{PREFIX}-raw-transactions"},
        wait_for_completion=True,
    )

    curate = GlueJobOperator(
        task_id="curate_transactions",
        job_name=f"{PREFIX}-curate-transactions",
        wait_for_completion=True,
        verbose=False,
    )

    crawl_raw >> curate
