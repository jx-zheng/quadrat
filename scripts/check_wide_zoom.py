#!/usr/bin/env python3
"""A home-shaped tree with wide directories. First-try zoom p99 stays under 8 ms."""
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
        # Repeats count. A 91 ms flush is a visible hitch, and leaving repeats
        # out of the gate hides it. p99 is the combined first-try and repeat set
        # for this fixture. Every sample, first or repeat, stays under one 60 Hz
        # frame. Nothing is dropped and there is no retry.
        combined = list(first) + list(repeats)
        ordered = sorted(combined)
        rank = int(((len(ordered) - 1) * 0.99).__ceil__()) if ordered else 0
        combined_p99 = ordered[min(len(ordered) - 1, max(0, rank))] if ordered else 0
        combined_max = ordered[-1] if ordered else 0
        print(f"wide zoom gate n={len(ordered)} p99 {combined_p99:.3f} max {combined_max:.3f}")
        print("wide zoom slowest samples")
        for row in report.get("zoomSlowestSamples") or []:
            print(
                f"  {float(row.get('ms', 0)):.3f} ms "
                f"layout {float(row.get('layoutMs', 0)):.3f} "
                f"commit {float(row.get('commitMs', 0)):.3f} "
                f"flush {float(row.get('flushMs', 0)):.3f} "
                f"flushSkipped {row.get('flushSkipped')} "
                f"phase {row.get('phase')} idx {row.get('index')} "
                f"{row.get('name')} {row.get('metric')} children {row.get('childCount')}"
            )
        assert combined_p99 < 8, "zoom p99"
        assert combined_max < 16.6, "zoom max"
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
    if not first and not repeats:
        assert report["zoomP99Ms"] < 8, "wide zoom p99"
        assert report.get("zoomMaxMs", 99) < 16.6, "wide zoom max"
    assert report["backingScale"] >= 2
    assert report["hoverDrawCount"] == 0


if __name__ == "__main__":
    main()
