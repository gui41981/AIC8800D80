#!/usr/bin/env python3
"""Preserve synchronous confirmation semantics without polling the command queue."""
from pathlib import Path
import sys
import re

root = Path(sys.argv[1])
header = root / "rwnx_cmds.h"
source = root / "rwnx_cmds.c"
h = header.read_text()
c = source.read_text()

def once(text, old, new, label):
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"{label}: expected one match, found {count}")
    return text.replace(old, new, 1)

h = once(h, "#include <linux/spinlock.h>",
         "#include <linux/spinlock.h>\n#include <linux/wait.h>",
         "waitqueue include")
h = once(h, "    struct list_head cmds;\n",
         "    struct list_head cmds;\n    wait_queue_head_t queue_empty_wait;\n",
         "queue-empty waitqueue field")
c = once(c, "    spin_lock_init(&cmd_mgr->lock);\n",
         "    spin_lock_init(&cmd_mgr->lock);\n    init_waitqueue_head(&cmd_mgr->queue_empty_wait);\n",
         "queue-empty waitqueue initialization")

start = c.index("static int cmd_mgr_queue(struct rwnx_cmd_mgr *cmd_mgr, struct rwnx_cmd *cmd)")
end = c.index("static int cmd_mgr_llind(", start)
queue = c[start:end]
queue = queue.replace("    bool defer_push = false;\n    int tx_ret;\n", "    bool defer_push = false;\n    int tx_ret;\n    bool queue_waiter = false;\n", 1)
old = """    spin_lock_bh(&cmd_mgr->lock);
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
new = """    /*
     * A caller-owned confirmation buffer (for example sm_connect_cfm on
     * rwnx_cfg80211_connect's stack) is valid only until this function
     * returns. Keep the original synchronous contract: wait for all older
     * commands to leave the queue before inserting this command.
     */
    for (;;) {
        if (cmd->e2a_msg != NULL) {
            if (in_atomic() || irqs_disabled()) {
                cmd->result = -EWOULDBLOCK;
                return -EWOULDBLOCK;
            }
            if (!queue_waiter) {
                atomic_inc(&cmd_mgr->active_waiters);
                queue_waiter = true;
            }
            wait_event(cmd_mgr->queue_empty_wait,
                       READ_ONCE(cmd_mgr->queue_sz) == 0 ||
                       READ_ONCE(cmd_mgr->state) != RWNX_CMD_MGR_STATE_INITED);
        }

        spin_lock_bh(&cmd_mgr->lock);
        if (cmd_mgr->state != RWNX_CMD_MGR_STATE_INITED) {
            printk(KERN_CRIT "cmd queue is shutting down\\n");
            cmd->result = -ESHUTDOWN;
            spin_unlock_bh(&cmd_mgr->lock);
            if (queue_waiter)
                cmd_mgr_waiter_put(cmd_mgr);
            return -ESHUTDOWN;
        }
        if (cmd->e2a_msg == NULL || list_empty(&cmd_mgr->cmds)) {
            if (queue_waiter)
                cmd_mgr_waiter_put(cmd_mgr);
            break;
        }
        spin_unlock_bh(&cmd_mgr->lock);
    }

"""
if queue.count(old) != 1:
    raise SystemExit("Expected r41 queue preamble not found exactly once")
queue = queue.replace(old, new, 1)
if "cmd->e2a_msg != NULL && !list_empty(&cmd_mgr->cmds)" in queue:
    raise SystemExit("Premature confirmation deferral remains")
c = c[:start] + queue + c[end:]

# Brace guarded decrements first; the following wakeup block belongs to that
# queue-removal operation and must not be visually mistaken for an if body.
guarded = re.compile(
    r"(?m)^([ \t]*)if \(cmd_mgr->queue_sz > 0\)\n([ \t]*)cmd_mgr->queue_sz--;"
)
c, guarded_count = guarded.subn(
    lambda match: (
        f"{match.group(1)}if (cmd_mgr->queue_sz > 0) {{\n"
        f"{match.group(2)}cmd_mgr->queue_sz--;\n"
        f"{match.group(1)}}}"
    ),
    c,
)
if guarded_count < 1:
    raise SystemExit("No guarded queue-size decrement was found to brace")

# Every queue removal wakes synchronous confirmation senders when the queue
# becomes empty. Keep the notification inside the same critical section.
decrement = re.compile(r"(?m)^([ \t]*)cmd_mgr->queue_sz--;[ \t]*$")
def add_empty_wakeup(match):
    indent = match.group(1)
    return (
        f"{indent}cmd_mgr->queue_sz--;\n"
        f"{indent}if (cmd_mgr->queue_sz == 0) {{\n"
        f"{indent}    wake_up_all(&cmd_mgr->queue_empty_wait);\n"
        f"{indent}}}"
    )

c, count = decrement.subn(add_empty_wakeup, c)
if count < 3:
    raise SystemExit(f"Expected at least three queue removal paths, found {count}")
if re.search(r"(?m)^[ \t]*if \(cmd_mgr->queue_sz > 0\)\n[ \t]*cmd_mgr->queue_sz--;", c):
    raise SystemExit("An unbraced queue-size decrement remains")

needle = "cmd_mgr->state = RWNX_CMD_MGR_STATE_DEINIT;"
if needle in c:
    c = c.replace(needle, needle + "\n        wake_up_all(&cmd_mgr->queue_empty_wait);")

# A command timeout also changes the manager state and must release waiters.
needle = "cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;"
if needle in c:
    c = c.replace(needle, needle + "\n                wake_up_all(&cmd_mgr->queue_empty_wait);")

if "wait_event(cmd_mgr->queue_empty_wait" not in c:
    raise SystemExit("Synchronous wait was not installed")
if "wake_up_all(&cmd_mgr->queue_empty_wait);" not in c:
    raise SystemExit("Queue-empty wakeups were not installed")
if "mdelay(10);" in queue or "msleep(50);" in queue:
    raise SystemExit("Polling remains in the command queue path")

header.write_text(h)
source.write_text(c)
