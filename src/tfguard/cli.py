"""Command line interface.

python -m tfguard check terraform              # convention checks (exit 1 on errors)
python -m tfguard check terraform --format json
python -m tfguard inventory terraform          # what each module declares
python -m tfguard plan-policy plan.json        # Conftest rules, in Python
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from dataclasses import asdict
from pathlib import Path

from tfguard.checks import run_checks
from tfguard.fmtcheck import check_file
from tfguard.hcl import find_hcl_files
from tfguard.model import discover_modules
from tfguard.plan_policy import evaluate


def cmd_check(args: argparse.Namespace) -> int:
    findings = run_checks(Path(args.path))
    errors = [f for f in findings if f.severity == "error"]
    if args.format == "json":
        print(json.dumps([asdict(f) for f in findings], indent=2))
    else:
        for f in findings:
            print(f)
        warnings = len(findings) - len(errors)
        print(f"\ntfguard: {len(errors)} error(s), {warnings} warning(s)")
    return 1 if errors else 0


def cmd_fmt(args: argparse.Namespace) -> int:
    problems = [p for f in find_hcl_files(Path(args.path)) for p in check_file(f)]
    for p in problems:
        print(p)
    print(f"\nfmt: {len(problems)} layout problem(s)")
    return 1 if problems else 0


def cmd_inventory(args: argparse.Namespace) -> int:
    root = Path(args.path).resolve()
    print(f"{'module':26} {'res':>4} {'data':>4} {'vars':>4} {'outs':>4}  most common resource")
    for mod in discover_modules(root):
        types = Counter(r.type for r in mod.resources.values())
        top = types.most_common(1)[0][0].removeprefix("aws_") if types else "-"
        rel = str(mod.path.relative_to(root))
        print(
            f"{rel:26} {len(mod.resources):>4} {len(mod.data):>4} "
            f"{len(mod.variables):>4} {len(mod.outputs):>4}  {top[:32]}"
        )
    return 0


def cmd_plan_policy(args: argparse.Namespace) -> int:
    plan = json.loads(Path(args.plan).read_text(encoding="utf-8"))
    result = evaluate(plan)
    for msg in result.warn:
        print(f"WARN - {msg}")
    for msg in result.deny:
        print(f"FAIL - {msg}")
    print(f"\n{len(result.deny)} failure(s), {len(result.warn)} warning(s)")
    return 0 if result.passed else 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="tfguard", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("check", help="convention checks on a terraform/ directory")
    p.add_argument("path", nargs="?", default="terraform")
    p.add_argument("--format", choices=["text", "json"], default="text")
    p.set_defaults(func=cmd_check)

    p = sub.add_parser("fmt", help="offline approximation of terraform fmt -check")
    p.add_argument("path", nargs="?", default="terraform")
    p.set_defaults(func=cmd_fmt)

    p = sub.add_parser("inventory", help="list modules and what they declare")
    p.add_argument("path", nargs="?", default="terraform")
    p.set_defaults(func=cmd_inventory)

    p = sub.add_parser("plan-policy", help="evaluate plan JSON against the policies")
    p.add_argument("plan")
    p.set_defaults(func=cmd_plan_policy)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    sys.exit(main())
