"""Shared paths for the test-suite."""

from __future__ import annotations

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
TERRAFORM_ROOT = REPO_ROOT / "terraform"
MODULES_ROOT = TERRAFORM_ROOT / "modules"
ENVIRONMENTS_ROOT = TERRAFORM_ROOT / "environments"
ENVIRONMENTS = ("dev", "prod")
MODULE_NAMES = (
    "data_lake",
    "glue_catalog",
    "iam",
    "kms",
    "monitoring",
    "networking",
    "orchestration",
    "streaming",
    "warehouse",
)
