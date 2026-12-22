#!/usr/bin/env python3
"""Fix command-manager timeout ownership and synchronize immediate waiters at teardown."""
from pathlib import Path
import sys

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

h = once(h, '#include <linux/spinlock.h>',
         '#include <linux/spinlock.h>\n#include <linux/atomic.h>\n#include <linux/wait.h>',
         "command-manager includes")
h = once(h, '    struct list_head cmds;\n',
         '    struct list_head cmds;\n'
         '    atomic_t active_waiters;\n'
         '    wait_queue_head_t active_waiters_wait;\n',
         "command-manager waiter fields")

helper = '''
static void cmd_mgr_waiter_put(struct rwnx_cmd_mgr *cmd_mgr)
{
    if (atomic_dec_and_test(&cmd_mgr->active_waiters))
        wake_up_all(&cmd_mgr->active_waiters_wait);
}

'''
c = once(c, 'int cmd_mgr_queue_force_defer(struct rwnx_cmd_mgr *cmd_mgr, struct rwnx_cmd *cmd)\n',
         helper + 'int cmd_mgr_queue_force_defer(struct rwnx_cmd_mgr *cmd_mgr, struct rwnx_cmd *cmd)\n',
         "waiter release helper")

c = once(c, '    spin_lock_init(&cmd_mgr->lock);\n',
         '    spin_lock_init(&cmd_mgr->lock);\n'
         '    atomic_set(&cmd_mgr->active_waiters, 0);\n'
         '    init_waitqueue_head(&cmd_mgr->active_waiters_wait);\n',
         "waiter initialization")

# Immediate, non-deferred blocking commands are owned by their caller.
c = once(c, '    if (!defer_push) {\n\t\tspin_unlock_bh(&cmd_mgr->lock);',
         '    if (!defer_push) {\n'
         '        if (!(cmd->flags & RWNX_CMD_FLAG_NONBLOCK))\n'
         '            atomic_inc(&cmd_mgr->active_waiters);\n'
         '\t\tspin_unlock_bh(&cmd_mgr->lock);',
         "immediate waiter registration")

# The TX-error cleanup inserted by fix-fdrv-cmd-tx-error.py must release its waiter.
c = once(c, '            spin_unlock_bh(&cmd_mgr->lock);\n            return tx_ret;\n',
         '            spin_unlock_bh(&cmd_mgr->lock);\n'
         '            if (!(cmd->flags & RWNX_CMD_FLAG_NONBLOCK))\n'
         '                cmd_mgr_waiter_put(cmd_mgr);\n'
         '            return tx_ret;\n',
         "immediate TX-error waiter release")

old_timeout = '''            cmd_dump(cmd);
            spin_lock_bh(&cmd_mgr->lock);
            
            cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
            if (!(cmd->flags & RWNX_CMD_FLAG_DONE)) {
                cmd->result = -ETIMEDOUT;
                cmd_complete(cmd_mgr, cmd);
            }
\t\t\tret = -ETIMEDOUT;
            spin_unlock_bh(&cmd_mgr->lock);'''
new_timeout = '''            cmd_dump(cmd);
            spin_lock_bh(&cmd_mgr->lock);
            if (!(cmd->flags & RWNX_CMD_FLAG_DONE)) {
                if (cmd_mgr->state == RWNX_CMD_MGR_STATE_INITED)
                    cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
                cmd->result = -ETIMEDOUT;
                cmd->flags |= RWNX_CMD_FLAG_DONE;
            }
            ret = cmd->result;
            list_del_init(&cmd->list);
            if (cmd_mgr->queue_sz > 0)
                cmd_mgr->queue_sz--;
            if (cmd_mgr->queue_sz == 0) {
#ifdef AICWF_SDIO_SUPPORT
                rwnx_wakeup_unlock(sdiodev->rwnx_hw->ws_tx);
#else
                rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
#endif
            }
            spin_unlock_bh(&cmd_mgr->lock);
            cmd_mgr_waiter_put(cmd_mgr);
            if (!ret) {
                rwnx_cmd_free(cmd);
                if (!list_empty(&cmd_mgr->cmds) && usbdev->state == USB_UP_ST)
                    WAKE_CMD_WORK(cmd_mgr);
            }'''
c = once(c, old_timeout, new_timeout, "immediate timeout ownership")

# The ordinary completion path must return shutdown/interruption errors to its caller.
c = once(c, '\\t\\t\\tlist_del(&cmd->list);\\n\\t\\t\\tcmd_mgr->queue_sz--;',
         '\\t\\t\\tret = cmd->result;\\n\\t\\t\\tlist_del_init(&cmd->list);\\n\\t\\t\\tcmd_mgr->queue_sz--;',
         "immediate completion result ownership")
c = once(c, '\\t\\t\\trwnx_cmd_free(cmd);//kfree(cmd);AIDEN',
         '\\t\\t\\tif (!ret)\\n\\t\\t\\t\\trwnx_cmd_free(cmd);//kfree(cmd);AIDEN',
         "immediate completion free ownership")
c = once(c, '\\t\\t\\tif (!ret)\\n\\t\\t\\t\\trwnx_cmd_free(cmd);//kfree(cmd);AIDEN\\n            if(!list_empty(&cmd_mgr->cmds) && usbdev->state == USB_UP_ST)',
         '\\t\\t\\tif (!ret)\\n\\t\\t\\t\\trwnx_cmd_free(cmd);//kfree(cmd);AIDEN\\n            cmd_mgr_waiter_put(cmd_mgr);\\n            if(!list_empty(&cmd_mgr->cmds) && usbdev->state == USB_UP_ST)',
         "immediate completion waiter release")

old_worker_timeout = '''                spin_lock_bh(&cmd_mgr->lock);
                //AIDEN  workaround  
                cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
                if (!(next->flags & RWNX_CMD_FLAG_DONE)) {
                    next->result = -ETIMEDOUT;
                    cmd_complete(cmd_mgr, next);
                }
                spin_unlock_bh(&cmd_mgr->lock);'''
new_worker_timeout = '''                spin_lock_bh(&cmd_mgr->lock);
                if (!(next->flags & RWNX_CMD_FLAG_DONE)) {
                    if (cmd_mgr->state == RWNX_CMD_MGR_STATE_INITED)
                        cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
                    next->result = -ETIMEDOUT;
                    next->flags |= RWNX_CMD_FLAG_DONE;
                }
                list_del_init(&next->list);
                if (cmd_mgr->queue_sz > 0)
                    cmd_mgr->queue_sz--;
                if (cmd_mgr->queue_sz == 0) {
#ifdef AICWF_SDIO_SUPPORT
                    rwnx_wakeup_unlock(sdiodev->rwnx_hw->ws_tx);
#else
                    rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
#endif
                }
                spin_unlock_bh(&cmd_mgr->lock);
                rwnx_cmd_free(next);'''
c = once(c, old_worker_timeout, new_worker_timeout, "deferred timeout ownership")

# Teardown must wait until immediate queue callers have unlinked their commands.
c = once(c, '        cancel_work_sync(&cmd_mgr->cmdWork);\n',
         '        cancel_work_sync(&cmd_mgr->cmdWork);\n'
         '        wait_event(cmd_mgr->active_waiters_wait,\n'
         '                   atomic_read(&cmd_mgr->active_waiters) == 0);\n',
         "teardown waiter synchronization")

header.write_text(h)
source.write_text(c)
