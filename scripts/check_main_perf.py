#!/usr/bin/env python3
"""Gates for the main --perf report: disk scan, and the hover present measurement.

`source` is `cg` when a posted CGEvent reached the view, and `synthetic` when the
runner fell back to window.sendEvent. The synthetic path is not end-to-end.
"""
from __future__ import annotations

import json
import sys


def frame_ms(present: dict) -> float:
    hz = float(present.get("displayHz") or 0)
    if hz < 20 or hz > 240:
        hz = 60.0
    return 1000.0 / hz


def present_block(block: dict) -> tuple[dict, str]:
    if "present_ms" in block:
        return block["present_ms"], "cg"
    synthetic = block.get("e2e_synthetic_dispatch") or {}
    return synthetic.get("present_ms") or {}, "synthetic"


def named(block: dict, key: str) -> dict:
    if key in block:
        return block[key]
    synthetic = block.get("e2e_synthetic_dispatch") or {}
    return synthetic.get(key) or {}


def main() -> None:
    report = json.load(open(sys.argv[1]))
    peak = report["rootScan"]["peakRSSBytes"]
    resident = report["rootScan"]["peakResidentBytes"]
    rate = report["directoryScan"]["itemsPerSecond"]
    frames = report["frames"]
    handler = frames["handler_ms"]
    cpu_commit = frames.get("cpu_commit_ms") or frames["commit_ms"]
    present, source = present_block(frames)
    delivery = named(frames, "delivery_ms")
    layer_commit = named(frames, "commit_ms")
    unlabeled = report["rootLayout"]["unlabeled"]
    print(
        f"root footprint {peak} resident {resident}; directory items/s {rate:.0f}; "
        f"handler p99 {handler['p99']:.3f} n={handler['samples']} "
        f"cpu commit p99 {cpu_commit['p99']:.3f} "
        f"{source} delivery p50 {delivery.get('p50', 0):.3f} p99 {delivery.get('p99', 0):.3f} "
        f"commit p50 {layer_commit.get('p50', 0):.3f} p99 {layer_commit.get('p99', 0):.3f} "
        f"present p50 {present.get('p50', 0):.3f} p99 {present.get('p99', 0):.3f} "
        f"hz {present.get('displayHz', 0):.1f} "
        f"postEventAccess {frames.get('postEventAccess')} "
        f"eventDelivery {frames.get('eventDelivery')} monitorHits {frames.get('monitorHits')} "
        f"pixels {frames.get('pixelHits')}/{frames.get('pixelChecks')} "
        f"scale {frames['backingScale']} draws {frames['hoverDrawCount']}"
    )
    first = frames.get("zoomFirstTryMs") or []
    repeats = frames.get("zoomRepeatMs") or []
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
        print(f"zoom combined p50 {frames.get('zoomP50Ms', 0):.3f} p99 {frames['zoomP99Ms']:.3f}")
        print(
            f"window offscreen {frames.get('windowOffscreenBytes', 0)} "
            f"onscreen {frames.get('windowOnscreenBytes', 0)} "
            f"backingStoreOneBuffer {frames.get('backingStoreBytes', 0)}"
        )
        def show_zoom(row):
            print(
                f"  {float(row.get('ms', 0)):.3f} ms "
                f"layout {float(row.get('layoutMs', 0)):.3f} "
                f"commit {float(row.get('commitMs', 0)):.3f} "
                f"flush {float(row.get('flushMs', 0)):.3f} "
                f"flushSkipped {row.get('flushSkipped')} "
                f"phase {row.get('phase')} idx {row.get('index')} "
                f"{row.get('name')} {row.get('metric')} children {row.get('childCount')} "
                f"bytes {row.get('bytes')} firstAfterOrderFront {row.get('firstAfterOrderFront')} "
                f"biggest {row.get('biggestDirectory')} path {row.get('path')}"
            )
        for label, rows in (
            ("first", frames.get("zoomSlowestFirstTries") or []),
            ("rerun", frames.get("zoomSlowestFirstTriesRerun") or []),
            ("gated", frames.get("zoomSlowestSamples") or []),
        ):
            print(f"zoom slowest {label}")
            for row in rows:
                show_zoom(row)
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
        assert combined_p99 < 8, "zoom p99"
        assert combined_max < 16.6, "zoom max"
    assert peak <= 44 * 1024 * 1024, "root footprint is over 44 MiB"
    assert resident < 170 * 1024 * 1024, "root resident size regressed"
    assert rate >= 250000, "directory scan is slower than 250k items/s"
    assert handler["samples"] >= 500
    assert handler["p99"] < 4, "handler p99"
    assert cpu_commit["p99"] < 16, "cpu commit p99"
    # preflight can be true while a local monitor still sees none of the posted events.
    # That run is e2e_synthetic_dispatch. A run that actually received the events is not.
    if frames.get("eventDelivery") == "none":
        print(
            "posted CGEvent did not reach the process "
            f"(CGPreflightPostEventAccess {frames.get('postEventAccess')}, monitorHits {frames.get('monitorHits')}). "
            "Numbers are e2e_synthetic_dispatch, not end-to-end."
        )
    if frames.get("eventDelivery") == "cg":
        assert source != "synthetic", "posted events reached the process but the report used sendEvent"
    checks = int(frames.get("pixelChecks") or 0)
    hits = int(frames.get("pixelHits") or 0)
    assert checks >= 4 and hits == checks, f"highlight pixels {hits}/{checks}"
    assert present.get("samples", 0) >= 40, "present samples"
    frame = frame_ms(present)
    assert present["p50"] <= frame + 5, "e2e present p50"
    assert present["p99"] <= 2 * frame + 0.05, "e2e present p99"
    if not first and not repeats:
        assert frames.get("zoomP99Ms", 99) < 8, "zoom p99"
        assert frames.get("zoomMaxMs", 99) < 16.6, "zoom max"
    assert frames["backingScale"] >= 2
    assert frames["hoverDrawCount"] == 0
    assert unlabeled == 0, "unlabeled tiles on the volume"


if __name__ == "__main__":
    main()
