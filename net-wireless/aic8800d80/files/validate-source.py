#!/usr/bin/env python3
"""Source-level invariants for the prepared AIC8800D80 driver tree."""
from pathlib import Path
import sys

if len(sys.argv) != 2:
    raise SystemExit("usage: validate-source.py <prepared-source-tree>")

src = Path(sys.argv[1])
root = src / "src/USB/driver_fw/drivers/aic8800/aic8800_fdrv"
loader_root = src / "src/USB/driver_fw/drivers/aic8800/aic_load_fw"

def read(path):
    p = src / path
    if not p.is_file():
        raise AssertionError(f"required source file missing: {p}")
    return p.read_text()

def require(condition, message):
    if not condition:
        raise AssertionError(message)

txrx = (root / "aicwf_txrxif.c").read_text()
usb = (root / "aicwf_usb.c").read_text()
usb_h = (root / "aicwf_usb.h").read_text()
main = (root / "rwnx_main.c").read_text()
rx = (root / "rwnx_rx.c").read_text()
irqs = (root / "rwnx_irqs.c").read_text()
defs = (root / "rwnx_defs.h").read_text()
msg_tx = (root / "rwnx_msg_tx.c").read_text()
msg_rx = (root / "rwnx_msg_rx.c").read_text()
cmds = (root / "rwnx_cmds.c").read_text()
host = (root / "usb_host.c").read_text()
loader_usb = (loader_root / "aicwf_usb.c").read_text()
loader_rx = (loader_root / "aic_txrxif.c").read_text()
wifi_make = (src / "src/USB/driver_fw/drivers/aic8800/Makefile").read_text()
fdrv_make = (root / "Makefile").read_text()
loader_make = (loader_root / "Makefile").read_text()
bt_make = (src / "src/USB/driver_fw/drivers/aic_btusb/Makefile").read_text()

# USB teardown: stop RX delivery before platform teardown, release RX state after.
start = txrx.index("void aicwf_bus_deinit(")
end = txrx.index("void aicwf_frame_tx(", start)
bus_deinit = txrx[start:end]
stop = bus_deinit.index("aicwf_usb_stop_rx(usb);")
platform = bus_deinit.index("rwnx_platform_deinit(usb->rwnx_hw);")
release = bus_deinit.index("aicwf_rx_release(usb->rx_priv);")
require(stop < platform < release, "USB RX stop/platform teardown/release order is unsafe")

# Stop submissions, close readiness gates, cancel URBs, then stop RX workers.
start = usb.index("void aicwf_usb_stop_rx(")
end = usb.index("static void aicwf_usb_deinit(", start)
stop_rx = usb[start:end]
ordered = [
    "aicwf_bus_stop(usb->bus_if);",
    "smp_store_release(&usb->platform_ready, false);",
    "smp_store_release(&usb->msg_ready, false);",
    "aicwf_usb_cancel_all_urbs(usb);",
    "aicwf_rx_stop(usb->rx_priv);",
]
positions = [stop_rx.index(item) for item in ordered]
require(positions == sorted(positions), "USB RX stop sequence is out of order")
require("cancel_work_sync(&usbdev->rx_urb_work)" in usb, "RX refill work is not drained")
require("cancel_work_sync(&usbdev->msg_rx_urb_work)" in usb, "message refill work is not drained")

# Publish RX readiness only after the platform exists.
require("smp_store_release(&usbdev->platform_ready, true);" in host,
        "platform readiness is not published after initialization")
require("aicwf_usb_platform_ready(rx_priv_tmp->usbdev)" in rx,
        "early data indications are not gated")
require("aicwf_usb_msg_ready(usb)" in txrx,
        "early command confirmations are not gated")
require("bool platform_ready;" in usb_h and "bool msg_ready;" in usb_h,
        "USB readiness state is missing")

# Protect the main tasklet from firmware indications before TX state is initialized.
require("bool task_ready;" in defs, "tasklet readiness state is missing")
require("if (!smp_load_acquire(&rwnx_hw->task_ready))" in irqs,
        "tasklet handler does not check readiness")
tasklet_init = main.index("tasklet_init(&rwnx_hw->task")
hw_publish = main.index("rwnx_plat->usbdev->rwnx_hw = rwnx_hw")
tx_lock = main.index("spin_lock_init(&rwnx_hw->tx_lock)")
task_ready = main.index("smp_store_release(&rwnx_hw->task_ready, true)")
require(tasklet_init < hw_publish < tx_lock < task_ready,
        "tasklet publication precedes required TX initialization")
msg_ready = main.index("smp_store_release(&rwnx_hw->usbdev->msg_ready, true)")
ic_init = main.index("rwnx_ic_system_init(rwnx_hw)")
require(msg_ready < ic_init, "command RX is enabled before command setup")

# Distribution-neutral build selection maps to the historical C preprocessor define.
require("CONFIG_PLATFORM_GENERIC ?= y" in wifi_make, "generic Linux build option is missing from Wi-Fi parent")
require("export CONFIG_PLATFORM_UBUNTU = y" in wifi_make and "export CONFIG_PLATFORM_UBUNTU = n" in wifi_make,
        "Wi-Fi parent does not map generic selection to the legacy platform define")
require("CONFIG_PLATFORM_GENERIC ?= y" in fdrv_make and "CONFIG_PLATFORM_GENERIC ?= y" in loader_make,
        "FDRV/loader Makefiles do not expose the generic build option")
require("CONFIG_PLATFORM_GENERIC ?= y" in bt_make, "Bluetooth Makefile does not expose the generic build option")

# Firmware-loader bulk IN requests must not exceed skb tailroom after packet rounding.
start = loader_usb.index("static int aicwf_usb_submit_rx_urb(")
end = loader_usb.index("static void aicwf_usb_rx_submit_all_urb(", start)
submit = loader_usb[start:end]
require("round_down(skb_tailroom(skb), 1024)" in submit,
        "firmware-loader bulk IN length is not packet aligned")
require("skb_tailroom(skb), aicwf_usb_rx_complete" not in submit,
        "unbounded skb tailroom is still submitted to USB")

# RX and TX confirmation lengths are checked before parsing.
require("pkt_len > buffer->len - RX_HWHRD_LEN" in txrx,
        "FDRV RX frame length is not bounded")
require("ipc->param_len <= aggr_len - offsetof(struct ipc_e2a_msg, param)" in txrx,
        "aggregated IPC parameter length is not bounded")
require("aggr_len == 8" in txrx, "TX confirmation minimum length is not checked")
require(r"invalid TX confirmation length %u (expected 8)\n" in txrx,
        "invalid TX confirmation diagnostic is missing")
require("msg->param_len > pkt_len - offsetof(struct ipc_e2a_msg, param)" in loader_rx,
        "firmware-loader IPC parameter length is not bounded")
require("sizeof(msg->param)" not in loader_rx,
        "firmware-loader still validates against a fixed array size")
require("rwnx_rx_handle_msg(rx_priv->usbdev, msg);" in loader_rx,
        "firmware-loader RX does not use the USB-aware message handler")
require("msg->param_len < offsetof(struct scanu_result_ind, payload)" in msg_rx,
        "SCANU payload minimum length is not checked")
require("ind->length > msg->param_len - offsetof(struct scanu_result_ind, payload)" in msg_rx,
        "SCANU result payload length is not bounded")
require("ind->length < offsetof(struct ieee80211_mgmt, u.probe_resp.variable)" in msg_rx,
        "probe response minimum length is not checked")

# WPS PBC/PIN are user-space WSC flows: preserve the complete IE path to and from firmware.
connect_start = main.index("static int rwnx_cfg80211_connect(")
connect_end = main.index("static int rwnx_cfg80211_disconnect(", connect_start)
connect = main[connect_start:connect_end]
require("rwnx_send_sm_connect_req(rwnx_hw, rwnx_vif, sme, &sm_connect_cfm)" in connect,
        "cfg80211 connect does not send the supplicant request")
require("sme->ie_len > sizeof(req->ie_buf)" in msg_tx, "WSC IE buffer length is not checked")
require("memcpy(req->ie_buf, sme->ie, sme->ie_len)" in msg_tx, "supplicant/WSC IE is not copied to firmware")
require("req->ie_len = sme->ie_len" in msg_tx, "supplicant/WSC IE length is not sent")
require("req_ie = (const u8 *)ind->assoc_ie_buf;" in msg_rx, "association request IE is not recovered")
require("rsp_ie = req_ie + ind->assoc_req_ie_len;" in msg_rx, "association response IE offset is not recovered")
require("cfg80211_connect_result(dev, (const u8 *)ind->bssid.array, req_ie," in msg_rx,
        "association IEs are not returned to cfg80211")
require("ind->assoc_req_ie_len, rsp_ie," in msg_rx and "ind->assoc_rsp_ie_len" in msg_rx,
        "association IE lengths are not returned to cfg80211")

# A duplicate connection request must not be reported as a successful connection.
guard = connect.index("RWNX_DRV_STATUS_DISCONNECTING")
guard_end = connect.index("\n\t}", guard)
require("return -EBUSY;" in connect[guard:guard_end], "duplicate connect request is not rejected")
require("return 0;" not in connect[guard:guard_end], "duplicate connect request is falsely acknowledged")
send = connect.index("error = rwnx_send_sm_connect_req(")
rollback = connect.index("rwnx_set_conn_state(", send)
failure_return = connect.index("return error;", rollback)
require(send < rollback < failure_return, "failed firmware submission does not restore connection state")
require("rwnx_vif->sta.is_roam ? RWNX_DRV_STATUS_CONNECTED : RWNX_DRV_STATUS_DISCONNECTED"
        in connect[rollback:failure_return], "connection rollback does not preserve roam state")

# Command manager must preserve synchronous ownership and serialize deferred transport.
send_start = msg_tx.index("static int rwnx_send_msg(struct")
send_end = msg_tx.index("\n\nstatic int rwnx_send_msg1(", send_start)
send_fn = msg_tx[send_start:send_end]
require("cmd->flags |= RWNX_CMD_FLAG_NONBLOCK;" in send_fn, "command send is not deferred")
require("ret = cmd_mgr_queue_force_defer(rwnx_hw->cmd_mgr, cmd);" in send_fn,
        "command send bypasses the command manager")
require("aicwf_set_cmd_tx((void *)(rwnx_hw->usbdev)" not in send_fn,
        "command send bypasses serialized USB transport")
require("#ifdef AICWF_SDIO_SUPPORT" in send_fn, "SDIO transport path was removed")
require("if (reqcfm && ret)" in send_fn, "synchronous confirmation ownership is not handled")
require("rwnx_msg_free(rwnx_hw, msg_params);" in send_fn and "rwnx_cmd_free(cmd);" in send_fn,
        "command send cleanup is incomplete")
require("kfree(cmd->a2e_msg);" in cmds, "command-owned message buffer is not freed")

# Scan state must recover without discarding a live request on a busy retry.
scan_start = main.index("static int rwnx_cfg80211_scan")
scan_end = main.index("\nstatic ", scan_start + 1)
scan = main[scan_start:scan_end]
require("rwnx_hw->scan_request = NULL;" in scan and "rwnx_hw->scanning = 0;" in scan,
        "scan completion does not clear scan state")
busy_start = scan.index("if (rwnx_hw->scanning)")
brace_start = scan.index("{", busy_start)
depth = 0
for pos in range(brace_start, len(scan)):
    if scan[pos] == "{":
        depth += 1
    elif scan[pos] == "}":
        depth -= 1
        if depth == 0:
            busy_branch = scan[brace_start:pos + 1]
            break
else:
    raise AssertionError("unterminated stale-scan branch")
require("if (rwnx_hw->scan_request)" in busy_branch and "return -EBUSY;" in busy_branch,
        "busy scan branch does not reject a duplicate request")
require("rwnx_hw->scan_request = NULL;" not in busy_branch,
        "busy scan branch destroys the active request")
require("rwnx_hw->scanning = 0;" in busy_branch, "busy scan state is not recovered")

# Vendor WEXT handlers are incomplete; cfg80211 supplies the compatibility layer.
require("aicwf_set_wireless_ext(ndev, rwnx_hw);" not in main,
        "incomplete vendor WEXT registration remains active")
require("ndev->wireless_handlers =" not in main, "vendor WEXT handler table remains active")
require('#include "aicwf_wext_linux.h"' not in main, "vendor WEXT header remains active")

print("AIC8800 source invariants verified: USB lifecycle, bounds, WPS IE, connection state, commands and scan state")
