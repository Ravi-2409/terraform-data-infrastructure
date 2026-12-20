"""Every HCL file in the repo must parse (our substitute for `terraform fmt -check`
+ the syntax part of `terraform validate` when the CLI is not available)."""

from __future__ import annotations

import pytest

from helpers import REPO_ROOT, TERRAFORM_ROOT
from tfguard.fmtcheck import check_text
from tfguard.hcl import find_hcl_files, parse_file

ALL_HCL = [*find_hcl_files(TERRAFORM_ROOT), REPO_ROOT / ".tflint.hcl"]


def test_repo_has_a_realistic_amount_of_terraform() -> None:
    tf_files = [p for p in ALL_HCL if p.suffix == ".tf"]
    assert len(tf_files) >= 45
    assert any(p.name.endswith(".tftest.hcl") for p in ALL_HCL)
    assert any(p.suffix == ".tfvars" for p in ALL_HCL)


@pytest.mark.parametrize("path", ALL_HCL, ids=lambda p: str(p.relative_to(REPO_ROOT)))
def test_file_parses(path) -> None:
    doc = parse_file(path)
    assert isinstance(doc, dict)
    assert doc, f"{path} parsed to an empty document"


@pytest.mark.parametrize("path", ALL_HCL, ids=lambda p: str(p.relative_to(REPO_ROOT)))
def test_basic_formatting(path) -> None:
    """Mimics the parts of `terraform fmt` we can check without the CLI."""
    text = path.read_text(encoding="utf-8")
    assert "\t" not in text, "use two spaces, never tabs"
    assert text.endswith("\n"), "file must end with a newline"
    assert not any(line != line.rstrip() for line in text.splitlines()), "trailing whitespace"


@pytest.mark.parametrize("path", ALL_HCL, ids=lambda p: str(p.relative_to(REPO_ROOT)))
def test_terraform_fmt_layout(path) -> None:
    """Indentation, '=' alignment and comment alignment as hclwrite does them."""
    problems = check_text(path.read_text(encoding="utf-8"))
    assert problems == [], "\n".join(problems)
