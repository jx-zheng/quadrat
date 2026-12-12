#!/usr/bin/env python3
"""Print the A/B perf table. A is the tip, B is the baseline. Does not gate."""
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


def synthetic_max(report):
    frames = (report or {}).get("frames") or {}
    first = frames.get("zoomFirstTryMs") or []
    if first:
        return max(first)
    if "zoomMaxMs" in frames:
        return frames["zoomMaxMs"]
    return None


def root_bytes(report):
    if not report:
        return None
    return (report.get("rootScan") or {}).get("peakRSSBytes")


def main() -> None:
    root = Path(sys.argv[1])
    rows = []
    print(f"{'side':<6} {'pass':<4} {'root':>12} {'messy_p99':>10} {'wide_p99':>10} {'synth_max':>10}")
    for pass_n in (1, 2, 3):
        for side in ("A", "B"):
            base = root / side / str(pass_n)
            main_report = load(base / "main.json")
            messy = load(base / "messy.json")
            wide = load(base / "wide.json")
            values = (
                side,
                pass_n,
                root_bytes(main_report),
                None if messy is None else messy.get("zoomP99Ms"),
                None if wide is None else wide.get("zoomP99Ms"),
                synthetic_max(main_report),
            )
            rows.append(values)

            def cell(value, spec: str) -> str:
                if not isinstance(value, (int, float)):
                    return "-"
                return spec.format(value)

            print(
                f"{side:<6} {pass_n:<4} {cell(values[2], '{:.0f}'):>12} "
                f"{cell(values[3], '{:.3f}'):>10} {cell(values[4], '{:.3f}'):>10} "
                f"{cell(values[5], '{:.3f}'):>10}"
            )
    print()
    print("A is the tip. B is 4549323. Order is A B A B A B on one runner. This step does not gate.")
    labels = ("root", "messy_p99", "wide_p99", "synth_max")
    for index, label in enumerate(labels, start=2):
        for side in ("A", "B"):
            found = [row[index] for row in rows if row[0] == side and isinstance(row[index], (int, float))]
            shown = [round(item, 3) if isinstance(item, float) else item for item in found]
            print(f"{label} {side} {shown if shown else '-'}")


if __name__ == "__main__":
    main()
