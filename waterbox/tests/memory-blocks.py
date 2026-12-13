#!/usr/bin/env python3
"""memory-blocks.py A B: which 64 KiB blocks of the Vita's memory two of
chimera-run's fingerprints (--dump Memory=<file>: eight bytes for every
64 KiB) say differ, by address. Exit status 1 when any does."""
import sys

a = open(sys.argv[1], "rb").read()
b = open(sys.argv[2], "rb").read()
if len(a) != len(b):
    print("the fingerprints are %d and %d bytes long" % (len(a), len(b)))
    sys.exit(1)
blocks = [i // 8 for i in range(0, len(a), 8) if a[i:i + 8] != b[i:i + 8]]
shown = " ".join("0x%08x" % (n * 0x10000) for n in blocks[:12])
print("%d of %d blocks differ%s%s" % (len(blocks), len(a) // 8, ": " + shown if blocks else "",
                                      " ..." if len(blocks) > 12 else ""))
sys.exit(1 if blocks else 0)
