"""Deterministic sample plan documents (`terraform show -json` format).

They let us exercise the policy engine without AWS credentials. The compliant
plan mirrors what modules/data_lake, kms, warehouse and streaming produce; the
non-compliant plan contains one violation per rule family.
"""

from __future__ import annotations

import json
import random
from typing import Any

TAGS = {
    "Project": "fernwood",
    "Environment": "dev",
    "Owner": "data-platform-team",
    "CostCenter": "CC-1042",
    "DataClassification": "confidential",
    "ManagedBy": "terraform",
    "Repository": "github.com/ravi-2409/terraform-data-infrastructure",
}
ACCOUNT = "111111111111"
KEY_ARN = f"arn:aws:kms:eu-west-1:{ACCOUNT}:key/0f0e0d0c-0b0a-0908-0706-050403020100"


def change(
    rtype: str,
    after: dict[str, Any],
    *,
    module: str | None = "module.data_lake",
    name: str = "this",
    index: Any = None,
    actions: tuple[str, ...] = ("create",),
) -> dict[str, Any]:
    """Build one entry of plan['resource_changes']."""
    addr = f"{rtype}.{name}"
    if index is not None:
        addr += f'["{index}"]' if isinstance(index, str) else f"[{index}]"
    if module:
        addr = f"{module}.{addr}"
    rc: dict[str, Any] = {
        "address": addr,
        "mode": "managed",
        "type": rtype,
        "name": name,
        "provider_name": "registry.terraform.io/hashicorp/aws",
        "change": {"actions": list(actions), "before": None, "after": after},
    }
    if module:
        rc["module_address"] = module
    if index is not None:
        rc["index"] = index
    return rc


def _bucket_set(zone: str, tags: dict[str, str]) -> list[dict[str, Any]]:
    return [
        change(
            "aws_s3_bucket",
            {"bucket": f"fernwood-dev-{ACCOUNT}-{zone}", "force_destroy": False, "tags_all": tags},
            index=zone,
        ),
        change(
            "aws_s3_bucket_public_access_block",
            {
                "block_public_acls": True,
                "block_public_policy": True,
                "ignore_public_acls": True,
                "restrict_public_buckets": True,
            },
            index=zone,
        ),
        change(
            "aws_s3_bucket_versioning",
            {"versioning_configuration": [{"status": "Enabled", "mfa_delete": None}]},
            index=zone,
        ),
        change(
            "aws_s3_bucket_server_side_encryption_configuration",
            {
                "rule": [
                    {
                        "apply_server_side_encryption_by_default": [
                            {"sse_algorithm": "aws:kms", "kms_master_key_id": KEY_ARN}
                        ],
                        "bucket_key_enabled": True,
                    }
                ]
            },
            index=zone,
        ),
        change("aws_s3_bucket_policy", {"policy": None}, index=zone),
    ]


def _policy_doc(statements: list[dict[str, Any]]) -> str:
    return json.dumps({"Version": "2012-10-17", "Statement": statements}, sort_keys=True)


def compliant_plan(seed: int = 42) -> dict[str, Any]:
    """A plan that passes every rule (zones shuffled deterministically)."""
    rng = random.Random(seed)
    zones = ["raw", "curated", "analytics", "artifacts"]
    rng.shuffle(zones)
    changes: list[dict[str, Any]] = []
    for zone in zones:
        changes.extend(_bucket_set(zone, TAGS))
    changes += [
        change(
            "aws_kms_key",
            {"enable_key_rotation": True, "deletion_window_in_days": 30, "tags_all": TAGS},
            module="module.kms",
        ),
        change(
            "aws_iam_policy",
            {
                "policy": _policy_doc(
                    [
                        {
                            "Effect": "Allow",
                            "Action": ["s3:GetObject"],
                            "Resource": "arn:aws:s3:::fernwood-dev-raw/*",
                        }
                    ]
                ),
                "tags_all": TAGS,
            },
            module="module.iam",
            name="glue",
        ),
        change(
            "aws_redshiftserverless_namespace",
            {"manage_admin_password": True, "admin_user_password": None, "tags_all": TAGS},
            module="module.warehouse",
        ),
        change(
            "aws_redshiftserverless_workgroup",
            {"publicly_accessible": False, "tags_all": TAGS},
            module="module.warehouse",
        ),
        change(
            "aws_kinesis_firehose_delivery_stream",
            {"server_side_encryption": [{"enabled": True}], "tags_all": TAGS},
            module="module.streaming",
            name="transactions",
        ),
        change(
            "aws_cloudwatch_log_group",
            {"retention_in_days": 30, "kms_key_id": KEY_ARN, "tags_all": TAGS},
            module="module.streaming",
            name="firehose",
        ),
        # Deleted resources are ignored by every rule.
        change("aws_s3_bucket", {"bucket": "old"}, name="legacy", actions=("delete",)),
    ]
    return {"format_version": "1.2", "terraform_version": "1.9.8", "resource_changes": changes}


def noncompliant_plan() -> dict[str, Any]:
    """A plan with exactly one violation of each kind (see EXPECTED_DENY_RULES)."""
    bad_tags = {k: v for k, v in TAGS.items() if k not in ("Owner", "CostCenter")}
    bucket = _bucket_set("raw", TAGS)
    bucket = [rc for rc in bucket if rc["type"] != "aws_s3_bucket_policy"]  # S3-001
    bucket[3]["change"]["after"]["rule"][0]["apply_server_side_encryption_by_default"][0][
        "sse_algorithm"
    ] = "AES256"  # S3-002
    bucket[1]["change"]["after"]["block_public_policy"] = False  # S3-003
    changes = [
        *bucket,
        change("aws_sns_topic", {"tags_all": bad_tags}, module="module.monitoring"),  # TAG-001
        change(
            "aws_iam_policy",
            {
                "policy": _policy_doc([{"Effect": "Allow", "Action": "*", "Resource": "*"}]),
                "tags_all": TAGS,
            },
            module="module.iam",
            name="admin",
        ),  # IAM-001
        change("aws_kms_key", {"enable_key_rotation": False, "tags_all": TAGS}),  # SEC-001
        change(
            "aws_redshiftserverless_namespace",
            {"admin_user_password": "changeme", "tags_all": TAGS},
            module="module.warehouse",
        ),  # SEC-003
        change(
            "aws_vpc_security_group_ingress_rule",
            {"cidr_ipv4": "0.0.0.0/0", "tags_all": TAGS},
            module="module.warehouse",
            name="sql_clients",
        ),  # SEC-005
    ]
    return {"format_version": "1.2", "terraform_version": "1.9.8", "resource_changes": changes}


EXPECTED_DENY_RULES = (
    "S3-001",
    "S3-002",
    "S3-003",
    "TAG-001",
    "IAM-001",
    "SEC-001",
    "SEC-003",
    "SEC-005",
)
