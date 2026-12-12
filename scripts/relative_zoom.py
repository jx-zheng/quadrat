#!/usr/bin/env python3
"""Compare tip and main wide-zoom samples. Exit 1 when the tip median is more than 25% slower."""
from __future__ import annotations

import json
import sys
from pathlib import Path


def median(values: list[float]) -> float:
    ordered = sorted(values)
    count = len(ordered)
    if count == 0:
        raise ValueError("no zoom samples")
    mid = count // 2
    if count % 2 == 1:
        return ordered[mid]
    return (ordered[mid - 1] + ordered[mid]) / 2


def samples(report: dict) -> list[float]:
    first = report.get("zoomFirstTryMs") or []
    repeats = report.get("zoomRepeatMs") or []
    return [float(value) for value in list(first) + list(repeats)]


def load_side(root: Path, side: str) -> list[float]:
    found: list[float] = []
    for pass_n in (1, 2, 3):
        base = root / side / str(pass_n)
        wide = base / "wide.json"
        if not wide.exists():
            raise FileNotFoundError(wide)
        found.extend(samples(json.loads(wide.read_text())))
        aggregate = base / "aggregate.json"
        if aggregate.exists():
            found.extend(samples(json.loads(aggregate.read_text())))
    return found


def main() -> None:
    root = Path(sys.argv[1])
    tip = load_side(root, "A")
    base = load_side(root, "B")
    tip_median = median(tip)
    base_median = median(base)
    print(f"tip median {tip_median:.3f} ms n={len(tip)}")
    print(f"main median {base_median:.3f} ms n={len(base)}")
    if base_median <= 0:
        print("main median is not positive")
        sys.exit(1)
    ratio = tip_median / base_median
    print(f"tip/main {ratio:.3f}")
    # More than 25% slower. Equal to 25% stays inside the guard.
    if tip_median > base_median * 1.25:
        print("tip median is more than 25% slower than main")
        sys.exit(1)


if __name__ == "__main__":
    main()
