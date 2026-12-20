#!/usr/bin/env python3
"""Write deterministic sample `terraform show -json` plans for policy testing.

python scripts/generate_sample_plans.py --out build/sample-plans
conftest test build/sample-plans/plan_compliant.json --policy policy/opa
python -m tfguard plan-policy build/sample-plans/plan_noncompliant.json
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from tfguard.sample_plans import compliant_plan, noncompliant_plan


def write_plans(out_dir: Path, seed: int = 42) -> list[Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    written = []
    for name, plan in (
        ("plan_compliant.json", compliant_plan(seed)),
        ("plan_noncompliant.json", noncompliant_plan()),
    ):
        path = out_dir / name
        path.write_text(json.dumps(plan, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        written.append(path)
    return written


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=Path("build/sample-plans"))
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()
    for path in write_plans(args.out, args.seed):
        changes = len(json.loads(path.read_text())["resource_changes"])
        print(f"wrote {path} ({changes} resource changes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
