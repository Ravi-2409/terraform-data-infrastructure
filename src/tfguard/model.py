"""A small in-memory model of a Terraform module directory."""

from __future__ import annotations

from dataclasses import dataclass, field
from functools import cache
from pathlib import Path
from typing import Any

from tfguard.hcl import blocks, parse_file

META_ARGUMENTS = {"source", "version", "providers", "count", "for_each", "depends_on"}


@dataclass(frozen=True)
class Resource:
    """A managed resource or data source: <type>.<name> with its body."""

    type: str
    name: str
    body: dict[str, Any]
    file: Path

    @property
    def address(self) -> str:
        return f"{self.type}.{self.name}"


@dataclass
class Module:
    """Everything declared in the *.tf files of ONE directory."""

    path: Path
    files: dict[str, dict[str, Any]] = field(default_factory=dict)
    resources: dict[str, Resource] = field(default_factory=dict)
    data: dict[str, Resource] = field(default_factory=dict)
    variables: dict[str, dict[str, Any]] = field(default_factory=dict)
    outputs: dict[str, dict[str, Any]] = field(default_factory=dict)
    locals: dict[str, Any] = field(default_factory=dict)
    module_calls: dict[str, dict[str, Any]] = field(default_factory=dict)
    providers: list[tuple[str, dict[str, Any]]] = field(default_factory=list)
    terraform_blocks: list[dict[str, Any]] = field(default_factory=list)
    moved: list[dict[str, Any]] = field(default_factory=list)
    imports: list[dict[str, Any]] = field(default_factory=list)
    checks: dict[str, dict[str, Any]] = field(default_factory=dict)

    # ------------------------------------------------------------------ kinds
    @property
    def is_root(self) -> bool:
        """Root modules configure providers (child modules must not)."""
        return bool(self.providers)

    @property
    def has_backend(self) -> bool:
        return any(blocks(tb.get("backend")) for tb in self.terraform_blocks)

    def resources_of_type(self, rtype: str) -> list[Resource]:
        return [r for r in self.resources.values() if r.type == rtype]

    def data_of_type(self, dtype: str) -> list[Resource]:
        return [d for d in self.data.values() if d.type == dtype]

    def required_providers(self) -> dict[str, Any]:
        merged: dict[str, Any] = {}
        for tb in self.terraform_blocks:
            for rp in blocks(tb.get("required_providers")):
                merged.update(rp)
        return merged

    def required_version(self) -> str | None:
        for tb in self.terraform_blocks:
            if "required_version" in tb:
                return tb["required_version"]
        return None


def _add_labeled(target: dict[str, Resource], top: Any, path: Path) -> None:
    for entry in blocks(top):
        for rtype, by_name in entry.items():
            for name, body in by_name.items():
                target[f"{rtype}.{name}"] = Resource(rtype, name, body, path)


@cache
def load_module(path: Path) -> Module:
    """Parse every *.tf file directly inside `path` (not recursive)."""
    path = Path(path).resolve()
    mod = Module(path=path)
    for tf in sorted(path.glob("*.tf")):
        doc = parse_file(tf)
        mod.files[tf.name] = doc
        _add_labeled(mod.resources, doc.get("resource"), tf)
        _add_labeled(mod.data, doc.get("data"), tf)
        for entry in blocks(doc.get("variable")):
            mod.variables.update(entry)
        for entry in blocks(doc.get("output")):
            mod.outputs.update(entry)
        for entry in blocks(doc.get("locals")):
            mod.locals.update(entry)
        for entry in blocks(doc.get("module")):
            mod.module_calls.update(entry)
        for entry in blocks(doc.get("provider")):
            mod.providers.extend(entry.items())
        for entry in blocks(doc.get("check")):
            mod.checks.update(entry)
        mod.terraform_blocks.extend(blocks(doc.get("terraform")))
        mod.moved.extend(blocks(doc.get("moved")))
        mod.imports.extend(blocks(doc.get("import")))
    return mod


def discover_modules(root: Path) -> list[Module]:
    """Every directory under `root` that contains at least one *.tf file."""
    dirs = sorted({p.parent for p in Path(root).rglob("*.tf") if ".terraform" not in p.parts})
    return [load_module(d) for d in dirs]
