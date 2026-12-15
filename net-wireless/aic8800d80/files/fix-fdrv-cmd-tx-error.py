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

q_start, q_end, queue = function_region(source, queue_sig, "/**\n *\n */\nstatic int cmd_mgr_llind")
w_start, w_end, worker = function_region(source, worker_sig, "static int cmd_mgr_run_callback")

if queue.count("aicwf_set_cmd_tx(") != 2 or worker.count("aicwf_set_cmd_tx(") != 2:
    raise SystemExit("Unexpected FDRV command TX call-site count")

queue = queue.replace("    u8_l empty = 0;", "    u8_l empty = 0;\n    int tx_ret;", 1)
queue = queue.replace("aicwf_set_cmd_tx(", "tx_ret = aicwf_set_cmd_tx(")
queue_marker = "\t\tkfree(cmd->a2e_msg);"
if queue.count(queue_marker) != 1:
    raise SystemExit("Unexpected immediate command-message release")
queue = queue.replace(queue_marker, queue_marker + """
        if (tx_ret && (cmd->flags & RWNX_CMD_FLAG_NONBLOCK)) {
            spin_lock_bh(&cmd_mgr->lock);
            list_del(&cmd->list);
            cmd_mgr->queue_sz--;
            if (cmd_mgr->queue_sz == 0)
                rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
            spin_unlock_bh(&cmd_mgr->lock);
            rwnx_cmd_free(cmd);
            return tx_ret;
        }
        if (tx_ret) {
            cmd->result = tx_ret;
            cmd->flags |= RWNX_CMD_FLAG_DONE;
            complete(&cmd->complete);
            ret = tx_ret;
        }""", 1)

worker = worker.replace("    unsigned long tout;", "    unsigned long tout;\n    int tx_ret;", 1)
worker = worker.replace("aicwf_set_cmd_tx(", "tx_ret = aicwf_set_cmd_tx(")
worker_marker = "            kfree(next->a2e_msg);"
if worker.count(worker_marker) != 1:
    raise SystemExit("Unexpected deferred command-message release")
worker = worker.replace(worker_marker, worker_marker + """
            if (tx_ret && (next->flags & RWNX_CMD_FLAG_NONBLOCK)) {
                spin_lock_bh(&cmd_mgr->lock);
                list_del(&next->list);
                cmd_mgr->queue_sz--;
                if (cmd_mgr->queue_sz == 0)
                    rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
                spin_unlock_bh(&cmd_mgr->lock);
                rwnx_cmd_free(next);
                continue;
            }
            if (tx_ret) {
                next->result = tx_ret;
                next->flags |= RWNX_CMD_FLAG_DONE;
                complete(&next->complete);
            }""", 1)

source = source[:q_start] + queue + source[q_end:]
# Recompute worker offsets after replacing the earlier function.
w_start = source.index(worker_sig)
w_end = source.index("static int cmd_mgr_run_callback", w_start)
source = source[:w_start] + worker + source[w_end:]

if source.count("tx_ret = aicwf_set_cmd_tx(") != 4:
    raise SystemExit("TX return-value propagation verification failed")
if "cmd->result = tx_ret;" not in source or "next->result = tx_ret;" not in source:
    raise SystemExit("TX error result propagation verification failed")
path.write_text(source)
