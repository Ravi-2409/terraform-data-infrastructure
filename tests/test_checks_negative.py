"""Each check must actually fire: build tiny broken modules in tmp_path."""

from __future__ import annotations

import textwrap
from pathlib import Path

from tfguard.checks import check_module_tests, check_tfvars, run_checks
from tfguard.model import load_module

VERSIONS = """
terraform {
  required_version = ">= 1.7.0, < 2.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40.0, < 6.0.0"
    }
  }
}
"""

GOOD_BUCKET = """
resource "aws_s3_bucket" "b" {
  bucket = "x"
}

resource "aws_s3_bucket_public_access_block" "b" {
  bucket                  = aws_s3_bucket.b.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "b" {
  bucket = aws_s3_bucket.b.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "b" {
  bucket = aws_s3_bucket.b.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.key
    }
  }
}

data "aws_iam_policy_document" "b" {
  statement {
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.b.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "b" {
  bucket = aws_s3_bucket.b.id
  policy = data.aws_iam_policy_document.b.json
}
"""

VARIABLES = """
variable "key" {
  description = "KMS key"
  type        = string
}
"""


def make_module(root: Path, name: str, main: str, variables: str = VARIABLES) -> Path:
    load_module.cache_clear()
    path = root / "terraform" / "modules" / name
    path.mkdir(parents=True)
    (path / "main.tf").write_text(textwrap.dedent(main))
    (path / "variables.tf").write_text(textwrap.dedent(variables))
    (path / "outputs.tf").write_text("")
    (path / "versions.tf").write_text(VERSIONS)
    (path / "README.md").write_text("# test\n")
    return path


def rules(tmp_path: Path) -> set[str]:
    return {f.rule for f in run_checks(tmp_path / "terraform", tmp_path) if f.severity == "error"}


def test_good_module_is_clean(tmp_path: Path) -> None:
    make_module(tmp_path, "ok", GOOD_BUCKET)
    assert rules(tmp_path) == set()


def test_missing_public_access_block(tmp_path: Path) -> None:
    main = GOOD_BUCKET.split('resource "aws_s3_bucket_public_access_block"')[0]
    main += GOOD_BUCKET.split("restrict_public_buckets = true\n}")[1]
    make_module(tmp_path, "m", main)
    assert "TFG010" in rules(tmp_path)


def test_public_access_flag_false(tmp_path: Path) -> None:
    make_module(
        tmp_path,
        "m",
        GOOD_BUCKET.replace("block_public_policy     = true", "block_public_policy     = false"),
    )
    assert "TFG011" in rules(tmp_path)


def test_aes256_instead_of_kms(tmp_path: Path) -> None:
    make_module(tmp_path, "m", GOOD_BUCKET.replace('"aws:kms"', '"AES256"'))
    assert "TFG012" in rules(tmp_path)


def test_bucket_policy_without_tls(tmp_path: Path) -> None:
    make_module(tmp_path, "m", GOOD_BUCKET.replace('"aws:SecureTransport"', '"aws:SourceIp"'))
    assert "TFG013" in rules(tmp_path)


def test_plaintext_redshift_password(tmp_path: Path) -> None:
    make_module(
        tmp_path,
        "m",
        """
        resource "aws_redshiftserverless_namespace" "n" {
          namespace_name      = "n"
          admin_username      = "platform_admin"
          admin_user_password = "changeme"
        }
        """,
        variables="",
    )
    assert {"TFG030", "TFG031"} <= rules(tmp_path)


def test_kms_rotation_off_and_unencrypted_logs(tmp_path: Path) -> None:
    make_module(
        tmp_path,
        "m",
        """
        resource "aws_kms_key" "k" {
          enable_key_rotation = false
        }
        resource "aws_cloudwatch_log_group" "l" {
          name = "x"
        }
        """,
        variables="",
    )
    assert {"TFG040", "TFG041"} <= rules(tmp_path)


def test_iam_anti_patterns(tmp_path: Path) -> None:
    make_module(
        tmp_path,
        "m",
        """
        data "aws_iam_policy_document" "admin" {
          statement {
            actions   = ["*"]
            resources = ["*"]
          }
        }
        resource "aws_iam_role" "r" {
          name               = "r"
          assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [] })
        }
        resource "aws_iam_role_policy" "p" {
          role   = aws_iam_role.r.id
          policy = data.aws_iam_policy_document.admin.json
        }
        """,
        variables="",
    )
    assert {"TFG050", "TFG051", "TFG052"} <= rules(tmp_path)


def test_undeclared_references(tmp_path: Path) -> None:
    make_module(
        tmp_path,
        "m",
        """
        resource "aws_sns_topic" "t" {
          name              = var.missing
          kms_master_key_id = local.nope
          tags              = { Ref = aws_s3_bucket.ghost.id }
        }
        """,
        variables="",
    )
    messages = [f.message for f in run_checks(tmp_path / "terraform", tmp_path)]
    assert any("var.missing" in m for m in messages)
    assert any("local.nope" in m for m in messages)
    assert any("aws_s3_bucket.ghost" in m for m in messages)


def test_module_call_interface(tmp_path: Path) -> None:
    make_module(tmp_path, "child", GOOD_BUCKET)
    env = tmp_path / "terraform" / "environments" / "dev"
    env.mkdir(parents=True)
    (env / "main.tf").write_text(
        textwrap.dedent(
            """
            module "c" {
              source = "../../modules/child"
              typo   = "x"
            }
            module "remote" {
              source = "git::https://example.com/modules.git"
            }
            """
        )
    )
    (env / "variables.tf").write_text("")
    (env / "outputs.tf").write_text(
        'output "o" {\n  description = "d"\n  value = module.c.not_an_output\n}\n'
    )
    (env / "versions.tf").write_text(VERSIONS.replace(">= 5.40.0, < 6.0.0", "~> 5.70"))
    load_module.cache_clear()
    messages = [f.message for f in run_checks(tmp_path / "terraform", tmp_path)]
    assert any("unknown argument 'typo'" in m for m in messages)
    assert any("required input 'key' missing" in m for m in messages)
    assert any("remote source must be pinned" in m for m in messages)
    assert any("module.c.not_an_output" in m for m in messages)


def test_unpinned_provider_and_old_terraform(tmp_path: Path) -> None:
    path = make_module(tmp_path, "m", GOOD_BUCKET)
    (path / "versions.tf").write_text(
        'terraform {\n  required_version = ">= 1.3.0"\n  required_providers {\n'
        '    aws = {\n      source = "hashicorp/aws"\n      version = ">= 5.0"\n    }\n  }\n}\n'
    )
    load_module.cache_clear()
    assert {"TFG002", "TFG003"} <= rules(tmp_path)


def test_tfvars_must_match_variables(tmp_path: Path) -> None:
    path = make_module(tmp_path, "m", GOOD_BUCKET)
    (path / "x.tfvars").write_text('not_declared = 1\ndb_password = "hunter2"\n')
    from tfguard.checks import Context

    found = {f.message for f in check_tfvars(path, Context(tmp_path))}
    assert "'not_declared' is not a declared variable" in found
    assert "required variable 'key' not set" in found
    assert "secret 'db_password' in tfvars" in found


def test_tftest_must_mock_and_reference_real_resources(tmp_path: Path) -> None:
    path = make_module(tmp_path, "m", GOOD_BUCKET)
    (path / "tests").mkdir()
    (path / "tests" / "t.tftest.hcl").write_text(
        textwrap.dedent(
            """
            run "r" {
              command = plan
              variables {
                key = "k"
              }
              assert {
                condition     = aws_s3_bucket.nope.bucket == "x"
                error_message = "e"
              }
            }
            """
        )
    )
    from tfguard.checks import Context

    found = {f.message for f in check_module_tests(path, Context(tmp_path))}
    assert "no mock_provider block" in found
    assert "run r: aws_s3_bucket.nope unknown" in found
