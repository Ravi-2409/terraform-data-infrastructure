"""Python mirror of the Conftest policies in policy/opa/*.rego.

The Rego files are the source of truth in CI (`conftest test plan.json`).
This module implements the same rules so that:
  * the rules are unit-tested with pytest where OPA is not installed, and
  * `python -m tfguard plan-policy plan.json` works on any laptop.
Rule IDs match the Rego messages (S3-00x, TAG-00x, IAM-00x, SEC-00x).
"""

from __future__ import annotations

import json
from collections.abc import Iterable
from dataclasses import dataclass, field
from typing import Any

REQUIRED_TAGS = frozenset(
    {"Project", "Environment", "Owner", "CostCenter", "DataClassification", "ManagedBy"}
)
ALLOWED_ENVIRONMENTS = frozenset({"dev", "prod"})
S3_COMPANIONS = (
    "aws_s3_bucket_public_access_block",
    "aws_s3_bucket_server_side_encryption_configuration",
    "aws_s3_bucket_versioning",
    "aws_s3_bucket_policy",
)
PUBLIC_ACCESS_FLAGS = (
    "block_public_acls",
    "block_public_policy",
    "ignore_public_acls",
    "restrict_public_buckets",
)
BROAD_ACTIONS = frozenset({"iam:*", "kms:*", "s3:*"})


@dataclass
class PolicyResult:
    deny: list[str] = field(default_factory=list)
    warn: list[str] = field(default_factory=list)

    @property
    def passed(self) -> bool:
        return not self.deny


def _as_list(value: Any) -> list[Any]:
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def managed_resources(plan: dict[str, Any]) -> list[dict[str, Any]]:
    """Managed resources that still exist after the apply."""
    return [
        rc
        for rc in plan.get("resource_changes", [])
        if rc.get("mode") == "managed" and rc.get("change", {}).get("actions") != ["delete"]
    ]


def instance_key(rc: dict[str, Any]) -> tuple[str, str, Any]:
    return (rc.get("module_address", ""), rc["name"], rc.get("index"))


def _after(rc: dict[str, Any]) -> dict[str, Any]:
    return rc.get("change", {}).get("after") or {}


def _policy_statements(rc: dict[str, Any], attr: str) -> list[dict[str, Any]]:
    raw = _after(rc).get(attr)
    if not isinstance(raw, str):
        return []  # unknown at plan time
    try:
        doc = json.loads(raw)
    except json.JSONDecodeError:
        return []
    return [s for s in _as_list(doc.get("Statement")) if isinstance(s, dict)]


def _s3(resources: list[dict[str, Any]], result: PolicyResult) -> None:
    present = {(rc["type"], instance_key(rc)) for rc in resources}
    for rc in resources:
        after = _after(rc)
        if rc["type"] == "aws_s3_bucket":
            for companion in S3_COMPANIONS:
                if (companion, instance_key(rc)) not in present:
                    result.deny.append(f"S3-001 {rc['address']}: bucket has no {companion}")
            tags = after.get("tags_all") or {}
            if after.get("force_destroy") is True and tags.get("Environment") == "prod":
                result.deny.append(f"S3-005 {rc['address']}: force_destroy must be false in prod")
        elif rc["type"] == "aws_s3_bucket_server_side_encryption_configuration":
            for rule in after.get("rule", []):
                for enc in rule.get("apply_server_side_encryption_by_default", []):
                    if enc.get("sse_algorithm") != "aws:kms":
                        result.deny.append(
                            f"S3-002 {rc['address']}: default encryption must be aws:kms, "
                            f"got {enc.get('sse_algorithm')}"
                        )
        elif rc["type"] == "aws_s3_bucket_public_access_block":
            for flag in PUBLIC_ACCESS_FLAGS:
                if after.get(flag) is not True:
                    result.deny.append(f"S3-003 {rc['address']}: {flag} must be true")
        elif rc["type"] == "aws_s3_bucket_versioning":
            for cfg in after.get("versioning_configuration", []):
                if cfg.get("status") != "Enabled":
                    result.warn.append(f"S3-004 {rc['address']}: versioning is {cfg.get('status')}")


def _tags(resources: list[dict[str, Any]], result: PolicyResult) -> None:
    for rc in resources:
        tags = _after(rc).get("tags_all")
        if not isinstance(tags, dict):
            continue  # not taggable, or unknown until apply
        present = {k for k, v in tags.items() if v != ""}
        missing = sorted(REQUIRED_TAGS - present)
        if missing:
            result.deny.append(f"TAG-001 {rc['address']}: missing required tags {missing}")
        env = tags.get("Environment", "")
        if env and env not in ALLOWED_ENVIRONMENTS:
            result.deny.append(f"TAG-002 {rc['address']}: Environment tag {env!r} not allowed")


def _iam(resources: list[dict[str, Any]], result: PolicyResult) -> None:
    for rc in resources:
        if rc["type"] in ("aws_iam_policy", "aws_iam_role_policy"):
            for st in _policy_statements(rc, "policy"):
                if st.get("Effect") != "Allow":
                    continue
                actions = _as_list(st.get("Action"))
                res = _as_list(st.get("Resource"))
                if "*" in actions and "*" in res:
                    result.deny.append(
                        f"IAM-001 {rc['address']}: Allow Action * on Resource * is administrator"
                        " access"
                    )
                for action in actions:
                    if action in BROAD_ACTIONS and "*" in res:
                        result.deny.append(
                            f"IAM-002 {rc['address']}: {action} on Resource * is too broad"
                        )
        elif rc["type"] == "aws_iam_role":
            for st in _policy_statements(rc, "assume_role_policy"):
                principal = st.get("Principal") or {}
                aws = _as_list(principal.get("AWS")) if isinstance(principal, dict) else []
                if st.get("Effect") == "Allow" and "*" in aws and not st.get("Condition"):
                    result.deny.append(
                        f"IAM-003 {rc['address']}: trust policy lets any AWS principal assume"
                        " the role"
                    )
        elif rc["type"] == "aws_iam_user":
            result.deny.append(f"IAM-004 {rc['address']}: IAM users are not allowed; use roles")


def _security(resources: list[dict[str, Any]], result: PolicyResult) -> None:
    for rc in resources:
        after, addr, rtype = _after(rc), rc["address"], rc["type"]
        if rtype == "aws_kms_key" and after.get("enable_key_rotation") is not True:
            result.deny.append(f"SEC-001 {addr}: KMS key rotation must be enabled")
        elif rtype == "aws_redshiftserverless_workgroup" and after.get("publicly_accessible"):
            result.deny.append(f"SEC-002 {addr}: Redshift workgroup must not be public")
        elif rtype == "aws_redshiftserverless_namespace" and after.get("admin_user_password"):
            result.deny.append(f"SEC-003 {addr}: plaintext admin password")
        elif rtype == "aws_kinesis_firehose_delivery_stream":
            for sse in after.get("server_side_encryption", []):
                if sse.get("enabled") is not True:
                    result.deny.append(f"SEC-004 {addr}: Firehose SSE must be enabled")
        elif (
            rtype == "aws_vpc_security_group_ingress_rule" and after.get("cidr_ipv4") == "0.0.0.0/0"
        ):
            result.deny.append(f"SEC-005 {addr}: ingress from the whole internet")
        elif rtype == "aws_cloudwatch_log_group" and not after.get("retention_in_days"):
            result.warn.append(f"SEC-006 {addr}: log group never expires")
        elif (
            rtype == "aws_mwaa_environment" and after.get("webserver_access_mode") == "PUBLIC_ONLY"
        ):
            result.warn.append(f"SEC-007 {addr}: Airflow UI is reachable from the internet")


RULE_SETS = (_s3, _tags, _iam, _security)


def evaluate(plan: dict[str, Any], rule_sets: Iterable = RULE_SETS) -> PolicyResult:
    """Evaluate every rule against a `terraform show -json` plan document."""
    resources = managed_resources(plan)
    result = PolicyResult()
    for rules in rule_sets:
        rules(resources, result)
    result.deny = sorted(set(result.deny))
    result.warn = sorted(set(result.warn))
    return result
