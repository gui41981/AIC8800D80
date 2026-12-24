#!/usr/bin/env python3
"""Propagate FDRV command transport errors through both command-manager paths."""
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()
queue_sig = "static int cmd_mgr_queue(struct rwnx_cmd_mgr *cmd_mgr, struct rwnx_cmd *cmd)"
worker_sig = "void cmd_mgr_task_process(struct work_struct *work)"

def function_region(text, signature, next_signature):
    start = text.index(signature)
    end = text.index(next_signature, start)
    return start, end, text[start:end]

q_start, q_end, queue = function_region(
    source, queue_sig, "/**\n *\n */\nstatic int cmd_mgr_llind"
)
w_start, w_end, worker = function_region(
    source, worker_sig, "static int cmd_mgr_run_callback"
)

if queue.count("aicwf_set_cmd_tx(") != 2 or worker.count("aicwf_set_cmd_tx(") != 2:
    raise SystemExit("Unexpected FDRV command TX call-site count")
if "tx_ret = aicwf_set_cmd_tx(" in source:
    raise SystemExit("FDRV TX error propagation already applied")

if queue.count("    u8_l empty = 0;") != 1:
    raise SystemExit("Unexpected immediate command queue declarations")
queue = queue.replace(
    "    u8_l empty = 0;", "    u8_l empty = 0;\n    int tx_ret;", 1
)
queue = queue.replace("aicwf_set_cmd_tx(", "tx_ret = aicwf_set_cmd_tx(")
queue_marker = "\t\tkfree(cmd->a2e_msg);"
if queue.count(queue_marker) != 1:
    raise SystemExit("Unexpected immediate command-message release")
queue = queue.replace(queue_marker, queue_marker + """
        if (tx_ret) {
            spin_lock_bh(&cmd_mgr->lock);
            list_del(&cmd->list);
            cmd_mgr->queue_sz--;
            if (cmd_mgr->queue_sz == 0) {
#ifdef AICWF_SDIO_SUPPORT
                rwnx_wakeup_unlock(sdiodev->rwnx_hw->ws_tx);
#else
                rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
#endif
            }
            spin_unlock_bh(&cmd_mgr->lock);
            return tx_ret;
        }""", 1)

if worker.count("    unsigned long tout;") != 1:
    raise SystemExit("Unexpected deferred command worker declarations")
worker = worker.replace(
    "    unsigned long tout;", "    unsigned long tout;\n    int tx_ret;", 1
)
worker = worker.replace("aicwf_set_cmd_tx(", "tx_ret = aicwf_set_cmd_tx(")
worker_marker = "            kfree(next->a2e_msg);"
if worker.count(worker_marker) != 1:
    raise SystemExit("Unexpected deferred command-message release")
worker = worker.replace(worker_marker, worker_marker + """
            if (tx_ret && !(next->flags & RWNX_CMD_FLAG_NONBLOCK)) {
                next->result = tx_ret;
                next->flags |= RWNX_CMD_FLAG_DONE;
                complete(&next->complete);
            }""", 1)

source = source[:q_start] + queue + source[q_end:]
w_start = source.index(worker_sig)
w_end = source.index("static int cmd_mgr_run_callback", w_start)
source = source[:w_start] + worker + source[w_end:]

if source.count("tx_ret = aicwf_set_cmd_tx(") != 4:
    raise SystemExit("TX return-value propagation verification failed")
if "list_del(&cmd->list);" not in queue or "return tx_ret;" not in queue:
    raise SystemExit("Immediate TX failure cleanup verification failed")
if "next->result = tx_ret;" not in worker or "complete(&next->complete);" not in worker:
    raise SystemExit("Deferred TX failure completion verification failed")

# The unconfirmed FDRV path also sends directly from rwnx_send_msg().
# Its caller already frees cmd on a non-zero ret and returns that ret.
const_msg_tx = path.with_name("rwnx_msg_tx.c")
msg_source = const_msg_tx.read_text()
# The SDIO branch still submits directly here.  The USB branch was
# moved to cmd_mgr_queue_force_defer() by fix-atomic-mesh-cmd-tx.patch,
# so there must no longer be a direct USB transport call at this site.
transport = "sdiodev"
old = (
    f"        aicwf_set_cmd_tx((void *)(rwnx_hw->{transport}), "
    "cmd->a2e_msg, sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);"
)
new = old.replace("        aicwf_set_cmd_tx(", "        ret = aicwf_set_cmd_tx(", 1)
if msg_source.count(old) != 1:
    raise SystemExit("Unexpected SDIO direct TX call-site count")
msg_source = msg_source.replace(old, new, 1)
if "aicwf_set_cmd_tx((void *)(rwnx_hw->usbdev)" in msg_source:
    raise SystemExit("Unexpected direct USB TX bypasses the deferred command worker")
const_msg_tx.write_text(msg_source)

# The firmware-loader command manager has its own confirmed-command path.
# If the USB submit/completion fails, unlink the pending command before the
# caller frees it; if a confirmation won the race, retain its result.
loader_cmds = path.parent.parent / "aic_load_fw" / "aicbluetooth_cmds.c"
loader_source = loader_cmds.read_text()
loader_call = (
    "        aicwf_set_cmd_tx((void *)(cmd_mgr->usbdev), cmd->a2e_msg, "
    "sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);"
)
loader_replacement = (
    "        int tx_ret = aicwf_set_cmd_tx((void *)(cmd_mgr->usbdev), "
    "cmd->a2e_msg, sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);"
)
if loader_source.count(loader_call) != 1:
    raise SystemExit("Unexpected loader confirmed-command TX call-site count")
loader_source = loader_source.replace(loader_call, loader_replacement, 1)
loader_release = "        kfree(cmd->a2e_msg);"
if loader_source.count(loader_release) != 1:
    raise SystemExit("Unexpected loader command-message release")
loader_error = loader_release + """
        if (tx_ret) {
            spin_lock_bh(&cmd_mgr->lock);
            if (!(cmd->flags & RWNX_CMD_FLAG_DONE)) {
                list_del(&cmd->list);
                cmd_mgr->queue_sz--;
                cmd->result = tx_ret;
            } else {
                tx_ret = cmd->result;
            }
            spin_unlock_bh(&cmd_mgr->lock);
            if (tx_ret)
                return tx_ret;
        }"""
loader_source = loader_source.replace(loader_release, loader_error, 1)
loader_cmds.write_text(loader_source)

if "int tx_ret = aicwf_set_cmd_tx((void *)(cmd_mgr->usbdev)" not in loader_source:
    raise SystemExit("Loader TX return-value propagation verification failed")

path.write_text(source)
