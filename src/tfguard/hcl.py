"""HCL loading and value helpers.

python-hcl2 8.x keeps string literals quoted ('"abc"'), wraps expressions as
'${...}' and marks blocks with '__is_block__'. `normalize` turns that into
plain Python values so the checks can work with simple dicts:

    '"abc"'              -> 'abc'           (string literal)
    '${var.x}'           -> '${var.x}'      (expression, kept as text)
    '"${var.p}-raw"'     -> '${var.p}-raw'  (template, kept as text)
    true / 3             -> True / 3
"""

from __future__ import annotations

import re
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import hcl2

HCL_SUFFIXES = (".tf", ".tfvars", ".hcl")

_EXPR_RE = re.compile(r"\$\{")


def unquote(value: str) -> str:
    """Strip one pair of surrounding double quotes, if present."""
    if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
        return value[1:-1]
    return value


def normalize(value: Any) -> Any:
    """Recursively convert python-hcl2 output into plain Python values."""
    if isinstance(value, dict):
        # python-hcl2 adds metadata keys such as __is_block__ and __comments__.
        return {
            unquote(k): normalize(v)
            for k, v in value.items()
            if not (k.startswith("__") and k.endswith("__"))
        }
    if isinstance(value, list):
        return [normalize(v) for v in value]
    if isinstance(value, str):
        return unquote(value)
    return value


def parse_text(text: str) -> dict[str, Any]:
    """Parse HCL text and return normalized values. Raises on syntax errors."""
    return normalize(hcl2.loads(text))


def parse_file(path: Path) -> dict[str, Any]:
    """Parse one HCL file (.tf, .tfvars, .tftest.hcl, backend.hcl ...)."""
    return parse_text(Path(path).read_text(encoding="utf-8"))


def is_expression(value: Any) -> bool:
    """True when the value is (or contains) a Terraform expression/template."""
    return isinstance(value, str) and bool(_EXPR_RE.search(value))


def is_literal_string(value: Any) -> bool:
    return isinstance(value, str) and not is_expression(value)


def iter_strings(value: Any) -> Iterator[str]:
    """Yield every string (values AND map keys) inside a nested structure."""
    if isinstance(value, dict):
        for k, v in value.items():
            yield k
            yield from iter_strings(v)
    elif isinstance(value, list):
        for v in value:
            yield from iter_strings(v)
    elif isinstance(value, str):
        yield value


def blocks(value: Any) -> list[dict[str, Any]]:
    """Nested blocks are lists of dicts; a missing block is an empty list."""
    if value is None:
        return []
    if isinstance(value, dict):
        return [value]
    return [v for v in value if isinstance(v, dict)]


def find_hcl_files(root: Path) -> list[Path]:
    """All HCL files under root, skipping .terraform caches."""
    files = [
        p
        for p in Path(root).rglob("*")
        if p.is_file() and p.name.endswith(HCL_SUFFIXES) and ".terraform" not in p.parts
    ]
    return sorted(files)
