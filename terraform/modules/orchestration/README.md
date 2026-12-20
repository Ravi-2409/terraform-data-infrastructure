# Module: orchestration

Amazon MWAA behind the `enabled` feature flag (`count`/empty `for_each` everywhere).
Uploads every DAG from a local folder with `fileset()` + `for_each`, creates a
least-privilege execution role (Glue jobs/crawlers it may start are passed in), a
security group with the self-referencing rule MWAA needs, and the environment with
all five log types enabled.
