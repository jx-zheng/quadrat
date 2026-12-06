#!/usr/bin/env python3
"""A home-shaped tree with wide directories must zoom in under 8 ms."""
from __future__ import annotations

import json
import sys


def main() -> None:
    report = json.load(open(sys.argv[1]))
    first = report.get("zoomFirstTryMs") or []
    if first:
        ordered = sorted(first)
        over = [round(v, 3) for v in ordered if v > 8]
        print(
            f"wide zoom first-try n={len(ordered)} min {ordered[0]:.3f} "
            f"p50 {report.get('zoomP50Ms', 0):.3f} p99 {report['zoomP99Ms']:.3f} "
            f"max {report.get('zoomMaxMs', ordered[-1]):.3f} over8 {over} "
            f"targets {report.get('zoomTargets')} "
            f"children {report['wideChildren']} dirs {report['wideDirectories']}"
        )
    else:
        print(
            f"wide zoom p50 {report.get('zoomP50Ms', 0):.3f} ms "
            f"p99 {report['zoomP99Ms']:.3f} ms n={report['zoomSamples']} spikes {report.get('zoomSpikes', [])} "
            f"targets {report.get('zoomTargets')} "
            f"children {report['wideChildren']} dirs {report['wideDirectories']}"
        )
    assert report["wideChildren"] >= 50_000
    assert report["wideDirectories"] >= 2
    assert report["zoomSamples"] >= 20
    assert report["zoomP99Ms"] < 8, "wide zoom p99"
    assert report["backingScale"] >= 2
    assert report["hoverDrawCount"] == 0


if __name__ == "__main__":
    main()
