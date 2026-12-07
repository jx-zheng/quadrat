#!/usr/bin/env python3
"""Read /usr/bin/time -l output and require the whole-process footprint at or under 44 MiB.

One read of the time log. The check does not run the process again.
"""
from __future__ import annotations

import re
import sys


def field(text: str, label: str) -> int:
    match = re.search(rf"(\d+)\s+{re.escape(label)}", text)
    if not match:
        raise SystemExit(f"missing {label} in time output:\n{text}")
    return int(match.group(1))


def main() -> None:
    text = open(sys.argv[1]).read()
    footprint = field(text, "peak memory footprint")
    resident = field(text, "maximum resident set size")
    print(f"process footprint {footprint} resident {resident}")
    limit = 44 * 1024 * 1024
    if footprint > limit:
        raise SystemExit(f"whole-process footprint {footprint} is over 44 MiB")


if __name__ == "__main__":
    main()
