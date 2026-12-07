#!/usr/bin/env python3
"""A home-shaped tree with wide directories must zoom in under 8 ms."""
from __future__ import annotations

import json
import sys


def main() -> None:
    report = json.load(open(sys.argv[1]))
    first = report.get("zoomFirstTryMs") or []
    repeats = report.get("zoomRepeatMs") or []
    if first or repeats:
        def stats(name, values):
            if not values:
                print(f"wide zoom {name} n=0")
                return
            ordered = sorted(values)
            over = [round(v, 3) for v in ordered if v > 8]
            print(f"wide zoom {name} n={len(ordered)} min {ordered[0]:.3f} max {ordered[-1]:.3f} over8 {over}")
        stats("first-try", first)
        stats("repeat", repeats)
        print(
            f"wide zoom combined p50 {report.get('zoomP50Ms', 0):.3f} p99 {report['zoomP99Ms']:.3f} "
            f"targets {report.get('zoomTargets')} "
            f"children {report['wideChildren']} dirs {report['wideDirectories']}"
        )
        print(
            f"window offscreen {report.get('windowOffscreenBytes', 0)} "
            f"onscreen {report.get('windowOnscreenBytes', 0)} "
            f"backingStoreOneBuffer {report.get('backingStoreBytes', 0)}"
        )
        assert not any(v > 8 for v in list(first) + list(repeats)), "zoom sample over 8 ms"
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
