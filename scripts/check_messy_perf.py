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
    cpu_commit = report.get("cpu_commit_ms") or report["commit_ms"]
    if "present_ms" in report:
        present = report["present_ms"]
        delivery = report.get("delivery_ms") or {}
        layer_commit = report.get("commit_ms") or {}
        source = "cg"
    else:
        synthetic = report.get("e2e_synthetic_dispatch") or {}
        present = synthetic.get("present_ms") or {}
        delivery = synthetic.get("delivery_ms") or {}
        layer_commit = synthetic.get("commit_ms") or {}
        source = "synthetic"
    print(
        f"handler p50 {handler['p50']:.3f} p99 {handler['p99']:.3f} n={handler['samples']}"
    )
    print(f"cpu commit p50 {cpu_commit['p50']:.3f} p99 {cpu_commit['p99']:.3f}")
    print(
        f"{source} delivery p50 {delivery.get('p50', 0):.3f} p99 {delivery.get('p99', 0):.3f} "
        f"commit p50 {layer_commit.get('p50', 0):.3f} p99 {layer_commit.get('p99', 0):.3f} "
        f"present p50 {present.get('p50', 0):.3f} p99 {present.get('p99', 0):.3f} "
        f"n={present.get('samples', 0)} hz {present.get('displayHz', 0):.1f} "
        f"postEventAccess {report.get('postEventAccess')} "
        f"eventDelivery {report.get('eventDelivery')} monitorHits {report.get('monitorHits')} "
        f"pixels {report.get('pixelHits')}/{report.get('pixelChecks')}"
    )
    first = report.get("zoomFirstTryMs") or []
    repeats = report.get("zoomRepeatMs") or []
    if first or repeats:
        def stats(name, values):
            if not values:
                print(f"zoom {name} n=0")
                return
            ordered = sorted(values)
            over = [round(v, 3) for v in ordered if v > 8]
            print(f"zoom {name} n={len(ordered)} min {ordered[0]:.3f} max {ordered[-1]:.3f} over8 {over}")
        stats("first-try", first)
        stats("repeat", repeats)
        print(f"zoom combined p50 {report.get('zoomP50Ms', 0):.3f} p99 {report['zoomP99Ms']:.3f}")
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
        print(f"zoom gate n={len(ordered)} p99 {combined_p99:.3f} max {combined_max:.3f}")
        print("zoom slowest samples")
        for row in report.get("zoomSlowestSamples") or []:
            print(
                f"  {float(row.get('ms', 0)):.3f} ms "
                f"layout {float(row.get('layoutMs', 0)):.3f} "
                f"commit {float(row.get('commitMs', 0)):.3f} "
                f"flush {float(row.get('flushMs', 0)):.3f} "
                f"flushSkipped {row.get('flushSkipped')} "
                f"phase {row.get('phase')} idx {row.get('index')} "
                f"{row.get('name')} {row.get('metric')}"
            )
        assert combined_p99 < 8, "zoom p99"
        assert combined_max < 16.6, "zoom max"
    else:
        print(f"zoom p50 {report.get('zoomP50Ms', 0):.3f} ms p99 {report['zoomP99Ms']:.3f} ms n={report['zoomSamples']} spikes {report.get('zoomSpikes', [])}")
    print(f"layout {report['layoutMs']:.3f} ms")
    print(
        f"footprint {report['peakRSSBytes']} resident {report['peakResidentBytes']} "
        f"items/s {scan['itemsPerSecond']:.0f}"
    )
    print(f"backing scale {report.get('backingScale')} hover draws {report.get('hoverDrawCount')}")
    assert handler["samples"] >= 500
    assert handler["p99"] < 4, "handler p99"
    assert cpu_commit["p99"] < 16, "cpu commit p99"
    if report.get("eventDelivery") == "none":
        print(
            "posted CGEvent did not reach the process "
            f"(CGPreflightPostEventAccess {report.get('postEventAccess')}, monitorHits {report.get('monitorHits')}). "
            "Numbers are e2e_synthetic_dispatch, not end-to-end."
        )
    if report.get("eventDelivery") == "cg":
        assert source != "synthetic", "posted events reached the process but the report used sendEvent"
    checks = int(report.get("pixelChecks") or 0)
    hits = int(report.get("pixelHits") or 0)
    assert checks >= 4 and hits == checks, f"highlight pixels {hits}/{checks}"
    assert present.get("samples", 0) >= 40, "present samples"
    hz = float(present.get("displayHz") or 0)
    if hz < 20 or hz > 240:
        hz = 60.0
    frame = 1000.0 / hz
    assert present["p50"] <= frame + 5, "e2e present p50"
    assert present["p99"] <= 2 * frame + 0.05, "e2e present p99"
    if not first and not repeats:
        assert report["zoomP99Ms"] < 8, "zoom p99"
        assert report.get("zoomMaxMs", 99) < 16.6, "zoom max"
    assert report["peakRSSBytes"] <= 44 * 1024 * 1024, "footprint"
    assert scan["itemsPerSecond"] >= 250_000, "scan rate"
    assert report["layoutMs"] < 50, "layout"
    assert report["backingScale"] >= 2, "backing scale"
    assert report["hoverDrawCount"] == 0, "hover redrew tiles"
    assert report.get("unlabeledTiles", 1) == 0, "unlabeled tiles"


if __name__ == "__main__":
    main()
