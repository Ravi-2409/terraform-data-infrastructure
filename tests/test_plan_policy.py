"""Plan-level policies (Python mirror of policy/opa)."""

from __future__ import annotations

import copy
import json
import re
import subprocess
import sys

from helpers import REPO_ROOT
from tfguard.cli import main as cli_main
from tfguard.plan_policy import evaluate
from tfguard.sample_plans import (
    EXPECTED_DENY_RULES,
    TAGS,
    change,
    compliant_plan,
    noncompliant_plan,
)


def rule_ids(messages: list[str]) -> set[str]:
    return {m.split()[0] for m in messages}


def test_compliant_plan_passes() -> None:
    result = evaluate(compliant_plan())
    assert result.passed, result.deny
    assert result.warn == []


def test_noncompliant_plan_hits_every_expected_rule() -> None:
    result = evaluate(noncompliant_plan())
    assert rule_ids(result.deny) == set(EXPECTED_DENY_RULES)


def test_sample_plans_are_deterministic() -> None:
    assert compliant_plan(7) == compliant_plan(7)
    assert json.dumps(noncompliant_plan()) == json.dumps(noncompliant_plan())


def test_deleted_resources_are_ignored() -> None:
    plan = {"resource_changes": [change("aws_s3_bucket", {"bucket": "x"}, actions=("delete",))]}
    assert evaluate(plan).passed


def test_companions_are_matched_per_instance() -> None:
    """A policy for bucket 'raw' does not satisfy bucket 'curated'."""
    plan = compliant_plan()
    plan["resource_changes"] = [
        rc
        for rc in plan["resource_changes"]
        if not (rc["type"] == "aws_s3_bucket_policy" and rc.get("index") == "curated")
    ]
    result = evaluate(plan)
    assert result.deny == [
        'S3-001 module.data_lake.aws_s3_bucket.this["curated"]: bucket has no aws_s3_bucket_policy'
    ]


def test_unknown_values_do_not_crash() -> None:
    """At plan time many attributes are unknown (absent from `after`)."""
    plan = {
        "resource_changes": [
            change("aws_iam_policy", {"tags_all": TAGS}),  # policy unknown
            change("aws_s3_bucket_versioning", {}),  # nested block unknown
            change("aws_sns_topic", {}),  # tags unknown
        ]
    }
    assert evaluate(plan).passed


def test_suspended_versioning_is_a_warning_not_a_failure() -> None:
    plan = copy.deepcopy(compliant_plan())
    for rc in plan["resource_changes"]:
        if rc["type"] == "aws_s3_bucket_versioning":
            rc["change"]["after"]["versioning_configuration"][0]["status"] = "Suspended"
    result = evaluate(plan)
    assert result.passed
    assert len(result.warn) == 4


def test_prod_bucket_with_force_destroy_is_denied() -> None:
    plan = compliant_plan()
    for rc in plan["resource_changes"]:
        if rc["type"] == "aws_s3_bucket" and rc["name"] == "this":
            rc["change"]["after"]["force_destroy"] = True
            rc["change"]["after"]["tags_all"] = {**TAGS, "Environment": "prod"}
    assert "S3-005" in rule_ids(evaluate(plan).deny)


def test_rule_ids_match_the_rego_policies() -> None:
    """The Python mirror and the Rego source of truth define the same rules."""
    pattern = re.compile(r"\b(S3|TAG|IAM|SEC)-\d{3}\b")
    rego = set()
    for path in (REPO_ROOT / "policy" / "opa").glob("*.rego"):
        if not path.name.endswith("_test.rego"):
            rego |= {m.group(0) for m in pattern.finditer(path.read_text())}
    python = {
        m.group(0) for m in pattern.finditer((REPO_ROOT / "src/tfguard/plan_policy.py").read_text())
    }
    assert rego == python
    assert len(rego) >= 15


def test_cli_and_generator_script(tmp_path) -> None:
    out = tmp_path / "plans"
    subprocess.run(
        [sys.executable, str(REPO_ROOT / "scripts/generate_sample_plans.py"), "--out", str(out)],
        check=True,
        capture_output=True,
    )
    assert cli_main(["plan-policy", str(out / "plan_compliant.json")]) == 0
    assert cli_main(["plan-policy", str(out / "plan_noncompliant.json")]) == 1
    assert cli_main(["check", str(REPO_ROOT / "terraform")]) == 0
