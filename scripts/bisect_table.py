#!/usr/bin/env python3
"""Print messy and wide p99 for each bisect build. Does not gate."""
from __future__ import annotations

import json
import sys
from pathlib import Path


def load(path: Path):
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text())
    except json.JSONDecodeError:
        return None


def main() -> None:
    root = Path(sys.argv[1])
    names = []
    for child in sorted(root.iterdir()):
        if child.is_dir():
            names.append(child.name)
    print(f"{'build':<12} {'pass':<4} {'messy_p99':>10} {'wide_p99':>10}")
    for name in names:
        for pass_n in (1, 2):
            base = root / name / str(pass_n)
            messy = load(base / "messy.json")
            wide = load(base / "wide.json")
            messy_p99 = None if messy is None else messy.get("zoomP99Ms")
            wide_p99 = None if wide is None else wide.get("zoomP99Ms")

            def cell(value) -> str:
                return f"{value:.3f}" if isinstance(value, (int, float)) else "-"

            print(f"{name:<12} {pass_n:<4} {cell(messy_p99):>10} {cell(wide_p99):>10}")
    print()
    print("Messy and wide only. Two passes each. This step does not gate.")


if __name__ == "__main__":
    main()
