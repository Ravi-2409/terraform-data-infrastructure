"""The real repository must satisfy every convention.

These tests are deliberately explicit (they re-check the most important rules
directly) so a reader can see each guarantee spelled out, and so a bug in
tfguard cannot silently hide a missing guard rail.
"""

from __future__ import annotations

import re

import pytest

from helpers import (
    ENVIRONMENTS,
    ENVIRONMENTS_ROOT,
    MODULE_NAMES,
    MODULES_ROOT,
    REPO_ROOT,
    TERRAFORM_ROOT,
)
from tfguard.checks import REQUIRED_TAG_KEYS, run_checks
from tfguard.hcl import blocks, find_hcl_files, parse_file
from tfguard.model import discover_modules, load_module

ALL_MODULES = discover_modules(TERRAFORM_ROOT)


def test_tfguard_reports_no_findings() -> None:
    findings = run_checks(TERRAFORM_ROOT, REPO_ROOT)
    assert findings == [], "\n".join(map(str, findings))


@pytest.mark.parametrize("name", MODULE_NAMES)
def test_module_has_standard_layout(name: str) -> None:
    for f in ("main.tf", "variables.tf", "outputs.tf", "versions.tf", "README.md"):
        assert (MODULES_ROOT / name / f).is_file(), f"{name}/{f} missing"


def test_every_s3_bucket_is_private_and_kms_encrypted() -> None:
    buckets = 0
    for mod in ALL_MODULES:
        for bucket in mod.resources_of_type("aws_s3_bucket"):
            buckets += 1
            pab = mod.resources[f"aws_s3_bucket_public_access_block.{bucket.name}"]
            assert all(
                pab.body[k] is True
                for k in (
                    "block_public_acls",
                    "block_public_policy",
                    "ignore_public_acls",
                    "restrict_public_buckets",
                )
            )
            sse = mod.resources[f"aws_s3_bucket_server_side_encryption_configuration.{bucket.name}"]
            rule = blocks(sse.body["rule"])[0]
            default = blocks(rule["apply_server_side_encryption_by_default"])[0]
            assert default["sse_algorithm"] == "aws:kms"
            assert default["kms_master_key_id"], "SSE-KMS must name the CMK"
            assert rule["bucket_key_enabled"] is True
            assert f"aws_s3_bucket_versioning.{bucket.name}" in mod.resources
            assert f"aws_s3_bucket_policy.{bucket.name}" in mod.resources
    assert buckets >= 2  # data_lake + bootstrap state bucket


@pytest.mark.parametrize("mod", ALL_MODULES, ids=lambda m: m.path.name)
def test_providers_are_pinned(mod) -> None:
    aws = mod.required_providers()["aws"]
    assert aws["source"] == "hashicorp/aws"
    if mod.is_root:
        assert re.fullmatch(r"~> 5\.\d+", aws["version"]), aws["version"]
    else:
        assert "< 6.0.0" in aws["version"]
    assert ">= 1.7.0" in mod.required_version()


@pytest.mark.parametrize("env", ENVIRONMENTS)
def test_environment_backend_and_tags(env: str) -> None:
    mod = load_module(ENVIRONMENTS_ROOT / env)
    backend = [b for tb in mod.terraform_blocks for b in blocks(tb.get("backend"))]
    assert backend and "s3" in backend[0]
    cfg = parse_file(ENVIRONMENTS_ROOT / env / "backend.hcl")
    for key in ("bucket", "key", "region", "dynamodb_table", "encrypt", "kms_key_id"):
        assert key in cfg, f"backend.hcl misses {key}"
    assert cfg["encrypt"] is True
    assert cfg["key"] == f"data-platform/{env}/terraform.tfstate"
    provider = dict(mod.providers)["aws"]
    assert blocks(provider["default_tags"])
    assert provider["allowed_account_ids"] == ["${var.account_id}"]
    for tag in REQUIRED_TAG_KEYS:
        assert tag in mod.locals["common_tags"]


def test_dev_and_prod_have_identical_code() -> None:
    """Directory-per-environment duplicates wiring; this test stops it drifting.
    Environments may differ only in backend.hcl and <env>.tfvars."""
    dev, prod = ENVIRONMENTS_ROOT / "dev", ENVIRONMENTS_ROOT / "prod"
    dev_tf = sorted(p.name for p in dev.glob("*.tf"))
    assert dev_tf == sorted(p.name for p in prod.glob("*.tf"))
    for name in dev_tf:
        assert (dev / name).read_text() == (prod / name).read_text(), f"{name} differs"


def test_environments_differ_where_it_matters() -> None:
    dev = parse_file(ENVIRONMENTS_ROOT / "dev" / "dev.tfvars")
    prod = parse_file(ENVIRONMENTS_ROOT / "prod" / "prod.tfvars")
    assert dev["account_id"] != prod["account_id"], "one AWS account per environment"
    assert dev["vpc_cidr"] != prod["vpc_cidr"], "non-overlapping CIDRs"
    assert prod["enable_nat_gateway"] is True and prod["single_nat_gateway"] is False
    assert prod["kms_deletion_window_days"] == 30
    assert prod["redshift_usage_limit_breach_action"] != "deactivate"


def test_module_tests_use_mock_providers() -> None:
    tested = sorted(p.parent.parent.name for p in MODULES_ROOT.glob("*/tests/*.tftest.hcl"))
    assert len(tested) >= 2
    for test in MODULES_ROOT.glob("*/tests/*.tftest.hcl"):
        doc = parse_file(test)
        assert blocks(doc["mock_provider"]), test
        assert len(blocks(doc["run"])) >= 1


def test_meta_argument_examples_exist() -> None:
    """The repo is a teaching aid: make sure each language feature is demonstrated."""
    text = "\n".join(p.read_text() for p in TERRAFORM_ROOT.rglob("*.tf"))
    for needle in (
        "for_each",
        "count",
        'dynamic "',
        "depends_on",
        "create_before_destroy",
        "prevent_destroy",
        "precondition",
        "moved {",
        "import {",
        'check "',
        "validation {",
        "optional(",
        "one(",
        "fileset(",
        "cidrsubnet(",
    ):
        assert needle in text, f"no example of {needle}"
    validations = sum(
        len(blocks(b.get("validation"))) for m in ALL_MODULES for b in m.variables.values()
    )
    assert validations >= 25


def test_files_referenced_by_terraform_exist() -> None:
    main = (ENVIRONMENTS_ROOT / "dev" / "main.tf").read_text()
    assert "glue/jobs/curate_transactions.py" in main
    assert (REPO_ROOT / "glue/jobs/curate_transactions.py").is_file()
    assert '"${local.repo_root}/dags"' in main
    assert list((REPO_ROOT / "dags").glob("*.py"))


def test_no_credentials_in_repo() -> None:
    access_key = re.compile(r"AKIA[0-9A-Z]{16}")
    private_key_marker = "BEGIN RSA " + "PRIVATE KEY"  # split so this file does not match
    for path in REPO_ROOT.rglob("*"):
        if path.is_file() and ".git" not in path.parts and path.suffix != ".pyc":
            text = path.read_text(encoding="utf-8", errors="ignore")
            assert not access_key.search(text), f"AWS access key pattern in {path}"
            assert private_key_marker not in text


def test_only_placeholder_account_ids() -> None:
    accounts = set()
    for path in find_hcl_files(TERRAFORM_ROOT):
        text = path.read_text()
        accounts.update(re.findall(r":(\d{12}):", text))  # inside ARNs
        accounts.update(re.findall(r"account_id\s*=\s*\"(\d{12})\"", text))
        accounts.update(re.findall(r"-(\d{12})-", text))  # inside bucket names
    assert accounts <= {"111111111111", "222222222222", "123456789012"}, accounts
