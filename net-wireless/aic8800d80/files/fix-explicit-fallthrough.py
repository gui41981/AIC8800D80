#!/usr/bin/env python3
"""Apply compiler-visible annotations to the two intentional P2P switch fallthroughs."""
from pathlib import Path
import sys

if len(sys.argv) != 2:
    raise SystemExit("usage: fix-explicit-fallthrough.py PREPARED_SOURCE")

source = Path(sys.argv[1])
target = source / "src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c"
text = target.read_text()

old = "        // no break"
new = "        fallthrough;"
macro = """#ifndef fallthrough
#if defined(__GNUC__) && __GNUC__ >= 7
#define fallthrough __attribute__((__fallthrough__))
#else
#define fallthrough do { } while (0) /* fall through */
#endif
#endif
"""
anchor = '#include "rwnx_strs.h"\n'

if text.count(old) == 2 and "fallthrough;" not in text:
    if text.count(anchor) != 1:
        raise SystemExit("rwnx_msg_tx.c include anchor is not unique")
    text = text.replace(old, new)
    text = text.replace(anchor, anchor + "\n" + macro, 1)
elif text.count(new) == 2 and macro.strip() in text and old not in text:
    pass
else:
    raise SystemExit(
        "expected exactly two unpatched fallthroughs or the complete idempotent result"
    )

target.write_text(text)
print("Annotated both intentional P2P interface-type fallthroughs")
