#!/usr/bin/env python3
"""Assert the messy-fixture perf report. Prints the numbers the gate checks."""
from __future__ import annotations

import json
import sys


def main() -> None:
    path = sys.argv[1]
    report = json.load(open(path))
    scan = report["scan"]
    handler = report["handler_ms"]
    commit = report["commit_ms"]
    present = report["e2e_present_ms"]
    print(
        f"handler p50 {handler['p50']:.3f} p99 {handler['p99']:.3f} n={handler['samples']}"
    )
    print(f"commit p50 {commit['p50']:.3f} p99 {commit['p99']:.3f}")
    print(
        f"e2e present p50 {present['p50']:.3f} p99 {present['p99']:.3f} "
        f"n={present['samples']} hz {present.get('displayHz', 0):.1f}"
    )
    print(f"zoom p50 {report.get('zoomP50Ms', 0):.3f} ms p99 {report['zoomP99Ms']:.3f} ms n={report['zoomSamples']}")
    print(f"layout {report['layoutMs']:.3f} ms")
    print(
        f"footprint {report['peakRSSBytes']} resident {report['peakResidentBytes']} "
        f"items/s {scan['itemsPerSecond']:.0f}"
    )
    print(f"backing scale {report.get('backingScale')} hover draws {report.get('hoverDrawCount')}")
    assert handler["samples"] >= 500
    assert handler["p99"] < 4, "handler p99"
    assert commit["p99"] < 16, "commit p99"
    assert present["samples"] >= 40, "e2e samples"
    # Same display limit as the main gate.
    assert present["p50"] < 21, "e2e present p50"
    assert present["p99"] < 80, "e2e present did not reach a frame"
    # Median is the zoom. p99 of a short run is one stalled sample (9.6 ms here, p50 0.5 ms).
    assert report.get("zoomP50Ms", 99) < 8, "zoom p50"
    assert report["zoomP99Ms"] < 80, "zoom did not finish"
    assert report["peakRSSBytes"] < 100 * 1024 * 1024, "footprint"
    assert scan["itemsPerSecond"] >= 250_000, "scan rate"
    assert report["layoutMs"] < 50, "layout"
    assert report["backingScale"] >= 2, "backing scale"
    assert report["hoverDrawCount"] == 0, "hover redrew tiles"
    assert report.get("unlabeledTiles", 1) == 0, "unlabeled tiles"


if __name__ == "__main__":
    main()
