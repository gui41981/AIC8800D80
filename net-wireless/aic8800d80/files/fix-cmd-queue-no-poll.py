#!/usr/bin/env python3
"""Replace the FDRV command-manager queue poll with ordered workqueue deferral."""
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()
queue_sig = "static int cmd_mgr_queue(struct rwnx_cmd_mgr *cmd_mgr, struct rwnx_cmd *cmd)"
next_sig = "static int cmd_mgr_llind("

start = source.index(queue_sig)
end = source.index(next_sig, start)
queue = source[start:end]

old_start = queue.index("    bool defer_push = false;")
old_end = queue.index("    #ifndef CONFIG_RWNX_FHOST", old_start)

replacement = """    bool defer_push = false;
    int tx_ret;

    spin_lock_bh(&cmd_mgr->lock);
    if (cmd_mgr->state != RWNX_CMD_MGR_STATE_INITED) {
        printk(KERN_CRIT "cmd queue is shutting down\\n");
        cmd->result = -ESHUTDOWN;
        spin_unlock_bh(&cmd_mgr->lock);
        return -ESHUTDOWN;
    }

    /*
     * Do not poll for an empty queue here. A command with a confirmation
     * buffer must preserve ordering, but it can wait in cmd_wq instead of
     * sleeping (or busy-waiting in softirq context) in its caller.
     */
    if (cmd->e2a_msg != NULL && !list_empty(&cmd_mgr->cmds)) {
        cmd->flags |= RWNX_CMD_FLAG_WAIT_PUSH;
        defer_push = true;
    }

"""

if "u8_l empty = 0;" not in queue[old_start:old_end]:
    raise SystemExit("Unexpected command queue preamble; refusing to patch")
if "mdelay(10);" not in queue[old_start:old_end] or "msleep(50);" not in queue[old_start:old_end]:
    raise SystemExit("Expected command queue polling loop not found")
if "cmd_mgr->state != RWNX_CMD_MGR_STATE_INITED" not in queue[old_start:old_end]:
    raise SystemExit("Shutdown-state guard missing; check ebuild patch order")

queue = queue[:old_start] + replacement + queue[old_end:]
source = source[:start] + queue + source[end:]

if "mdelay(10);" in queue or "msleep(50);" in queue or "u8_l empty = 0;" in queue:
    raise SystemExit("Queue polling code remains after transformation")
if "cmd->flags |= RWNX_CMD_FLAG_WAIT_PUSH;" not in queue:
    raise SystemExit("Ordered workqueue deferral was not installed")

path.write_text(source)
