#!/usr/bin/env python3
"""Create an on-disk tree whose file sizes match SyntheticListing.

Small files are 4 KB. Every 40th file is 2 MB, the same mix as
SyntheticListing.smallFileBytes / largeFileBytes / largeStride.

On macOS each file is an APFS clone of one of those two templates, so the
scanner's allocated size is 4 KB or 2 MB without writing 1.5e6 copies.
"""
from __future__ import annotations

import ctypes
import os
import sys

SMALL = 4096
LARGE = 2 << 20
STRIDE = 40


def clonefile():
    try:
        libc = ctypes.CDLL(None)
        function = libc.clonefile
    except AttributeError:
        return None
    function.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32]
    function.restype = ctypes.c_int
    return function


def write_sized(path: str, size: int) -> None:
    fd = os.open(path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o644)
    try:
        os.write(fd, b"\0" * min(size, SMALL))
        if size > SMALL:
            os.ftruncate(fd, size)
    finally:
        os.close(fd)


def main() -> None:
    root = sys.argv[1]
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 1_500_000
    per_dir = 300
    os.makedirs(root, exist_ok=True)
    templates = root.rstrip("/") + "-templates"
    os.makedirs(templates, exist_ok=True)
    small = os.path.join(templates, "small")
    large = os.path.join(templates, "large")
    write_sized(small, SMALL)
    write_sized(large, LARGE)
    clone = clonefile()
    made = 0
    directories = (count + per_dir - 1) // per_dir
    small_b = small.encode()
    large_b = large.encode()
    for index in range(directories):
        folder = os.path.join(root, f"d{index}")
        os.makedirs(folder, exist_ok=True)
        batch = min(per_dir, count - made)
        for file_index in range(batch):
            path = os.path.join(folder, f"f{file_index}")
            size = LARGE if file_index % STRIDE == 0 else SMALL
            template = large_b if size == LARGE else small_b
            if clone is not None and clone(template, path.encode(), 0) == 0:
                made += 1
                continue
            write_sized(path, size)
            made += 1
        if made >= count:
            break
    print(made)


if __name__ == "__main__":
    main()
