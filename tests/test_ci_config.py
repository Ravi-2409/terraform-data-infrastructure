"""CI/CD, pre-commit, Checkov and Rego files are wired the way the docs claim."""

from __future__ import annotations

import re

import yaml

from helpers import REPO_ROOT


def load(path: str) -> dict:
    return yaml.safe_load((REPO_ROOT / path).read_text())


def triggers(workflow: dict) -> dict:
    # PyYAML (YAML 1.1) parses the key `on` as the boolean True.
    return workflow.get("on") or workflow.get(True)


def test_terraform_workflow_shape() -> None:
    wf = load(".github/workflows/terraform.yml")
    assert {"pull_request", "push"} <= set(triggers(wf))
    jobs = wf["jobs"]
    assert {"static", "plan", "apply-dev", "apply-prod"} <= set(jobs)

    static_steps = " ".join(
        str(s.get("run", "")) + str(s.get("uses", "")) for s in jobs["static"]["steps"]
    )
    for needle in (
        "terraform fmt -check",
        "validate",
        'terraform -chdir="$d" test',
        "tflint",
        "checkov",
        "conftest verify",
    ):
        assert needle in static_steps, needle


def test_plan_job_uses_oidc_and_comments() -> None:
    plan = load(".github/workflows/terraform.yml")["jobs"]["plan"]
    assert plan["permissions"]["id-token"] == "write"
    assert plan["permissions"]["pull-requests"] == "write"
    assert "pull_request" in plan["if"]
    uses = [s.get("uses", "") for s in plan["steps"]]
    assert any(u.startswith("aws-actions/configure-aws-credentials") for u in uses)
    assert any(u.startswith("actions/github-script") for u in uses)
    runs = " ".join(s.get("run", "") for s in plan["steps"])
    assert "-out=tfplan" in runs and "show -json" in runs and "conftest test" in runs
    assert {m["environment"] for m in plan["strategy"]["matrix"]["include"]} == {"dev", "prod"}


def test_apply_is_gated() -> None:
    jobs = load(".github/workflows/terraform.yml")["jobs"]
    for env in ("dev", "prod"):
        job = jobs[f"apply-{env}"]
        assert job["environment"] == env
        assert "refs/heads/main" in job["if"]
        assert job["concurrency"]["cancel-in-progress"] is False
        runs = " ".join(s.get("run", "") for s in job["steps"])
        assert "apply -input=false" in runs and "tfplan" in runs
    assert jobs["apply-prod"]["needs"] == "apply-dev"


def test_no_static_aws_keys_in_workflows() -> None:
    for wf in (REPO_ROOT / ".github/workflows").glob("*.yml"):
        text = wf.read_text()
        assert "AWS_SECRET_ACCESS_KEY" not in text
        assert "aws-secret-access-key" not in text


def test_python_ci_runs_tests() -> None:
    steps = load(".github/workflows/ci.yml")["jobs"]["python"]["steps"]
    runs = " ".join(s.get("run", "") for s in steps)
    assert "pytest" in runs and "ruff check" in runs and "tfguard check" in runs


def test_pre_commit_hooks() -> None:
    cfg = load(".pre-commit-config.yaml")
    hook_ids = {h["id"] for repo in cfg["repos"] for h in repo["hooks"]}
    assert {
        "terraform_fmt",
        "terraform_validate",
        "terraform_tflint",
        "terraform_checkov",
    } <= hook_ids
    assert "detect-private-key" in hook_ids


def test_every_checkov_skip_is_justified() -> None:
    lines = (REPO_ROOT / ".checkov.yaml").read_text().splitlines()
    for i, line in enumerate(lines):
        if re.match(r"\s+- CKV", line):
            assert lines[i - 1].strip().startswith("#"), f"skip without reason: {line.strip()}"
    assert load(".checkov.yaml")["framework"] == ["terraform"]


def test_rego_files_are_conftest_compatible() -> None:
    rego = list((REPO_ROOT / "policy" / "opa").glob("*.rego"))
    assert len(rego) >= 5
    for path in rego:
        text = path.read_text()
        assert re.search(r"^package main$", text, re.M), path
        assert "import rego.v1" in text, path
    tests = (REPO_ROOT / "policy/opa/policy_test.rego").read_text()
    assert len(re.findall(r"^test_\w+ if \{", tests, re.M)) >= 8
