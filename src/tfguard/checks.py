"""Static convention checks for the Terraform code in this repository.

Each check is a function `(module, ctx) -> list[Finding]`. They work on parsed
HCL only, so they run anywhere Python runs (laptop, CI, pre-commit) without
the Terraform CLI, provider downloads or cloud credentials.

What they cannot do: evaluate expressions, read provider schemas or call AWS.
That is what `terraform validate`, `terraform test`, TFLint, Checkov and
Conftest-on-a-real-plan are for (see docs/06 and docs/07).
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from tfguard.hcl import blocks, is_expression, is_literal_string, iter_strings, parse_file
from tfguard.model import META_ARGUMENTS, Module, Resource, load_module

REQUIRED_MODULE_FILES = ("main.tf", "variables.tf", "outputs.tf", "versions.tf")
REQUIRED_TAG_KEYS = (
    "Project",
    "Environment",
    "Owner",
    "CostCenter",
    "DataClassification",
    "ManagedBy",
)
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
SECRET_KEY_RE = re.compile(r"(^|_)(password|secret_key|access_key|token)$", re.IGNORECASE)
MIN_TERRAFORM = (1, 7)

# Reference patterns inside expressions.
VAR_RE = re.compile(r"(?<![\w.])var\.([A-Za-z_][\w-]*)")
LOCAL_RE = re.compile(r"(?<![\w.])local\.([A-Za-z_][\w-]*)")
MODULE_OUT_RE = re.compile(r"(?<![\w.])module\.([A-Za-z_][\w-]*)\.([A-Za-z_][\w-]*)")
RESOURCE_RE = re.compile(r"(?<![\w.])(aws_[a-z0-9_]+)\.([A-Za-z_][\w-]*)")
DATA_RE = re.compile(r"(?<![\w.])data\.(aws_[a-z0-9_]+)\.([A-Za-z_][\w-]*)")


@dataclass(frozen=True, order=True)
class Finding:
    """One problem found by a check."""

    severity: str  # "error" | "warning"
    rule: str
    location: str
    message: str

    def __str__(self) -> str:
        return f"[{self.severity.upper():7}] {self.rule} {self.location}: {self.message}"


@dataclass
class Context:
    """Repository-level information shared by all checks."""

    repo_root: Path

    def rel(self, path: Path) -> str:
        try:
            return str(Path(path).resolve().relative_to(self.repo_root.resolve()))
        except ValueError:
            return str(path)


Check = Callable[[Module, Context], list[Finding]]
CHECKS: list[Check] = []


def check(fn: Check) -> Check:
    CHECKS.append(fn)
    return fn


# =============================================================================
# Helpers
# =============================================================================


def is_child_module(mod: Module) -> bool:
    return "modules" in mod.path.parts


def expression_strings(value: Any) -> Iterable[str]:
    """Strings that contain an expression (only those can hold references)."""
    return (s for s in iter_strings(value) if is_expression(s))


def resource_refs(value: Any) -> set[tuple[str, str]]:
    found: set[tuple[str, str]] = set()
    for s in expression_strings(value):
        found.update(RESOURCE_RE.findall(s))
    return found


def ref_target(value: Any) -> str:
    """'${aws_s3_bucket.this}' -> 'aws_s3_bucket.this'."""
    if isinstance(value, str) and value.startswith("${") and value.endswith("}"):
        return value[2:-1].strip()
    return str(value)


def parse_version(constraint: str) -> tuple[int, int] | None:
    m = re.search(r">=\s*(\d+)\.(\d+)", constraint)
    return (int(m.group(1)), int(m.group(2))) if m else None


def child_module(mod: Module, call: dict[str, Any]) -> Module | None:
    source = call.get("source", "")
    if isinstance(source, str) and source.startswith(("./", "../")):
        target = (mod.path / source).resolve()
        if target.is_dir():
            return load_module(target)
    return None


def statements(doc: Resource) -> list[dict[str, Any]]:
    """Static + dynamic statements of an aws_iam_policy_document."""
    out = list(blocks(doc.body.get("statement")))
    for dyn in blocks(doc.body.get("dynamic")):
        for label, body in dyn.items():
            if label == "statement":
                out.extend(blocks(body.get("content")))
    return out


# =============================================================================
# Structure, versions and pinning
# =============================================================================


@check
def module_structure(mod: Module, ctx: Context) -> list[Finding]:
    """TFG001: every module/root has the standard files."""
    missing = [f for f in REQUIRED_MODULE_FILES if not (mod.path / f).exists()]
    if is_child_module(mod) and not (mod.path / "README.md").exists():
        missing.append("README.md")
    return [
        Finding("error", "TFG001", ctx.rel(mod.path), f"missing standard file {name}")
        for name in missing
    ]


@check
def terraform_version(mod: Module, ctx: Context) -> list[Finding]:
    """TFG002: required_version with an upper bound and >= 1.7 (mock_provider)."""
    rv = mod.required_version()
    loc = ctx.rel(mod.path)
    if rv is None:
        return [Finding("error", "TFG002", loc, "terraform.required_version is not set")]
    findings = []
    lower = parse_version(rv)
    if lower is None or lower < MIN_TERRAFORM:
        findings.append(Finding("error", "TFG002", loc, f"required_version '{rv}' must be >= 1.7"))
    if "<" not in rv.replace("<=", "<") and "~>" not in rv:
        findings.append(Finding("error", "TFG002", loc, f"'{rv}' has no upper bound"))
    return findings


@check
def providers_pinned(mod: Module, ctx: Context) -> list[Finding]:
    """TFG003: providers have a source and a bounded version constraint."""
    loc = ctx.rel(mod.path)
    rp = mod.required_providers()
    findings = []
    if not rp:
        findings.append(Finding("error", "TFG003", loc, "no required_providers block"))
    for name, spec in rp.items():
        if not isinstance(spec, dict) or "source" not in spec or "version" not in spec:
            findings.append(Finding("error", "TFG003", loc, f"provider {name}: source+version"))
            continue
        version = spec["version"]
        if mod.is_root and not version.strip().startswith("~>"):
            findings.append(
                Finding("error", "TFG003", loc, f"root module must pin {name} with '~>'")
            )
        if not mod.is_root and "<" not in version and "~>" not in version:
            findings.append(
                Finding("error", "TFG003", loc, f"{name} '{version}' has no major upper bound")
            )
    if is_child_module(mod) and mod.providers:
        findings.append(
            Finding("error", "TFG003", loc, "child modules must not configure providers")
        )
    return findings


@check
def root_backend_and_tags(mod: Module, ctx: Context) -> list[Finding]:
    """TFG004/TFG005: environments use the S3 backend and default_tags."""
    if not mod.is_root:
        return []
    loc = ctx.rel(mod.path)
    findings = []
    if "environments" in mod.path.parts:
        backends = [b for tb in mod.terraform_blocks for b in blocks(tb.get("backend"))]
        if not any("s3" in b for b in backends):
            findings.append(Finding("error", "TFG004", loc, "environment must use backend s3"))
        tags = mod.locals.get("common_tags", {})
        missing = [k for k in REQUIRED_TAG_KEYS if k not in tags]
        if missing:
            findings.append(Finding("error", "TFG005", loc, f"local.common_tags misses {missing}"))
    for name, body in mod.providers:
        if name == "aws":
            if not blocks(body.get("default_tags")):
                findings.append(Finding("error", "TFG005", loc, "aws provider has no default_tags"))
            if "allowed_account_ids" not in body:
                findings.append(
                    Finding("warning", "TFG006", loc, "aws provider has no allowed_account_ids")
                )
    return findings


# =============================================================================
# S3 guard rails
# =============================================================================


def _companion(mod: Module, rtype: str, name: str) -> Resource | None:
    return mod.resources.get(f"{rtype}.{name}")


@check
def s3_guard_rails(mod: Module, ctx: Context) -> list[Finding]:
    """TFG010-TFG014: every bucket has PAB, SSE-KMS, versioning and a TLS policy."""
    findings = []
    for bucket in mod.resources_of_type("aws_s3_bucket"):
        loc = f"{ctx.rel(bucket.file)}:{bucket.address}"
        for ctype in S3_COMPANIONS:
            comp = _companion(mod, ctype, bucket.name)
            if comp is None:
                findings.append(Finding("error", "TFG010", loc, f"no {ctype}.{bucket.name}"))
                continue
            # Same instances: companion iterates the bucket (or the same map).
            if "for_each" in bucket.body:
                fe = ref_target(comp.body.get("for_each"))
                if fe not in (bucket.address, ref_target(bucket.body["for_each"])):
                    findings.append(
                        Finding(
                            "error", "TFG010", loc, f"{ctype} must use for_each = {bucket.address}"
                        )
                    )
        pab = _companion(mod, "aws_s3_bucket_public_access_block", bucket.name)
        if pab is not None:
            for flag in PUBLIC_ACCESS_FLAGS:
                if pab.body.get(flag) is not True:
                    findings.append(Finding("error", "TFG011", loc, f"{flag} must be true"))
        sse = _companion(mod, "aws_s3_bucket_server_side_encryption_configuration", bucket.name)
        if sse is not None:
            defaults = [
                d
                for rule in blocks(sse.body.get("rule"))
                for d in blocks(rule.get("apply_server_side_encryption_by_default"))
            ]
            if not defaults or any(d.get("sse_algorithm") != "aws:kms" for d in defaults):
                findings.append(
                    Finding("error", "TFG012", loc, "default encryption must be aws:kms")
                )
            if any(not d.get("kms_master_key_id") for d in defaults):
                findings.append(Finding("error", "TFG012", loc, "SSE-KMS needs kms_master_key_id"))
        policy = _companion(mod, "aws_s3_bucket_policy", bucket.name)
        if policy is not None and not _policy_enforces_tls(mod, policy):
            findings.append(
                Finding("error", "TFG013", loc, "bucket policy must deny aws:SecureTransport=false")
            )
        versioning = _companion(mod, "aws_s3_bucket_versioning", bucket.name)
        if versioning is not None and not blocks(versioning.body.get("versioning_configuration")):
            findings.append(Finding("error", "TFG014", loc, "versioning_configuration missing"))
    return findings


def _policy_enforces_tls(mod: Module, policy: Resource) -> bool:
    for s in expression_strings(policy.body.get("policy")):
        for dtype, dname in DATA_RE.findall(s):
            doc = mod.data.get(f"{dtype}.{dname}")
            if doc is None or dtype != "aws_iam_policy_document":
                continue
            for st in statements(doc):
                if st.get("effect") != "Deny":
                    continue
                for cond in blocks(st.get("condition")):
                    if cond.get("variable") == "aws:SecureTransport" and cond.get("values") == [
                        "false"
                    ]:
                        return True
    return False


# =============================================================================
# Documentation of the interface
# =============================================================================


@check
def documented_interface(mod: Module, ctx: Context) -> list[Finding]:
    """TFG020/TFG021: variables have description+type, outputs a description."""
    findings = []
    vfile = ctx.rel(mod.path / "variables.tf")
    for name, body in mod.variables.items():
        if not body.get("description"):
            findings.append(Finding("error", "TFG020", vfile, f"variable {name}: no description"))
        if "type" not in body:
            findings.append(Finding("error", "TFG020", vfile, f"variable {name}: no type"))
    ofile = ctx.rel(mod.path / "outputs.tf")
    for name, body in mod.outputs.items():
        if not body.get("description"):
            findings.append(Finding("error", "TFG021", ofile, f"output {name}: no description"))
    return findings


# =============================================================================
# Secrets, encryption, IAM, network
# =============================================================================


def _walk_attributes(value: Any, prefix: str = "") -> Iterable[tuple[str, Any]]:
    if isinstance(value, dict):
        for k, v in value.items():
            yield k, v
            yield from _walk_attributes(v, f"{prefix}{k}.")
    elif isinstance(value, list):
        for v in value:
            yield from _walk_attributes(v, prefix)


@check
def no_hardcoded_secrets(mod: Module, ctx: Context) -> list[Finding]:
    """TFG030: no literal value in an attribute named like a secret."""
    findings = []
    for res in [*mod.resources.values(), *mod.data.values()]:
        for key, value in _walk_attributes(res.body):
            if SECRET_KEY_RE.search(key) and is_literal_string(value) and value:
                findings.append(
                    Finding(
                        "error",
                        "TFG030",
                        f"{ctx.rel(res.file)}:{res.address}",
                        f"literal secret in '{key}'",
                    )
                )
    for name, body in mod.variables.items():
        if SECRET_KEY_RE.search(name) and is_literal_string(body.get("default")):
            findings.append(
                Finding("error", "TFG030", ctx.rel(mod.path), f"variable {name} has a default")
            )
        if SECRET_KEY_RE.search(name) and body.get("sensitive") is not True:
            findings.append(
                Finding("error", "TFG030", ctx.rel(mod.path), f"variable {name} not sensitive")
            )
    return findings


@check
def managed_warehouse_password(mod: Module, ctx: Context) -> list[Finding]:
    """TFG031: Redshift Serverless uses an AWS-managed admin password."""
    findings = []
    for ns in mod.resources_of_type("aws_redshiftserverless_namespace"):
        loc = f"{ctx.rel(ns.file)}:{ns.address}"
        if ns.body.get("manage_admin_password") is not True:
            findings.append(Finding("error", "TFG031", loc, "manage_admin_password must be true"))
        if "admin_user_password" in ns.body:
            findings.append(Finding("error", "TFG031", loc, "admin_user_password must not be set"))
    for wg in mod.resources_of_type("aws_redshiftserverless_workgroup"):
        if wg.body.get("publicly_accessible") is not False:
            findings.append(
                Finding(
                    "error",
                    "TFG032",
                    f"{ctx.rel(wg.file)}:{wg.address}",
                    "publicly_accessible must be false",
                )
            )
    return findings


@check
def encryption_at_rest(mod: Module, ctx: Context) -> list[Finding]:
    """TFG040/TFG041: KMS rotation on; log groups encrypted with retention."""
    findings = []
    for key in mod.resources_of_type("aws_kms_key"):
        if key.body.get("enable_key_rotation") is not True:
            findings.append(
                Finding("error", "TFG040", f"{ctx.rel(key.file)}:{key.address}", "rotation off")
            )
    for lg in mod.resources_of_type("aws_cloudwatch_log_group"):
        loc = f"{ctx.rel(lg.file)}:{lg.address}"
        for attr in ("kms_key_id", "retention_in_days"):
            if attr not in lg.body:
                findings.append(Finding("error", "TFG041", loc, f"log group needs {attr}"))
    for sns in mod.resources_of_type("aws_sns_topic"):
        if "kms_master_key_id" not in sns.body:
            findings.append(
                Finding(
                    "error", "TFG042", f"{ctx.rel(sns.file)}:{sns.address}", "SNS not encrypted"
                )
            )
    return findings


@check
def iam_hygiene(mod: Module, ctx: Context) -> list[Finding]:
    """TFG050-TFG052: policies come from policy documents; no wildcards; paths."""
    findings = []
    for res in mod.resources.values():
        for attr in ("policy", "assume_role_policy"):
            value = res.body.get(attr)
            if isinstance(value, str) and "jsonencode(" in value:
                findings.append(
                    Finding(
                        "error",
                        "TFG050",
                        f"{ctx.rel(res.file)}:{res.address}",
                        f"{attr} uses jsonencode(); use data.aws_iam_policy_document",
                    )
                )
    for doc in mod.data_of_type("aws_iam_policy_document"):
        for st in statements(doc):
            if st.get("effect", "Allow") != "Allow":
                continue
            if "*" in (st.get("actions") or []):
                findings.append(
                    Finding(
                        "error",
                        "TFG051",
                        f"{ctx.rel(doc.file)}:{doc.address}",
                        f"statement {st.get('sid', '?')} allows action '*'",
                    )
                )
    for role in mod.resources_of_type("aws_iam_role"):
        if "path" not in role.body:
            findings.append(
                Finding(
                    "error",
                    "TFG052",
                    f"{ctx.rel(role.file)}:{role.address}",
                    "role needs a path (the CI apply role may only manage /data-platform/)",
                )
            )
    return findings


@check
def network_exposure(mod: Module, ctx: Context) -> list[Finding]:
    """TFG060: no ingress from 0.0.0.0/0; no inline SG rules."""
    findings = []
    for rule in mod.resources_of_type("aws_vpc_security_group_ingress_rule"):
        if rule.body.get("cidr_ipv4") == "0.0.0.0/0":
            findings.append(
                Finding("error", "TFG060", f"{ctx.rel(rule.file)}:{rule.address}", "open ingress")
            )
        if not rule.body.get("description"):
            findings.append(
                Finding("error", "TFG061", f"{ctx.rel(rule.file)}:{rule.address}", "no description")
            )
    for sg in mod.resources_of_type("aws_security_group"):
        if blocks(sg.body.get("ingress")) or blocks(sg.body.get("egress")):
            findings.append(
                Finding(
                    "warning",
                    "TFG062",
                    f"{ctx.rel(sg.file)}:{sg.address}",
                    "inline rules: prefer aws_vpc_security_group_*_rule resources",
                )
            )
    return findings


# =============================================================================
# Wiring: references, module calls, sources (a poor man's `terraform validate`)
# =============================================================================


def _scan_scope(mod: Module) -> list[tuple[str, Any]]:
    """(location, value) pairs whose expressions may reference declarations."""
    scope: list[tuple[str, Any]] = []
    for res in [*mod.resources.values(), *mod.data.values()]:
        scope.append((res.address, res.body))
    for name, body in mod.outputs.items():
        scope.append((f"output.{name}", body))
    for name, value in mod.locals.items():
        scope.append((f"local.{name}", value))
    for name, body in mod.module_calls.items():
        scope.append((f"module.{name}", body))
    for name, body in mod.checks.items():
        scope.append((f"check.{name}", body))
    for imp in mod.imports:
        scope.append(("import", imp))
    for name, body in mod.variables.items():
        for v in blocks(body.get("validation")):
            scope.append((f"variable.{name}.validation", v))
    for _, body in mod.providers:
        scope.append(("provider", body))
    return scope


@check
def references_resolve(mod: Module, ctx: Context) -> list[Finding]:
    """TFG070: every var./local./module./resource/data reference is declared."""
    findings = []
    loc = ctx.rel(mod.path)
    declared_resources = {(r.type, r.name) for r in mod.resources.values()}
    declared_data = {(d.type, d.name) for d in mod.data.values()}
    for where, value in _scan_scope(mod):
        for s in expression_strings(value):
            for name in VAR_RE.findall(s):
                if name not in mod.variables:
                    findings.append(
                        Finding("error", "TFG070", loc, f"{where}: var.{name} undeclared")
                    )
            for name in LOCAL_RE.findall(s):
                if name not in mod.locals:
                    findings.append(
                        Finding("error", "TFG070", loc, f"{where}: local.{name} undeclared")
                    )
            for call, output in MODULE_OUT_RE.findall(s):
                if call not in mod.module_calls:
                    findings.append(
                        Finding("error", "TFG070", loc, f"{where}: module.{call} unknown")
                    )
                    continue
                child = child_module(mod, mod.module_calls[call])
                if child is not None and output not in child.outputs:
                    findings.append(
                        Finding(
                            "error", "TFG070", loc, f"{where}: module.{call}.{output} not an output"
                        )
                    )
            for dtype, dname in DATA_RE.findall(s):
                if (dtype, dname) not in declared_data:
                    findings.append(
                        Finding("error", "TFG070", loc, f"{where}: data.{dtype}.{dname} undeclared")
                    )
            for rtype, rname in RESOURCE_RE.findall(s):
                if (rtype, rname) not in declared_resources:
                    findings.append(
                        Finding("error", "TFG070", loc, f"{where}: {rtype}.{rname} undeclared")
                    )
    # Unused declarations are dead code (TFLint's terraform_unused_declarations).
    texts = [s for _, v in _scan_scope(mod) for s in expression_strings(v)]
    used_vars = {n for s in texts for n in VAR_RE.findall(s)}
    used_locals = {n for s in texts for n in LOCAL_RE.findall(s)}
    used_data = {d for s in texts for d in DATA_RE.findall(s)}
    for name in mod.variables:
        if name not in used_vars:
            findings.append(Finding("warning", "TFG071", loc, f"variable {name} is never used"))
    for name in mod.locals:
        if name not in used_locals:
            findings.append(Finding("warning", "TFG071", loc, f"local {name} is never used"))
    for d in mod.data.values():
        if (d.type, d.name) not in used_data:
            findings.append(Finding("warning", "TFG071", loc, f"data.{d.address} is never used"))
    return sorted(set(findings))


@check
def module_calls_match_interface(mod: Module, ctx: Context) -> list[Finding]:
    """TFG072/TFG073: module arguments exist; required inputs are passed; sources pinned."""
    findings = []
    loc = ctx.rel(mod.path)
    for name, call in mod.module_calls.items():
        source = call.get("source", "")
        child = child_module(mod, call)
        if child is None:
            pinned = "?ref=" in source or ("version" in call and not source.startswith("git"))
            if not pinned:
                findings.append(
                    Finding("error", "TFG073", loc, f"module {name}: remote source must be pinned")
                )
            continue
        args = {k for k in call if k not in META_ARGUMENTS}
        for unknown in sorted(args - set(child.variables)):
            findings.append(
                Finding("error", "TFG072", loc, f"module {name}: unknown argument '{unknown}'")
            )
        required = {v for v, body in child.variables.items() if "default" not in body}
        for missing in sorted(required - args):
            findings.append(
                Finding(
                    "error", "TFG072", loc, f"module {name}: required input '{missing}' missing"
                )
            )
    return findings


# =============================================================================
# Repository-level checks (not tied to one module)
# =============================================================================


def check_tfvars(env_dir: Path, ctx: Context) -> list[Finding]:
    """TFG080: tfvars keys are declared variables; required variables are set."""
    findings = []
    mod = load_module(env_dir)
    required = {v for v, body in mod.variables.items() if "default" not in body}
    for tfvars in sorted(env_dir.glob("*.tfvars")):
        values = parse_file(tfvars)
        loc = ctx.rel(tfvars)
        for key in sorted(set(values) - set(mod.variables)):
            findings.append(Finding("error", "TFG080", loc, f"'{key}' is not a declared variable"))
        for key in sorted(required - set(values)):
            findings.append(Finding("error", "TFG080", loc, f"required variable '{key}' not set"))
        for key, value in values.items():
            if SECRET_KEY_RE.search(key) and value:
                findings.append(Finding("error", "TFG030", loc, f"secret '{key}' in tfvars"))
    return findings


def check_module_tests(module_dir: Path, ctx: Context) -> list[Finding]:
    """TFG090: tftest files use mock_provider and only reference real things."""
    findings = []
    mod = load_module(module_dir)
    declared_resources = {(r.type, r.name) for r in mod.resources.values()}
    for test in sorted((module_dir / "tests").glob("*.tftest.hcl")):
        doc = parse_file(test)
        loc = ctx.rel(test)
        if not blocks(doc.get("mock_provider")):
            findings.append(Finding("error", "TFG090", loc, "no mock_provider block"))
        runs = [r for entry in blocks(doc.get("run")) for r in entry.items()]
        if not runs:
            findings.append(Finding("error", "TFG090", loc, "no run blocks"))
        given = set()
        for entry in blocks(doc.get("variables")):
            given.update(entry)
        for run_name, body in runs:
            run_vars = set(given)
            for entry in blocks(body.get("variables")):
                run_vars.update(entry)
            unknown = run_vars - set(mod.variables)
            if unknown:
                findings.append(
                    Finding(
                        "error", "TFG090", loc, f"run {run_name}: unknown vars {sorted(unknown)}"
                    )
                )
            required = {v for v, b in mod.variables.items() if "default" not in b}
            if required - run_vars:
                findings.append(
                    Finding(
                        "error",
                        "TFG090",
                        loc,
                        f"run {run_name}: missing vars {sorted(required - run_vars)}",
                    )
                )
            for s in expression_strings(body):
                for rtype, rname in RESOURCE_RE.findall(s):
                    if (rtype, rname) not in declared_resources:
                        findings.append(
                            Finding(
                                "error", "TFG090", loc, f"run {run_name}: {rtype}.{rname} unknown"
                            )
                        )
                for vname in VAR_RE.findall(s):
                    if vname not in mod.variables:
                        findings.append(
                            Finding("error", "TFG090", loc, f"run {run_name}: var.{vname} unknown")
                        )
            if not blocks(body.get("assert")) and not body.get("expect_failures"):
                findings.append(Finding("error", "TFG090", loc, f"run {run_name}: asserts nothing"))
    return findings


def run_checks(terraform_root: Path, repo_root: Path | None = None) -> list[Finding]:
    """Run every check on every module under terraform_root."""
    from tfguard.model import discover_modules

    terraform_root = Path(terraform_root).resolve()
    ctx = Context(repo_root=Path(repo_root or terraform_root.parent).resolve())
    findings: list[Finding] = []
    for mod in discover_modules(terraform_root):
        for fn in CHECKS:
            findings.extend(fn(mod, ctx))
        if "environments" in mod.path.parts:
            findings.extend(check_tfvars(mod.path, ctx))
        if (mod.path / "tests").is_dir():
            findings.extend(check_module_tests(mod.path, ctx))
    bootstrap = terraform_root / "bootstrap"
    if bootstrap.is_dir():
        findings.extend(check_tfvars(bootstrap, ctx))
    return sorted(set(findings))
