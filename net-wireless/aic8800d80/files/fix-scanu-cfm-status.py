#!/usr/bin/env python3
"""Validate SCANU_START_CFM and report firmware scan failures to cfg80211."""

import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
start = source.index("static inline int rwnx_rx_scanu_start_cfm(")
end = source.index("static inline int rwnx_rx_scanu_result_ind", start)
handler = source[start:end]

if "aborted = (cfm->status != 0);" in handler:
    raise SystemExit("SCANU_START_CFM status guard is already present")

pattern = re.compile(
    r"(#if LINUX_VERSION_CODE >= KERNEL_VERSION\(4, 8, 0\)\n"
    r"\s*struct cfg80211_scan_info info = \{\n"
    r"\s*\.aborted = false,\n"
    r"\s*\};\n"
    r"#endif\n)"
    r"(\s*RWNX_DBG\(RWNX_FN_ENTRY_STR\);)"
)
match = pattern.search(handler)
if not match:
    raise SystemExit("cannot locate SCANU_START_CFM cfg80211 declaration block")

declarations = (
    "    struct scanu_start_cfm *cfm = (struct scanu_start_cfm *)msg->param;\n"
    "    bool aborted;\n\n"
)
handler = (
    handler[:match.start()]
    + match.group(1)
    + "\n"
    + declarations
    + match.group(2)
    + handler[match.end():]
)

debug_line = "    RWNX_DBG(RWNX_FN_ENTRY_STR);\n"
if handler.count(debug_line) != 1:
    raise SystemExit("cannot uniquely locate SCANU_START_CFM entry point")

validation = (
    "\n"
    "    /* Do not report a failed firmware scan as a successful empty scan. */\n"
    "    if (msg->param_len < sizeof(*cfm)) {\n"
    "        AICWFDBG(LOGERROR, \"%s: short SCANU_START_CFM (%u bytes)\\n\",\n"
    "                 __func__, msg->param_len);\n"
    "        aborted = true;\n"
    "    } else {\n"
    "        aborted = (cfm->status != 0);\n"
    "    }\n"
)
handler = handler.replace(debug_line, debug_line + validation, 1)

modern_call = "        cfg80211_scan_done(rwnx_hw->scan_request, &info);"
legacy_call = "        cfg80211_scan_done(rwnx_hw->scan_request, false);"
if handler.count(modern_call) != 1 or handler.count(legacy_call) != 1:
    raise SystemExit("cannot uniquely locate both cfg80211 scan completion calls")

handler = handler.replace(
    modern_call,
    "        info.aborted = aborted;\n" + modern_call,
    1,
)
handler = handler.replace(
    legacy_call,
    "        cfg80211_scan_done(rwnx_hw->scan_request, aborted);",
    1,
)

source = source[:start] + handler + source[end:]

# The putbss label is only targeted by Wireless Extensions goto sites.
# Keep cfg80211_put_bss() unconditional, but guard the label itself.
result_start = source.index("static inline int rwnx_rx_scanu_result_ind(")
result_end = source.find("\\nstatic ", result_start + 1)
if result_end < 0:
    result_end = len(source)
result_handler = source[result_start:result_end]
label = "\\nputbss:\\n"
if result_handler.count(label) != 1:
    raise SystemExit("cannot uniquely locate scan-result putbss label")
if result_handler.count("goto putbss;") != 2:
    raise SystemExit("unexpected scan-result putbss goto count")
result_handler = result_handler.replace(
    label,
    "\\n#ifdef CONFIG_USE_WIRELESS_EXT\\nputbss:\\n#endif\\n",
    1,
)
source = source[:result_start] + result_handler + source[result_end:]
path.write_text(source)
