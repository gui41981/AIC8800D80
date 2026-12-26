#!/usr/bin/env python3
"""Defer AIC USB RX URB replenishment out of completion/atomic context.

This transformation is deliberately source- and count-checked. It is safe to
rerun: an already transformed source is accepted only when every expected
callback contains the exact number of deferred refill requests.
"""
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()

def transform_function(source: str, start_marker: str, end_marker: str,
                       direct_call: str, expected: int, deferred_call: str,
                       existing_deferred: int) -> str:
    start = source.find(start_marker)
    if start < 0:
        raise SystemExit(f"FAIL: missing callback marker: {start_marker}")
    end = source.find(end_marker, start + len(start_marker))
    if end < 0:
        raise SystemExit(f"FAIL: missing callback terminator: {end_marker}")
    body = source[start:end]
    direct = body.count(direct_call)
    deferred = body.count(deferred_call)
    if direct == expected and deferred == existing_deferred:
        body = body.replace(direct_call, deferred_call)
    elif direct == 0 and deferred == expected + existing_deferred:
        pass
    else:
        raise SystemExit(
            f"FAIL: unexpected refill calls in {start_marker!r}: "
            f"direct={direct}, deferred={deferred}, expected={expected}"
        )
    return source[:start] + body + source[end:]

source = transform_function(
    source,
    "static void aicwf_usb_rx_complete(struct urb *urb)\n{",
    "\n#else\nstatic void aicwf_usb_rx_complete(struct urb *urb)",
    "aicwf_usb_rx_submit_all_urb_(usb_dev);",
    4,
    "schedule_work(&usb_dev->rx_urb_work);",
    1,
)
source = transform_function(
    source,
    "static void aicwf_usb_msg_rx_complete(struct urb *urb)\n{",
    "\n#endif\n\n#ifdef CONFIG_PREALLOC_RX_SKB",
    "aicwf_usb_msg_rx_submit_all_urb_(usb_dev);",
    6,
    "schedule_work(&usb_dev->msg_rx_urb_work);",
    3,
)
path.write_text(source)
