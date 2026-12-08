EAPI=8

inherit linux-mod-r1

DESCRIPTION="AIC8800D80 USB WLAN driver, firmware loader and Bluetooth ZLP quirk"
HOMEPAGE="https://github.com/shenmintao/aic8800d80"
AIC_COMMIT="2c2e67097016521f21c8916d1b914e21eb24e306"
SRC_URI="https://github.com/shenmintao/aic8800d80/archive/${AIC_COMMIT}.tar.gz -> ${P}.tar.gz"
S="${WORKDIR}/${PN}-${AIC_COMMIT}"

LICENSE="GPL-2"
SLOT="0"
KEYWORDS="amd64"
CONFIG_CHECK="USB CFG80211 BT BT_HCIBTUSB KPROBES"

DEPEND="virtual/linux-sources"

src_unpack() {
    unpack "${P}.tar.gz"
}

aic8800_src_prepare_r2() {
    default

    python3 - "${S}" <<'PYR2' || die "AIC8800D80 source preparation failed"
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])

def file(rel):
    p = root / rel
    if not p.is_file():
        raise SystemExit(f"Missing source file: {rel}")
    return p

def replace_once(text, old, new, description):
    a = text.count(old)
    b = text.count(new)
    if a == 1 and b == 0:
        return text.replace(old, new, 1)
    if a == 0 and b == 1:
        return text
    raise SystemExit(
        f"{description}: unexpected state (original={a}, patched={b})"
    )

def replace_lines(text, pattern, replacement, expected, description):
    matches = list(re.finditer(pattern, text, re.M))
    if len(matches) == expected:
        return re.sub(pattern, replacement, text, count=expected, flags=re.M)
    if not matches:
        check = list(re.finditer(replacement, text, re.M))
        if len(check) == expected:
            return text
    raise SystemExit(f"{description}: expected {expected} matching lines, got {len(matches)}")

# USB worker scheduling: disable forced real-time priority.
mk = file("drivers/aic8800/aic8800_fdrv/Makefile")
s = mk.read_text()
s = replace_once(
    s,
    "CONFIG_TXRX_THREAD_PRIO = y",
    "CONFIG_TXRX_THREAD_PRIO = n",
    "USB thread scheduling"
)
mk.write_text(s)

# Remove CPU-1 affinity from both worker threads.
usb = file("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = usb.read_text()
old = "set_cpu_ret = set_cpus_allowed_ptr(current, cpumask_of(1));"
new = "set_cpu_ret = 0;"
old_count = len(re.findall(r"^[ \t]*" + re.escape(old) + r"[ \t]*$", s, re.M))
new_count = len(re.findall(r"^[ \t]*" + re.escape(new) + r"[ \t]*$", s, re.M))

if old_count == 2 and new_count == 0:
    s = re.sub(
        r"^([ \t]*)" + re.escape(old) + r"[ \t]*$",
        r"\g<1>" + new,
        s,
        flags=re.M
    )
elif old_count == 0 and new_count == 2:
    pass
else:
    raise SystemExit(
        f"USB worker affinity: expected two original or patched assignments "
        f"(original={old_count}, patched={new_count})"
    )

# Make the D80 PID part of the D81 chip-identification path.
s = replace_once(
    s,
    "}else if(pid == USB_PRODUCT_ID_AIC8800D81 || pid == USB_PRODUCT_ID_AIC8800D41",
    "}else if(pid == USB_PRODUCT_ID_AIC8800D80 || pid == USB_PRODUCT_ID_AIC8800D81 || pid == USB_PRODUCT_ID_AIC8800D41",
    "D80 chip identification"
)

# Register D80 in both conditional branches of the USB header.
hdr = file("drivers/aic8800/aic8800_fdrv/aicwf_usb.h")
h = hdr.read_text()
d80_define = "#define USB_PRODUCT_ID_AIC8800D80       0x8d80"
d80_count = len(re.findall(r"^" + re.escape(d80_define) + r"$", h, re.M))

if d80_count == 0:
    h, count = re.subn(
        r"^(#define USB_PRODUCT_ID_AIC8800D81[ \t]+0x8d81)$",
        r"\1\n" + d80_define,
        h,
        flags=re.M
    )
    if count != 2:
        raise SystemExit(f"D80 header insertion: expected 2 D81 definitions, got {count}")
elif d80_count != 2:
    raise SystemExit(f"D80 header: expected 2 definitions, got {d80_count}")

if len(re.findall(r"^" + re.escape(d80_define) + r"$", h, re.M)) != 2:
    raise SystemExit("D80 header definitions failed verification")
hdr.write_text(h)

# Add the D80 USB interface entry.
usb_entry = "{USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_PRODUCT_ID_AIC8800D80, 0xff, 0xff, 0xff)},"
s = replace_once(
    s,
    "{USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_PRODUCT_ID_AIC8800D81, 0xff, 0xff, 0xff)},",
    "{USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_PRODUCT_ID_AIC8800D81, 0xff, 0xff, 0xff)},\n    " + usb_entry,
    "D80 Wi-Fi USB interface"
)
if s.count(usb_entry) != 1:
    raise SystemExit("D80 Wi-Fi USB interface verification failed")
usb.write_text(s)

# Bluetooth: correct the vendor ID.
quirk = file("drivers/aic8800/aic_zlp_quirk/aic_zlp_quirk.c")
s = quirk.read_text()
s = replace_once(
    s,
    "#define AIC_USB_VENDOR_ID\t0x368b",
    "#define AIC_USB_VENDOR_ID\t0xa69c",
    "Bluetooth vendor ID"
)

# Update the diagnostic strings and module alias.
for old_string, new_string, description in (
    ("368b:8d81", "a69c:8d81", "Bluetooth diagnostic vendor strings"),
    ("usb:v368Bp8D81", "usb:va69cp8D81", "Bluetooth D81 module alias"),
):
    if old_string in s:
        s = s.replace(old_string, new_string)
    elif new_string not in s:
        raise SystemExit(f"{description}: neither original nor patched text found")

# Accept both D80 and D81 in the Bluetooth quirk.
s = replace_once(
    s,
    "le16_to_cpu(udev->descriptor.idProduct) != AIC_USB_PRODUCT_ID)",
    "(le16_to_cpu(udev->descriptor.idProduct) != 0x8d80 &&\n\t    le16_to_cpu(udev->descriptor.idProduct) != AIC_USB_PRODUCT_ID))",
    "Bluetooth D80 product-ID check"
)

# Add the D80 Bluetooth alias.
alias81 = 'MODULE_ALIAS("usb:va69cp8D81d*dc*dsc*dp*ic*isc*ip*in*");'
alias80 = 'MODULE_ALIAS("usb:va69cp8D80d*dc*dsc*dp*ic*isc*ip*in*");'
if s.count(alias81) == 1 and s.count(alias80) == 0:
    s = s.replace(alias81, alias81 + "\n" + alias80)
elif s.count(alias81) != 1 or s.count(alias80) != 1:
    raise SystemExit("Bluetooth D80/D81 module aliases are inconsistent")

quirk.write_text(s)

# Enable request_firmware() in the driver's root Makefile.
top = file("drivers/aic8800/Makefile")
s = replace_once(
    top.read_text(),
    "export CONFIG_USE_FW_REQUEST = n",
    "export CONFIG_USE_FW_REQUEST = y",
    "root firmware-request setting"
)
top.write_text(s)

print("AIC8800D80 -r2 source changes applied and verified")
PYR2
}

src_install() {
    linux-mod-r1_src_install

    insinto /lib/firmware/aic8800D80
    doins "${S}"/fw/aic8800D80/*
}

src_compile() {
    python3 - "${S}" <<'PYR3' || die "AIC8800D80 RX preallocation patch failed"
import pathlib
import re
import sys

source = pathlib.Path(sys.argv[1]) / "drivers/aic8800/aic_load_fw/aicwf_rx_prealloc.c"
content = source.read_text()

pattern = r"(?m)^([ \t]*)mdelay\(10\);[ \t]*$"
count = len(re.findall(pattern, content))

if count == 1:
    content, changed = re.subn(pattern, "", content, count=1)
    if changed != 1:
        raise SystemExit("Unable to remove RX spinlock busy-wait")
elif count == 0:
    if "mdelay(10);" in content:
        raise SystemExit("Unexpected mdelay(10) occurrence in RX preallocation")
else:
    raise SystemExit(f"Unexpected number of RX mdelay(10) calls: {count}")

source.write_text(content)
print("AIC8800D80: removed mdelay(10) while holding rxbuff_lock")
PYR3

    local -a modlist=(
        "aic_load_fw=kernel/drivers/net/wireless/aic8800:drivers/aic8800:drivers/aic8800/aic_load_fw:modules"
        "aic8800_fdrv=kernel/drivers/net/wireless/aic8800:drivers/aic8800:drivers/aic8800/aic8800_fdrv:modules"
        "aic_zlp_quirk=kernel/drivers/bluetooth/aic8800:drivers/aic8800:drivers/aic8800/aic_zlp_quirk:modules"
    )

    local -a modargs=(
        "KDIR=${KV_OUT_DIR}"
        "KVER=${KV_FULL}"
        "CONFIG_PLATFORM_UBUNTU=y"
        "CONFIG_USE_FW_REQUEST=y"
    )

    linux-mod-r1_src_compile
}

src_prepare() {
    aic8800_src_prepare_r2

    python3 - <<'PY'
from pathlib import Path
import re

# 1. USB RX: remove the three 100 ms delays from URB failure paths.
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = p.read_text()
s, count = re.subn(r"^[ \t]*mdelay\(100\);[ \t]*\n", "", s, flags=re.M)
if count not in (0, 2, 3):
    raise RuntimeError(f"{p}: expected 3 original, 2 with the former external patch, or 0 already-patched USB mdelay(100), found {count}")

# RX message queue overflow: return the buffer to the pool and refill the URB.
def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise RuntimeError(f"{p}: {label}: unexpected source state")

s = replace_once(
    s,
    """            aicwf_dev_skb_free(skb);\n            return;\n        }\n        spin_unlock_irqrestore(&rx_priv->msg_rxqlock, flags);""",
    """            aicwf_dev_skb_free(skb);\n            aicwf_usb_msg_rx_buf_put(usb_dev, usb_buf);\n            aicwf_usb_msg_rx_submit_all_urb_(usb_dev);\n            return;\n        }\n        spin_unlock_irqrestore(&rx_priv->msg_rxqlock, flags);""",
    "message RX overflow recovery"
)

# Propagate usb_submit_urb() failures instead of reporting success.
s = replace_once(
    s,
    """        aicwf_usb_msg_rx_buf_put(usb_dev, usb_buf);\n\n    }\n    return 0;\n}""",
    """        aicwf_usb_msg_rx_buf_put(usb_dev, usb_buf);\n        return ret;\n    }\n    return 0;\n}""",
    "message RX URB submit error propagation"
)

# Stop refill immediately after a failed submit; do not spin on the buffer pool.
s = replace_once(
    s,
    """            if (usb_dev->state != USB_UP_ST)\n                return;""",
    """            return;""",
    "message RX refill failure handling"
)
# Message RX: propagate usb_submit_urb() failures. The original code
# returned success after freeing/requeueing the buffer, so the refill loop
# immediately retried the same buffer.
msg_submit_old = """        aicwf_usb_msg_rx_buf_put(usb_dev, usb_buf);
    }
    return 0;
}"""
msg_submit_new = """        aicwf_usb_msg_rx_buf_put(usb_dev, usb_buf);
        return ret;
    }
    return 0;
}"""
if s.count(msg_submit_old) == 1 and s.count(msg_submit_new) == 0:
    s = s.replace(msg_submit_old, msg_submit_new, 1)
elif s.count(msg_submit_old) == 0 and s.count(msg_submit_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: message RX submit error propagation: unexpected source state")

# Stop message RX refill on the first submit failure. Retrying in this loop
# can immediately recycle the same buffer forever.
msg_refill_old = """        if (aicwf_usb_submit_msg_rx_urb(usb_dev, usb_buf)) {
            AICWFDBG(LOGERROR, "usb msg rx refill fail\\n");
            if (usb_dev->state != USB_UP_ST)
                return;
        }"""
msg_refill_new = """        if (aicwf_usb_submit_msg_rx_urb(usb_dev, usb_buf)) {
            AICWFDBG(LOGERROR, "usb msg rx refill fail\\n");
            return;
        }"""
if s.count(msg_refill_old) == 1 and s.count(msg_refill_new) == 0:
    s = s.replace(msg_refill_old, msg_refill_new, 1)
elif s.count(msg_refill_old) == 0 and s.count(msg_refill_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: message RX refill stop: unexpected source state")

p.write_text(s)

# 2. Command queue: defer behind existing commands using the driver's
#    FIFO worker instead of polling with mdelay/msleep.
p = Path("drivers/aic8800/aic8800_fdrv/rwnx_cmds.c")
s = p.read_text()
pattern = re.compile(
    r"if\s*\(\s*cmd->e2a_msg\s*!=\s*NULL\s*\)\s*\{"
    r"\s*do\s*\{.*?"
    r"\}\s*while\s*\(\s*!empty\s*\)\s*;\s*"
    r"//wait for cmd queue empty\s*"
    r"\}\s*else\s*\{",
    re.S
)
replacement = """if (cmd->e2a_msg != NULL) {
        spin_lock_bh(&cmd_mgr->lock);
        if (cmd_mgr->state == RWNX_CMD_MGR_STATE_CRASHED) {
            AICWFDBG(LOGERROR, "cmd queue crashed\\\\n");
            cmd->result = -EPIPE;
            spin_unlock_bh(&cmd_mgr->lock);
            return -EPIPE;
        }

        empty = list_empty(&cmd_mgr->cmds);
        if (!empty) {
            spin_unlock_bh(&cmd_mgr->lock);
            return cmd_mgr_queue_force_defer(cmd_mgr, cmd);
        }
    } else {"""
if "return cmd_mgr_queue_force_defer(cmd_mgr, cmd);" not in s:
    s, count = pattern.subn(lambda _: replacement, s, count=1)
    if count != 1:
        raise RuntimeError(f"{p}: expected one command queue block, found {count}")
    p.write_text(s)

# 3. Command allocation: use the fixed pool first, then GFP_ATOMIC.
#    Never wait while holding cmd_array_lock.
p = Path("drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c")
s = p.read_text()

if "#include <linux/slab.h>" not in s:
    s = re.sub(r"(^#include .*\n)", r"\1#include <linux/slab.h>\n", s, count=1, flags=re.M)

alloc_pattern = re.compile(
    r"struct rwnx_cmd \*rwnx_cmd_malloc\(void\)\s*\{.*?"
    r"\n\}\s*\n\s*void rwnx_cmd_free\(struct rwnx_cmd \*cmd\)\s*\{.*?"
    r"\n\}",
    re.S
)
alloc_replacement = r"""struct rwnx_cmd *rwnx_cmd_malloc(void)
{
    struct rwnx_cmd *cmd = NULL;
    unsigned long flags = 0;
    int i;

    spin_lock_irqsave(&cmd_array_lock, flags);

    for (i = 0; i < RWNX_CMD_ARRAY_SIZE; i++) {
        if (cmd_array[i].used == 0) {
            cmd = &cmd_array[i];
            cmd_array[i].used = 1;
            AICWFDBG(LOGTRACE, "%s get cmd_array[%d]:%p \r\n",
                     __func__, i, cmd);
            break;
        }
    }

    if (i >= RWNX_CMD_HIGH_WATER_SIZE)
        AICWFDBG(LOGERROR, "%s cmd pool usage high (%d)\r\n", __func__, i);

    spin_unlock_irqrestore(&cmd_array_lock, flags);

    if (!cmd) {
        cmd = kzalloc(sizeof(*cmd), GFP_ATOMIC);
        if (cmd) {
            cmd->array_id = -1;
            cmd->used = 1;
        } else {
            AICWFDBG(LOGERROR, "%s command allocation failed\r\n", __func__);
        }
    }

    return cmd;
}

void rwnx_cmd_free(struct rwnx_cmd *cmd)
{
    unsigned long flags = 0;

    if (!cmd)
        return;

    if (cmd->array_id < 0) {
        kfree(cmd);
        return;
    }

    spin_lock_irqsave(&cmd_array_lock, flags);
    cmd->used = 0;
    cmd->flags = 0;
    AICWFDBG(LOGTRACE, "%s cmd_array[%d]:%p \r\n",
             __func__, cmd->array_id, cmd);
    spin_unlock_irqrestore(&cmd_array_lock, flags);
}"""

if "cmd->array_id = -1;" not in s:
    s, count = alloc_pattern.subn(lambda _: alloc_replacement, s, count=1)
    if count != 1:
        raise RuntimeError(f"{p}: command allocator/free block not found exactly once")

# Check both callers before dereferencing the returned command.
caller_pattern = re.compile(
    r"(?m)^([ \t]*)cmd = rwnx_cmd_malloc\(\);[^\n]*\n"
    r"\1cmd->result"
)
caller_replacement = (
    r"\1cmd = rwnx_cmd_malloc();\n"
    r"\1if (!cmd) {\n"
    r"\1    kfree(msg);\n"
    r"\1    return -ENOMEM;\n"
    r"\1}\n"
    r"\1cmd->result"
)
if s.count("if (!cmd) {") < 2:
    s, count = caller_pattern.subn(lambda m: (
        m.group(1) + "cmd = rwnx_cmd_malloc();\n" +
        m.group(1) + "if (!cmd) {\n" +
        m.group(1) + "    kfree(msg);\n" +
        m.group(1) + "    return -ENOMEM;\n" +
        m.group(1) + "}\n" +
        m.group(1) + "cmd->result"
    ), s)
    if count != 2:
        raise RuntimeError(f"{p}: expected 2 command allocation callers, found {count}")

p.write_text(s)

# 4. Failed platform initialization: do not leave a dangling global
#    platform pointer or a stale rwnx_hw pointer in the USB device.
p = Path("drivers/aic8800/aic8800_fdrv/usb_host.c")
s = p.read_text()
platform_init_old = """    ret = rwnx_platform_init(rwnx_plat, &drvdata);
#if 0"""
platform_init_new = """    ret = rwnx_platform_init(rwnx_plat, &drvdata);
    if (ret) {
        if (g_rwnx_plat == rwnx_plat)
            g_rwnx_plat = NULL;
        usbdev->rwnx_hw = NULL;
        kfree(rwnx_plat);
        return ret;
    }
#if 0"""
if s.count(platform_init_old) == 1 and s.count(platform_init_new) == 0:
    s = s.replace(platform_init_old, platform_init_new, 1)
elif s.count(platform_init_old) == 0 and s.count(platform_init_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: failed platform-init cleanup: unexpected source state")
p.write_text(s)

# 5. USB probe allocation failure: free the two vmalloc buffers,
#    never pass the enclosing usb_dev allocation to vfree().
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = p.read_text()
alloc_old = """    if(!usb_dev->usb_tx_buf || !usb_dev->usb_rx_buf){
        if(usb_dev->usb_tx_buf){
            vfree(usb_dev);
        }
        
        if(usb_dev->usb_tx_buf){
            vfree(usb_dev);
        }
        
        if(usb_dev){
            kfree(usb_dev);
        }
        AICWFDBG(LOGERROR, "%s usb_tx_buf or usb_rx_buf vmalloc fail\\r\\n", __func__);
        return -ENOMEM;
    }"""
alloc_new = """    if (!usb_dev->usb_tx_buf || !usb_dev->usb_rx_buf) {
        vfree(usb_dev->usb_tx_buf);
        vfree(usb_dev->usb_rx_buf);
        kfree(usb_dev);
        AICWFDBG(LOGERROR, "%s usb_tx_buf or usb_rx_buf vmalloc fail\\r\\n", __func__);
        return -ENOMEM;
    }"""
if s.count(alloc_old) == 1 and s.count(alloc_new) == 0:
    s = s.replace(alloc_old, alloc_new, 1)
elif s.count(alloc_old) == 0 and s.count(alloc_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: USB probe allocation unwind: unexpected source state")

# 6. Disconnect callback: protect the global platform pointer and balance
#    the semaphore only when this callback actually acquired it.
disc_old = """static void aicwf_usb_disconnect(struct usb_interface *intf)
{
    struct aic_usb_dev *usb_dev =
            (struct aic_usb_dev *) usb_get_intfdata(intf);
    AICWFDBG(LOGINFO, "%s Enter\\r\\n", __func__);

\tif(g_rwnx_plat->wait_disconnect_cb == false){
\t\tatomic_set(&aicwf_deinit_atomic, 0);
\t\tdown(&aicwf_deinit_sem);
\t}

    if (!usb_dev){
\t\tAICWFDBG(LOGERROR, "%s usb_dev is null \\r\\n", __func__);
        return;
    }"""
disc_new = """static void aicwf_usb_disconnect(struct usb_interface *intf)
{
    struct aic_usb_dev *usb_dev =
            (struct aic_usb_dev *) usb_get_intfdata(intf);
    bool deinit_locked = false;

    AICWFDBG(LOGINFO, "%s Enter\\r\\n", __func__);

    if (!g_rwnx_plat || !g_rwnx_plat->wait_disconnect_cb) {
        atomic_set(&aicwf_deinit_atomic, 0);
        down(&aicwf_deinit_sem);
        deinit_locked = true;
    }

    if (!usb_dev) {
        AICWFDBG(LOGERROR, "%s usb_dev is null \\r\\n", __func__);
        if (deinit_locked) {
            up(&aicwf_deinit_sem);
            atomic_set(&aicwf_deinit_atomic, 1);
        }
        return;
    }"""
if s.count(disc_old) == 1 and s.count(disc_new) == 0:
    s = s.replace(disc_old, disc_new, 1)
elif s.count(disc_old) == 0 and s.count(disc_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: USB disconnect entry: unexpected source state")

disc_tail_old = """    kfree(usb_dev);
\tAICWFDBG(LOGINFO, "%s exit\\r\\n", __func__);
\tup(&aicwf_deinit_sem);
\tatomic_set(&aicwf_deinit_atomic, 1);
}"""
disc_tail_new = """    kfree(usb_dev);
    AICWFDBG(LOGINFO, "%s exit\\r\\n", __func__);
    if (deinit_locked) {
        up(&aicwf_deinit_sem);
        atomic_set(&aicwf_deinit_atomic, 1);
    }
}"""
if s.count(disc_tail_old) == 1 and s.count(disc_tail_new) == 0:
    s = s.replace(disc_tail_old, disc_tail_new, 1)
elif s.count(disc_tail_old) == 0 and s.count(disc_tail_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: USB disconnect exit: unexpected source state")
p.write_text(s)

# 7. Probe unwind: avoid deinitializing the bus twice when bus_init()
#    already unwinds its own failure, and clear the USB device drvdata.
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = p.read_text()
probe_old = """    int ret = 0;
    struct usb_device *usb = interface_to_usbdev(intf);"""
probe_new = """    int ret = 0;
    bool bus_init_attempted = false;
    bool bus_init_done = false;
    struct usb_device *usb = interface_to_usbdev(intf);"""
if s.count(probe_old) == 1 and s.count(probe_new) == 0:
    s = s.replace(probe_old, probe_new, 1)
elif s.count(probe_old) == 0 and s.count(probe_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: probe flags: unexpected source state")

bus_init_old = """    ret = aicwf_bus_init(0, dev);
    if (ret < 0) {
        AICWFDBG(LOGERROR, "aicwf_bus_init err %d\\n", ret);
        goto out_free_bus;
    }

    ret = aicwf_bus_start(bus_if);"""
bus_init_new = """    bus_init_attempted = true;
    ret = aicwf_bus_init(0, dev);
    if (ret < 0) {
        AICWFDBG(LOGERROR, "aicwf_bus_init err %d\\n", ret);
        goto out_free_bus;
    }
    bus_init_done = true;

    ret = aicwf_bus_start(bus_if);"""
if s.count(bus_init_old) == 1 and s.count(bus_init_new) == 0:
    s = s.replace(bus_init_old, bus_init_new, 1)
elif s.count(bus_init_old) == 0 and s.count(bus_init_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: bus init tracking: unexpected source state")

cleanup_old = """out_free_bus:
    aicwf_bus_deinit(dev);
    kfree(bus_if);"""
cleanup_new = """out_free_bus:
    if (bus_init_done) {
        aicwf_bus_deinit(dev);
    } else if (!bus_init_attempted && rx_priv) {
        aicwf_rx_deinit(rx_priv);
    }
#ifdef CONFIG_USB_TX_AGGR
    aicwf_tx_deinit(tx_priv);
#endif
    if (dev && bus_if)
        dev_set_drvdata(dev, NULL);
    kfree(bus_if);"""
if s.count(cleanup_old) == 1 and s.count(cleanup_new) == 0:
    s = s.replace(cleanup_old, cleanup_new, 1)
elif s.count(cleanup_old) == 0 and s.count(cleanup_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: probe unwind block: unexpected source state")
p.write_text(s)

# 8. Bus initialization: validate kthread_run() results before dereferencing
#    task_struct, and initialize work/tasklets before any failure can unwind.
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = p.read_text()

work_old = """    INIT_WORK(&usb_dev->rx_urb_work, aicwf_usb_rx_urb_work);
#ifdef CONFIG_USB_MSG_IN_EP
\tif(usb_dev->msg_in_pipe){
\t\tINIT_WORK(&usb_dev->msg_rx_urb_work, aicwf_usb_msg_rx_urb_work);
\t}
#endif

    return ret;"""
work_new = """    return ret;"""
if s.count(work_old) == 1 and s.count(work_new) == 0:
    s = s.replace(work_old, work_new, 1)
elif s.count(work_old) == 0 and s.count(work_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: work initialization relocation: unexpected source state")

usb_init_anchor = """    usb_dev->tx_free_count = 0;
    usb_dev->tx_post_count = 0;

    ret =  aicwf_usb_alloc_rx_urb(usb_dev);"""
usb_init_replacement = """    usb_dev->tx_free_count = 0;
    usb_dev->tx_post_count = 0;

    INIT_WORK(&usb_dev->rx_urb_work, aicwf_usb_rx_urb_work);
#ifdef CONFIG_USB_MSG_IN_EP
    if (usb_dev->msg_in_pipe) {
        INIT_WORK(&usb_dev->msg_rx_urb_work, aicwf_usb_msg_rx_urb_work);
    }
#endif

    ret =  aicwf_usb_alloc_rx_urb(usb_dev);"""
if s.count(usb_init_anchor) == 1 and s.count(usb_init_replacement) == 0:
    s = s.replace(usb_init_anchor, usb_init_replacement, 1)
elif s.count(usb_init_anchor) == 0 and s.count(usb_init_replacement) == 1:
    pass
else:
    raise RuntimeError(f"{p}: early work initialization: unexpected source state")
p.write_text(s)

p = Path("drivers/aic8800/aic8800_fdrv/aicwf_txrxif.c")
s = p.read_text()

bus_old = """    if(!bus_if->cmd_buf) {
        ret = -ENOMEM;
        AICWFDBG(LOGERROR, "proto_attach failed\\n");
        goto fail;
    }
    memset(bus_if->cmd_buf, '\\0', CMD_BUF_MAX);"""
bus_new = """    if(!bus_if->cmd_buf) {
        ret = -ENOMEM;
        AICWFDBG(LOGERROR, "proto_attach failed\\n");
        goto fail;
    }
    memset(bus_if->cmd_buf, '\\0', CMD_BUF_MAX);

#ifdef CONFIG_RX_TASKLET
    tasklet_init(&bus_if->bus_priv.usb->recv_tasklet,
        (void (*)(unsigned long))aicwf_tasklet_rxframes,
        (unsigned long)bus_if->bus_priv.usb->rx_priv);
#endif
#ifdef CONFIG_TX_TASKLET
    tasklet_init(&bus_if->bus_priv.usb->xmit_tasklet,
        (void (*)(unsigned long))aicwf_tasklet_tx_process,
        (unsigned long)bus_if->bus_priv.usb);
#endif"""
if s.count(bus_old) == 1 and s.count(bus_new) == 0:
    s = s.replace(bus_old, bus_new, 1)
elif s.count(bus_old) == 0 and s.count(bus_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: tasklet early initialization: unexpected source state")

threads_old = """    bus_if->busrx_thread = kthread_run(usb_busrx_thread, (void *)bus_if->bus_priv.usb->rx_priv, "aicwf_busrx_thread");
    bus_if->bustx_thread = kthread_run(usb_bustx_thread, (void *)bus_if, "aicwf_bustx_thread");

#if 1"""
threads_new = """    bus_if->busrx_thread = kthread_run(usb_busrx_thread, (void *)bus_if->bus_priv.usb->rx_priv, "aicwf_busrx_thread");
    if (IS_ERR(bus_if->busrx_thread)) {
        ret = PTR_ERR(bus_if->busrx_thread);
        bus_if->busrx_thread = NULL;
        goto fail;
    }
    bus_if->bustx_thread = kthread_run(usb_bustx_thread, (void *)bus_if, "aicwf_bustx_thread");
    if (IS_ERR(bus_if->bustx_thread)) {
        ret = PTR_ERR(bus_if->bustx_thread);
        bus_if->bustx_thread = NULL;
        goto fail;
    }

#if 1"""
if s.count(threads_old) == 1 and s.count(threads_new) == 0:
    s = s.replace(threads_old, threads_new, 1)
elif s.count(threads_old) == 0 and s.count(threads_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: kthread result checks: unexpected source state")

tasklets_old = """#ifdef CONFIG_RX_TASKLET//AIDEN tasklet
\tAICWFDBG(LOGINFO, "%s use tasklet for rx \\r\\n", __func__);
\ttasklet_init(&((bus_if->bus_priv.usb)->recv_tasklet),
\t\t(void(*)(unsigned long))aicwf_tasklet_rxframes,
\t\t(unsigned long)(bus_if->bus_priv.usb)->rx_priv);
#endif

#ifdef CONFIG_TX_TASKLET//AIDEN tasklet
\ttasklet_init(&((bus_if->bus_priv.usb)->xmit_tasklet),
\t\t(void(*)(unsigned long))aicwf_tasklet_tx_process,
\t\t(unsigned long)(bus_if->bus_priv.usb));
#endif"""
if s.count(tasklets_old) == 1:
    s = s.replace(tasklets_old, "", 1)
elif s.count(tasklets_old) != 0:
    raise RuntimeError(f"{p}: old tasklet block duplicated")

late_checks = """    if (IS_ERR(bus_if->bustx_thread)) {
        bus_if->bustx_thread  = NULL;
        AICWFDBG(LOGERROR, "aicwf_bustx_thread run fail\\n");
        goto fail;
    }

    if (IS_ERR(bus_if->busrx_thread)) {
        bus_if->busrx_thread  = NULL;
        AICWFDBG(LOGERROR, "aicwf_bustx_thread run fail\\n");
        goto fail;
    }
"""
if s.count(late_checks) == 1:
    s = s.replace(late_checks, "", 1)
elif s.count(late_checks) != 0:
    raise RuntimeError(f"{p}: late kthread checks: unexpected source state")

p.write_text(s)

# 9. Bus deinit always kills configured tasklets, including when cmd_buf
#    allocation fails. Move tasklet_init() ahead of that first failure point.
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_txrxif.c")
s = p.read_text()
tasklet_block = """#ifdef CONFIG_RX_TASKLET
    tasklet_init(&bus_if->bus_priv.usb->recv_tasklet,
        (void (*)(unsigned long))aicwf_tasklet_rxframes,
        (unsigned long)bus_if->bus_priv.usb->rx_priv);
#endif
#ifdef CONFIG_TX_TASKLET
    tasklet_init(&bus_if->bus_priv.usb->xmit_tasklet,
        (void (*)(unsigned long))aicwf_tasklet_tx_process,
        (unsigned long)bus_if->bus_priv.usb);
#endif"""
after_alloc = """    memset(bus_if->cmd_buf, '\\0', CMD_BUF_MAX);

""" + tasklet_block
before_alloc = """    memset(bus_if->cmd_buf, '\\0', CMD_BUF_MAX);"""
if s.count(after_alloc) == 1 and s.count(before_alloc) >= 1:
    s = s.replace(after_alloc, before_alloc, 1)
elif s.count(after_alloc) == 0:
    pass
else:
    raise RuntimeError(f"{p}: tasklet block location: unexpected source state")
bus_anchor = """    bus_if = dev_get_drvdata(dev);
    #if defined CONFIG_USB_SUPPORT"""
bus_replacement = """    bus_if = dev_get_drvdata(dev);
""" + tasklet_block + """
    #if defined CONFIG_USB_SUPPORT"""
if s.count(bus_anchor) == 1 and s.count(bus_replacement) == 0:
    s = s.replace(bus_anchor, bus_replacement, 1)
elif s.count(bus_anchor) == 0 and s.count(bus_replacement) == 1:
    pass
else:
    raise RuntimeError(f"{p}: early tasklet initialization: unexpected source state")
p.write_text(s)

# 10. Probe must never return success after TX aggregation allocation fails.
#     USB probe success is reserved for a fully initialized network device.
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = p.read_text()
tx_old = """    if(!tx_priv) {
        usb_err("tx init fail\\n");
        goto out_free_bus;
    }"""
tx_new = """    if (!tx_priv) {
        usb_err("tx init fail\\n");
        ret = -ENOMEM;
        goto out_free_bus;
    }"""
if s.count(tx_old) == 1 and s.count(tx_new) == 0:
    s = s.replace(tx_old, tx_new, 1)
elif s.count(tx_old) == 0 and s.count(tx_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: TX allocation failure return: unexpected source state")

usb_oom_old = """        usb_err("usb_alloc_urb (msg out) failed\\n");
        ret = ENOMEM;
        goto error;"""
usb_oom_new = """        usb_err("usb_alloc_urb (msg out) failed\\n");
        ret = -ENOMEM;
        goto error;"""
if s.count(usb_oom_old) == 1 and s.count(usb_oom_new) == 0:
    s = s.replace(usb_oom_old, usb_oom_new, 1)
elif s.count(usb_oom_old) == 0 and s.count(usb_oom_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: USB URB allocation errno: unexpected source state")
p.write_text(s)

# 11. Check every kthread_run() result before polling task state.
#     The previous late checks dereferenced ERR_PTR before reaching IS_ERR().
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_txrxif.c")
s = p.read_text()
usb_threads_old = """    bus_if->busrx_thread = kthread_run(usb_busrx_thread, (void *)bus_if->bus_priv.usb->rx_priv, "aicwf_busrx_thread");
    bus_if->bustx_thread = kthread_run(usb_bustx_thread, (void *)bus_if, "aicwf_bustx_thread");

#if 1"""
usb_threads_new = """    bus_if->busrx_thread = kthread_run(usb_busrx_thread, (void *)bus_if->bus_priv.usb->rx_priv, "aicwf_busrx_thread");
    if (IS_ERR(bus_if->busrx_thread)) {
        ret = PTR_ERR(bus_if->busrx_thread);
        bus_if->busrx_thread = NULL;
        goto fail;
    }
    bus_if->bustx_thread = kthread_run(usb_bustx_thread, (void *)bus_if, "aicwf_bustx_thread");
    if (IS_ERR(bus_if->bustx_thread)) {
        ret = PTR_ERR(bus_if->bustx_thread);
        bus_if->bustx_thread = NULL;
        goto fail;
    }

#if 1"""
if s.count(usb_threads_old) == 1 and s.count(usb_threads_new) == 0:
    s = s.replace(usb_threads_old, usb_threads_new, 1)
elif s.count(usb_threads_old) == 0 and s.count(usb_threads_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: USB thread launch block: unexpected source state")

msg_thread_old = """        bus_if->msg_busrx_thread = kthread_run(usb_msg_busrx_thread, (void *)bus_if->bus_priv.usb->rx_priv, "aicwf_msg_busrx_thread");
    }
#endif"""
msg_thread_new = """        bus_if->msg_busrx_thread = kthread_run(usb_msg_busrx_thread, (void *)bus_if->bus_priv.usb->rx_priv, "aicwf_msg_busrx_thread");
        if (IS_ERR(bus_if->msg_busrx_thread)) {
            ret = PTR_ERR(bus_if->msg_busrx_thread);
            bus_if->msg_busrx_thread = NULL;
            goto fail;
        }
    }
#endif"""
if s.count(msg_thread_old) == 1 and s.count(msg_thread_new) == 0:
    s = s.replace(msg_thread_old, msg_thread_new, 1)
elif s.count(msg_thread_old) == 0 and s.count(msg_thread_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: message RX thread launch: unexpected source state")
p.write_text(s)

# 12. USB disconnect: release the TX aggregation context after the bus
#     threads and URBs have been stopped. The upstream USB path leaked it.
p = Path("drivers/aic8800/aic8800_fdrv/aicwf_usb.c")
s = p.read_text()
disconnect_old = """    aicwf_bus_deinit(usb_dev->dev);
    aicwf_usb_deinit(usb_dev);

#ifdef CONFIG_GPIO_WAKEUP"""
disconnect_new = """    aicwf_bus_deinit(usb_dev->dev);
#ifdef CONFIG_USB_TX_AGGR
    aicwf_tx_deinit(usb_dev->tx_priv);
    usb_dev->tx_priv = NULL;
#endif
    aicwf_usb_deinit(usb_dev);

#ifdef CONFIG_GPIO_WAKEUP"""
if s.count(disconnect_old) == 1 and s.count(disconnect_new) == 0:
    s = s.replace(disconnect_old, disconnect_new, 1)
elif s.count(disconnect_old) == 0 and s.count(disconnect_new) == 1:
    pass
else:
    raise RuntimeError(f"{p}: TX aggregation disconnect cleanup: unexpected source state")
p.write_text(s)


# 13. Firmware-loader teardown: propagate kthread creation errors and stop
#     RX before taking the bus down or releasing RX queues/buffers.
p = Path("drivers/aic8800/aic_load_fw/aic_txrxif.c")
s = p.read_text()

for thread, label in (
    ("bustx_thread", "firmware TX worker"),
    ("busrx_thread", "firmware RX worker"),
):
    old = f"""    if (IS_ERR(bus_if->{thread})) {{
        bus_if->{thread}  = NULL;"""
    new = f"""    if (IS_ERR(bus_if->{thread})) {{
        ret = PTR_ERR(bus_if->{thread});
        bus_if->{thread} = NULL;"""
    s = replace_once(s, old, new, label + " error propagation")

# Stop the RX worker synchronously before changing bus state. This prevents
# it from submitting URBs against a stopped bus during the old 500 ms delay.
bus_old = """    printk("%s", __func__);

\tmdelay(500);
    bus_if = dev_get_drvdata(dev);
    aicwf_bus_stop(bus_if);"""
bus_new = """    printk("%s", __func__);

    bus_if = dev_get_drvdata(dev);
    if (bus_if->busrx_thread) {
        complete_all(&bus_if->busrx_trgg);
        send_sig(SIGTERM, bus_if->busrx_thread, 1);
        kthread_stop(bus_if->busrx_thread);
        bus_if->busrx_thread = NULL;
    }
    aicwf_bus_stop(bus_if);
    mdelay(500);"""
s = replace_once(s, bus_old, bus_new, "firmware RX worker shutdown")

# RX teardown must stop the worker before freeing anything it can access.
rx_old = """void aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv)
{
    //struct reord_ctrl_info *reord_info, *tmp;
    aicwf_frame_queue_flush(&rx_priv->rxq);
    aicwf_recvframe_queue_deinit(&rx_priv->rxframes_freequeue);
    if (rx_priv->recv_frames)
        vfree(rx_priv->recv_frames);

    if (rx_priv->usbdev->bus_if->busrx_thread) {
        complete_all(&rx_priv->usbdev->bus_if->busrx_trgg);
        send_sig(SIGTERM, rx_priv->usbdev->bus_if->busrx_thread, 1);
        kthread_stop(rx_priv->usbdev->bus_if->busrx_thread);
        rx_priv->usbdev->bus_if->busrx_thread = NULL;
    }

    kfree(rx_priv);
    rx_priv = NULL;
}"""
rx_new = """void aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv)
{
    if (!rx_priv)
        return;

    if (rx_priv->usbdev->bus_if->busrx_thread) {
        complete_all(&rx_priv->usbdev->bus_if->busrx_trgg);
        send_sig(SIGTERM, rx_priv->usbdev->bus_if->busrx_thread, 1);
        kthread_stop(rx_priv->usbdev->bus_if->busrx_thread);
        rx_priv->usbdev->bus_if->busrx_thread = NULL;
    }

    //struct reord_ctrl_info *reord_info, *tmp;
    aicwf_frame_queue_flush(&rx_priv->rxq);
    aicwf_recvframe_queue_deinit(&rx_priv->rxframes_freequeue);
    if (rx_priv->recv_frames)
        vfree(rx_priv->recv_frames);

    kfree(rx_priv);
}"""
s = replace_once(s, rx_old, rx_new, "firmware RX teardown ordering")
p.write_text(s)



# Avoid a second bus teardown when aicwf_bus_init() has already unwound
# its own failure. Its fail path calls aicwf_bus_deinit() before returning.
p = Path("drivers/aic8800/aic_load_fw/aicwf_usb.c")
s = p.read_text()
ids_old = """    {USB_DEVICE(USB_VENDOR_ID_AIC, USB_DEVICE_ID_AIC_8800D80)},
    {USB_DEVICE(USB_VENDOR_ID_AIC, USB_DEVICE_ID_AIC_8800D81)},"""
ids_new = """    {USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_DEVICE_ID_AIC_8800D80, 0xff, 0xff, 0xff)},
    {USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_DEVICE_ID_AIC_8800D81, 0xff, 0xff, 0xff)},"""
s = replace_once(s, ids_old, ids_new, "firmware loader WLAN-only interface matching")

probe_old = """    ret = aicwf_bus_init(0, dev);
    if (ret < 0) {
        usb_err("aicwf_bus_init err %d\\n", ret);
        goto out_free_bus;
    }"""
probe_new = """    ret = aicwf_bus_init(0, dev);
    if (ret < 0) {
        usb_err("aicwf_bus_init err %d\\n", ret);
        goto out_free_rx;
    }"""
s = replace_once(s, probe_old, probe_new, "firmware loader bus-init unwind")

cleanup_old = """out_free_bus:
\taicwf_bus_deinit(dev);
\taicwf_rx_deinit(usb_dev->rx_priv);
    kfree(bus_if);"""
cleanup_new = """out_free_bus:
    aicwf_bus_deinit(dev);
out_free_rx:
    aicwf_rx_deinit(usb_dev->rx_priv);
    kfree(bus_if);"""
if s.count(cleanup_old) == 1 and s.count(cleanup_new) == 0:
    s = s.replace(cleanup_old, cleanup_new, 1)
elif s.count(cleanup_old) == 0 and s.count(cleanup_new) == 1:
    pass
else:
    raise RuntimeError("firmware loader cleanup labels: unexpected source state")
p.write_text(s)


print("AIC8800D80 r6 source patches applied.")
PY

    python3 - "${S}" <<'PYR14' || die "AIC8800D80 scan-state recovery patch failed"
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

# Scan request: every failure before SCANU_START_REQ submission must unwind
# the scan flag and both locally-owned message allocations.
p = root / "drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c"
s = p.read_text()

s = replace_once(
    s,
    """                if (add_if_cfm.status != 0) {
                    return -EIO;
                }""",
    """                if (add_if_cfm.status != 0) {
                    err = -EIO;
                    goto error;
                }""",
    "P2P interface confirmation failure"
)

s = replace_once(
    s,
    """        if (!ie_req)
            return -ENOMEM;""",
    """        if (!ie_req) {
            err = -ENOMEM;
            goto error;
        }""",
    "scan vendor-IE allocation failure"
)

s = replace_once(
    s,
    """    /* Send the SCANU_START_REQ message to LMAC FW */
    return rwnx_send_msg(rwnx_hw, req, 1,  SCANU_START_CFM_ADDTIONAL, NULL);
error:
    if (req != NULL)
        rwnx_msg_free(rwnx_hw, req);
    if (ie_req != NULL)
        rwnx_msg_free(rwnx_hw, ie_req);
    return -ENOMEM;""",
    """    /* Send the SCANU_START_REQ message to LMAC FW */
    err = rwnx_send_msg(rwnx_hw, req, 1, SCANU_START_CFM_ADDTIONAL, NULL);
    if (err)
        rwnx_hw->scanning = 0;
    return err;

error:
    if (req != NULL)
        rwnx_msg_free(rwnx_hw, req);
    if (ie_req != NULL)
        rwnx_msg_free(rwnx_hw, ie_req);
    rwnx_hw->scanning = 0;
    return err ? err : -EIO;""",
    "scan request error unwind"
)

# A stopped USB/SDIO bus must not be reported as a successful command send:
# no firmware confirmation can arrive, so cfg80211 would otherwise retain
# scanning=1 forever.
start = s.index("int rwnx_send_msg(")
end = s.index("static int rwnx_send_msg1(", start)
send = s[start:end]
send = replace_once(
    send,
    """        AICWFDBG(LOGERROR, "%s bus is down\\n", __func__);
        return 0;""",
    """        AICWFDBG(LOGERROR, "%s bus is down\\n", __func__);
        return -ENODEV;""",
    "USB-down send result"
)
send = replace_once(
    send,
    """        sdio_err("bus is down\\n");
        return 0;""",
    """        sdio_err("bus is down\\n");
        return -ENODEV;""",
    "SDIO-down send result"
)
s = s[:start] + send + s[end:]
p.write_text(s)

print("AIC8800D80: scan error paths clear scanning and preserve errors")
PYR14

    python3 - "${S}" <<'PYR15' || die "AIC8800D80 command-message ownership patch failed"
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

# cmd_mgr_queue() frees the request payload before waiting for firmware
# confirmation. Mark it as consumed so the caller can distinguish timeout
# from an enqueue failure and avoid a second free.
p = root / "drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
s = p.read_text()
a = s.index("static int cmd_mgr_queue(")
b = s.index("static int cmd_mgr_llind(", a)
part = s[a:b]
part = replace_once(
    part,
    """\t\tkfree(cmd->a2e_msg);""",
    """\t\tkfree(cmd->a2e_msg);
        cmd->a2e_msg = NULL;""",
    "command payload ownership marker"
)
s = s[:a] + part + s[b:]

# Deferred commands are transmitted by cmd_mgr_task_process(), not by
# cmd_mgr_queue(). Mark their payload consumed there as well.
worker = s.index("void cmd_mgr_task_process(")
worker_end = s.index("static int cmd_mgr_run_callback(", worker)
worker_part = s[worker:worker_end]
worker_part = replace_once(
    worker_part,
    """            kfree(next->a2e_msg);""",
    """            kfree(next->a2e_msg);
            next->a2e_msg = NULL;""",
    "deferred command payload ownership marker"
)
s = s[:worker] + worker_part + s[worker_end:]
p.write_text(s)

# If queueing fails before ownership transfers, rwnx_send_msg() releases
# the still-owned payload. If it timed out after submission, the marker above
# prevents freeing a payload already released by cmd_mgr_queue().
p = root / "drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c"
s = p.read_text()
a = s.index("int rwnx_send_msg(")
b = s.index("static int rwnx_send_msg1(", a)
part = s[a:b]
part = replace_once(
    part,
    """    if(!reqcfm || ret)
        rwnx_cmd_free(cmd);//kfree(cmd);""",
    """    if (!reqcfm || ret) {
        if (ret && cmd->a2e_msg) {
            rwnx_msg_free(rwnx_hw, cmd->a2e_msg);
            cmd->a2e_msg = NULL;
        }
        rwnx_cmd_free(cmd);//kfree(cmd);
    }""",
    "send-message queue-error payload cleanup"
)
part = replace_once(
    part,
    """        if ((err = rwnx_send_msg(rwnx_hw, ie_req, 1, SCANU_VENDOR_IE_CFM, NULL)))
            goto error;""",
    """        err = rwnx_send_msg(rwnx_hw, ie_req, 1, SCANU_VENDOR_IE_CFM, NULL);
        ie_req = NULL; /* rwnx_send_msg() consumes the message on every path */
        if (err)
            goto error;""",
    "scan vendor-IE message ownership"
)
s = s[:a] + part + s[b:]
p.write_text(s)

print("AIC8800D80: command payload ownership is explicit on send failures")
PYR15
}

    python3 - "${S}" <<'PYR16' || die "AIC8800D80 command timeout queue cleanup patch failed"
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

p = root / "drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
s = p.read_text()

# Direct-send commands: distinguish timeout (0) from signal interruption
# (<0), mark the manager crashed, unlink the command before its owner frees it,
# and keep queue_sz / wake-lock accounting consistent.
a = s.index("static int cmd_mgr_queue(")
b = s.index("static int cmd_mgr_llind(", a)
part = s[a:b]
part = replace_once(
    part,
    """\tint ret = 0;""",
    """\tint ret = 0;
    long wait_ret;""",
    "direct command wait result declaration"
)
part = replace_once(
    part,
    """        if (!wait_for_completion_killable_timeout(&cmd->complete, tout)) {
            printk(KERN_CRIT"%s cmd timed-out cmd_mgr->queue_sz:%d\\n", __func__,cmd_mgr->queue_sz);
        #ifdef AICWF_SDIO_SUPPORT
            ret = aicwf_sdio_writeb(sdiodev, SDIOWIFI_WAKEUP_REG, 2);
            if (ret < 0) {
                sdio_err("reg:%d write failed!\\n", SDIOWIFI_WAKEUP_REG);
            }
        #endif

            cmd_dump(cmd);
            spin_lock_bh(&cmd_mgr->lock);
            
            cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
            if (!(cmd->flags & RWNX_CMD_FLAG_DONE)) {
                cmd->result = -ETIMEDOUT;
                cmd_complete(cmd_mgr, cmd);
            }
\t\t\tret = -ETIMEDOUT;
            spin_unlock_bh(&cmd_mgr->lock);
        }
\t\telse{""",
    """        wait_ret = wait_for_completion_killable_timeout(&cmd->complete, tout);
        if (wait_ret <= 0) {
            ret = wait_ret == 0 ? -ETIMEDOUT : -EINTR;
            if (wait_ret == 0)
                printk(KERN_CRIT"%s cmd timed-out cmd_mgr->queue_sz:%d\\n", __func__,cmd_mgr->queue_sz);
        #ifdef AICWF_SDIO_SUPPORT
            if (wait_ret == 0) {
                int wake_ret = aicwf_sdio_writeb(sdiodev, SDIOWIFI_WAKEUP_REG, 2);
                if (wake_ret < 0)
                    sdio_err("reg:%d write failed!\\n", SDIOWIFI_WAKEUP_REG);
            }
        #endif
            cmd_dump(cmd);
            spin_lock_bh(&cmd_mgr->lock);
            cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
            if (!(cmd->flags & RWNX_CMD_FLAG_DONE)) {
                cmd->result = ret;
                cmd_complete(cmd_mgr, cmd);
            }
            if (!list_empty(&cmd->list)) {
                list_del_init(&cmd->list);
                if (cmd_mgr->queue_sz > 0)
                    cmd_mgr->queue_sz--;
            }
            if (cmd_mgr->queue_sz == 0)
                rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
            spin_unlock_bh(&cmd_mgr->lock);
        }
\t\telse{""",
    "direct command timeout unlink"
)
s = s[:a] + part + s[b:]

# Deferred commands: same timeout/interruption handling, but the worker owns
# the command object and must release it after unlinking it from the queue.
a = s.index("void cmd_mgr_task_process(")
b = s.index("static int cmd_mgr_run_callback(", a)
part = s[a:b]
part = replace_once(
    part,
    """    unsigned long tout;""",
    """    unsigned long tout;
    long wait_ret;""",
    "deferred command wait result declaration"
)
part = replace_once(
    part,
    """            if (!wait_for_completion_killable_timeout(&next->complete, tout)) {
                printk(KERN_CRIT"%s cmd timed-out cmd_mgr->queue_sz:%d\\n", __func__, cmd_mgr->queue_sz);
                cmd_dump(next);
                spin_lock_bh(&cmd_mgr->lock);
                //AIDEN  workaround  
                cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
                if (!(next->flags & RWNX_CMD_FLAG_DONE)) {
                    next->result = -ETIMEDOUT;
                    cmd_complete(cmd_mgr, next);
                }
                spin_unlock_bh(&cmd_mgr->lock);
            } else {""",
    """            wait_ret = wait_for_completion_killable_timeout(&next->complete, tout);
            if (wait_ret <= 0) {
                if (wait_ret == 0)
                    printk(KERN_CRIT"%s cmd timed-out cmd_mgr->queue_sz:%d\\n", __func__, cmd_mgr->queue_sz);
                cmd_dump(next);
                spin_lock_bh(&cmd_mgr->lock);
                cmd_mgr->state = RWNX_CMD_MGR_STATE_CRASHED;
                if (!(next->flags & RWNX_CMD_FLAG_DONE)) {
                    next->result = wait_ret == 0 ? -ETIMEDOUT : -EINTR;
                    cmd_complete(cmd_mgr, next);
                }
                if (!list_empty(&next->list)) {
                    list_del_init(&next->list);
                    if (cmd_mgr->queue_sz > 0)
                        cmd_mgr->queue_sz--;
                }
                if (cmd_mgr->queue_sz == 0)
                    rwnx_wakeup_unlock(usbdev->rwnx_hw->ws_tx);
                spin_unlock_bh(&cmd_mgr->lock);
                rwnx_cmd_free(next);
                break;
            } else {""",
    "deferred command timeout unlink"
)
s = s[:a] + part + s[b:]
p.write_text(s)

print("AIC8800D80: timed-out commands are unlinked and queue accounting is restored")
PYR16
}

    python3 - "${S}" <<'PYR17' || die "AIC8800D80 command drain synchronization patch failed"
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
p = root / "drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
s = p.read_text()

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

# Drain wakes synchronous waiters while unlinking their commands. Use
# list_del_init and update queue_sz so the awakened owner cannot unlink the
# same node twice or underflow the queue counter.
a = s.index("static void cmd_mgr_drain(")
b = s.index("void rwnx_cmd_mgr_init(", a)
part = s[a:b]
part = replace_once(
    part,
    """        list_del(&cur->list);
        //cmd_mgr->queue_sz--;""",
    """        list_del_init(&cur->list);
        if (cmd_mgr->queue_sz > 0)
            cmd_mgr->queue_sz--;""",
    "drain list and queue accounting"
)
s = s[:a] + part + s[b:]

# A command may already have been unlinked by cmd_mgr_drain() when its
# completion wakes the sender/worker. Only unlink and decrement if still queued.
a = s.index("static int cmd_mgr_queue(")
b = s.index("static int cmd_mgr_llind(", a)
part = s[a:b]
part = replace_once(
    part,
    """\t\t\tlist_del(&cmd->list);
\t\t\tcmd_mgr->queue_sz--;
\t\t\tif(cmd_mgr->queue_sz == 0){""",
    """            if (!list_empty(&cmd->list)) {
                list_del_init(&cmd->list);
                if (cmd_mgr->queue_sz > 0)
                    cmd_mgr->queue_sz--;
            }
\t\t\tif(cmd_mgr->queue_sz == 0){""",
    "direct completion after drain"
)
s = s[:a] + part + s[b:]

a = s.index("void cmd_mgr_task_process(")
b = s.index("static int cmd_mgr_run_callback(", a)
part = s[a:b]
part = replace_once(
    part,
    """\t\t\t\tlist_del(&next->list);
\t\t\t\tcmd_mgr->queue_sz--;
\t\t\t\tif(cmd_mgr->queue_sz == 0){""",
    """                if (!list_empty(&next->list)) {
                    list_del_init(&next->list);
                    if (cmd_mgr->queue_sz > 0)
                        cmd_mgr->queue_sz--;
                }
\t\t\t\tif(cmd_mgr->queue_sz == 0){""",
    "deferred completion after drain"
)
s = s[:a] + part + s[b:]
p.write_text(s)

print("AIC8800D80: command drain and completion share safe list ownership")
PYR17
}

    python3 - "${S}" <<'PYR18' || die "AIC8800D80 platform teardown idempotency patch failed"
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

# USB disconnect and module unload can both reach platform_deinit().
# Mark the platform disabled immediately after its resources are released,
# so usb_deregister()'s synchronous disconnect callback cannot deinit twice.
p = root / "drivers/aic8800/aic8800_fdrv/aicwf_txrxif.c"
s = p.read_text()
s = replace_once(
    s,
    """    if(g_rwnx_plat && g_rwnx_plat->enabled){
        rwnx_platform_deinit(usb->rwnx_hw);
    }else{""",
    """    if (g_rwnx_plat && g_rwnx_plat->enabled) {
        rwnx_platform_deinit(usb->rwnx_hw);
        g_rwnx_plat->enabled = false;
    } else {""",
    "USB bus platform teardown state"
)
s = replace_once(
    s,
    """    if(g_rwnx_plat && g_rwnx_plat->enabled)
        rwnx_platform_deinit(sdiodev->rwnx_hw);""",
    """    if (g_rwnx_plat && g_rwnx_plat->enabled) {
        rwnx_platform_deinit(sdiodev->rwnx_hw);
        g_rwnx_plat->enabled = false;
    }""",
    "SDIO bus platform teardown state"
)
p.write_text(s)

p = root / "drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
s = p.read_text()
s = replace_once(
    s,
    """    if(g_rwnx_plat && g_rwnx_plat->enabled){
        rwnx_platform_deinit(g_rwnx_plat->usbdev->rwnx_hw);
    }""",
    """    if (g_rwnx_plat && g_rwnx_plat->enabled) {
        rwnx_platform_deinit(g_rwnx_plat->usbdev->rwnx_hw);
        g_rwnx_plat->enabled = false;
    }""",
    "module-exit platform teardown state"
)
p.write_text(s)

print("AIC8800D80: platform teardown is idempotent across disconnect and module exit")
PYR18


    python3 - "${S}" <<'PYR19' || die "AIC8800D80 worker shutdown ordering patch failed"
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

p = root / "drivers/aic8800/aic8800_fdrv/aicwf_txrxif.h"
s = p.read_text()
a = s.index("struct aicwf_rx_priv {")
b = s.index("\n};", a)
part = s[a:b]
if "bool stopped;" not in part:
    part += "\n    bool stopped;"
s = s[:a] + part + s[b:]
s = replace_once(
    s,
    "void aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv);",
    "void aicwf_rx_stop(struct aicwf_rx_priv* rx_priv);\nvoid aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv);",
    "RX stop helper declaration"
)
p.write_text(s)

p = root / "drivers/aic8800/aic8800_fdrv/aicwf_txrxif.c"
s = p.read_text()
helper = """void aicwf_rx_stop(struct aicwf_rx_priv *rx_priv)
{
    if (!rx_priv || rx_priv->stopped)
        return;

    rx_priv->stopped = true;

#ifdef AICWF_SDIO_SUPPORT
    if (rx_priv->sdiodev && rx_priv->sdiodev->bus_if->busrx_thread) {
        complete_all(&rx_priv->sdiodev->bus_if->busrx_trgg);
        kthread_stop(rx_priv->sdiodev->bus_if->busrx_thread);
        rx_priv->sdiodev->bus_if->busrx_thread = NULL;
    }
#endif

#ifdef AICWF_USB_SUPPORT
    if (rx_priv->usbdev) {
        if (rx_priv->usbdev->bus_if->busrx_thread) {
            complete_all(&rx_priv->usbdev->bus_if->busrx_trgg);
            kthread_stop(rx_priv->usbdev->bus_if->busrx_thread);
            rx_priv->usbdev->bus_if->busrx_thread = NULL;
        }
#ifdef CONFIG_USB_MSG_IN_EP
        if (rx_priv->usbdev->msg_in_pipe &&
            rx_priv->usbdev->bus_if->msg_busrx_thread) {
            complete_all(&rx_priv->usbdev->bus_if->msg_busrx_trgg);
            kthread_stop(rx_priv->usbdev->bus_if->msg_busrx_thread);
            rx_priv->usbdev->bus_if->msg_busrx_thread = NULL;
        }
#endif
#ifdef CONFIG_RX_TASKLET
        if (rx_priv->usbdev->bus_if->cmd_buf)
            tasklet_kill(&rx_priv->usbdev->recv_tasklet);
#endif
    }
#endif
}

"""
if "void aicwf_rx_stop(struct aicwf_rx_priv *rx_priv)" not in s:
    marker = "void aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv)\n{"
    if s.count(marker) != 1:
        raise SystemExit("RX deinit insertion point not found exactly once")
    s = s.replace(marker, helper + marker, 1)

s = replace_once(
    s,
    """void aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv)
{
#ifdef AICWF_RX_REORDER""",
    """void aicwf_rx_deinit(struct aicwf_rx_priv* rx_priv)
{
    if (!rx_priv)
        return;

    aicwf_rx_stop(rx_priv);

#ifdef AICWF_RX_REORDER""",
    "RX deinit stop-before-free"
)

pattern = re.compile(
    r"#ifdef AICWF_SDIO_SUPPORT\n"
    r"    if \(rx_priv->sdiodev->bus_if->busrx_thread\) \{.*?"
    r"#ifdef CONFIG_USB_RX_REASSEMBLE",
    re.S
)
s, count = pattern.subn("#ifdef CONFIG_USB_RX_REASSEMBLE", s, count=1)
if count != 1:
    raise SystemExit(f"RX deinit worker block: expected one match, got {count}")
p.write_text(s)

p = root / "drivers/aic8800/aic8800_fdrv/aicwf_txrxif.c"
s = p.read_text()
s = replace_once(
    s,
    """    usb = bus_if->bus_priv.usb;
\taicwf_usb_cancel_all_urbs(usb);//AIDEN

    if(g_rwnx_plat && g_rwnx_plat->enabled){""",
    """    usb = bus_if->bus_priv.usb;
    aicwf_usb_cancel_all_urbs(usb);

    if (bus_if->bustx_thread) {
        complete_all(&bus_if->bustx_trgg);
        kthread_stop(bus_if->bustx_thread);
        bus_if->bustx_thread = NULL;
    }

    aicwf_rx_stop(usb->rx_priv);

#ifdef CONFIG_TX_TASKLET
    if (bus_if->cmd_buf)
        tasklet_kill(&usb->xmit_tasklet);
#endif

    if(g_rwnx_plat && g_rwnx_plat->enabled){""",
    "USB bus worker shutdown before platform teardown"
)

s = replace_once(
    s,
    """    if (bus_if->bustx_thread) {
\t\tAICWFDBG(LOGINFO, "%s stop to bustx_thread!! \\r\\n", __func__);


\t\tcomplete_all(&bus_if->bustx_trgg);
        kthread_stop(bus_if->bustx_thread);
        bus_if->bustx_thread = NULL;
    }

    if (usb->rx_priv)
        aicwf_rx_deinit(usb->rx_priv);""",
    """    if (usb->rx_priv)
        aicwf_rx_deinit(usb->rx_priv);""",
    "remove late TX worker shutdown"
)

s = replace_once(
    s,
    """#ifdef CONFIG_TX_TASKLET//AIDEN tasklet
\ttasklet_kill(&usb->xmit_tasklet);
#endif

\tAICWFDBG(LOGINFO, "%s Exit \\n", __func__);""",
    """    AICWFDBG(LOGINFO, "%s Exit \\n", __func__);""",
    "remove late TX tasklet shutdown"
)
p.write_text(s)

print("AIC8800D80: USB TX/RX workers and tasklets stop before platform teardown")
PYR19

    python3 - "${S}" <<'PYR20' || die "AIC8800D80 command-manager shutdown synchronization patch failed"
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

def replace_once(text, old, new, label):
    if text.count(old) == 1 and text.count(new) == 0:
        return text.replace(old, new, 1)
    if text.count(old) == 0 and text.count(new) == 1:
        return text
    raise SystemExit(f"{label}: unexpected source state")

# Track synchronous senders so manager memory is not cleared while a sender
# awakened by drain is still returning through cmd_mgr_queue().
p = root / "drivers/aic8800/aic8800_fdrv/rwnx_cmds.h"
s = p.read_text()
if "#include <linux/wait.h>" not in s:
    s = s.replace("#define _RWNX_CMDS_H_", "#define _RWNX_CMDS_H_\n\n#include <linux/atomic.h>\n#include <linux/wait.h>", 1)
s = replace_once(
    s,
    "    u32 max_queue_sz;\n",
    "    u32 max_queue_sz;\n    atomic_t active_waiters;\n    wait_queue_head_t waiters_wq;\n",
    "command-manager waiter fields"
)
p.write_text(s)

p = root / "drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
s = p.read_text()
s = replace_once(
    s,
    "    spin_lock_init(&cmd_mgr->lock);",
    "    spin_lock_init(&cmd_mgr->lock);\n    atomic_set(&cmd_mgr->active_waiters, 0);\n    init_waitqueue_head(&cmd_mgr->waiters_wq);",
    "command-manager waiter initialization"
)

# Reject new submissions once teardown starts, not just after a firmware crash.
for fname, start, end in [
    (p, "int cmd_mgr_queue_force_defer(", "void rwnx_msg_free_("),
    (p, "static int cmd_mgr_queue(", "static int cmd_mgr_llind(")
]:
    a = s.index(start)
    b = s.index(end, a)
    part = s[a:b]
    part = part.replace(
        "cmd_mgr->state == RWNX_CMD_MGR_STATE_CRASHED",
        "cmd_mgr->state != RWNX_CMD_MGR_STATE_INITED"
    )
    s = s[:a] + part + s[b:]

a = s.index("static int cmd_mgr_queue(")
b = s.index("static int cmd_mgr_llind(", a)
part = s[a:b]
part = replace_once(
    part,
    "    if (!defer_push) {\n\t\tspin_unlock_bh(&cmd_mgr->lock);",
    "    if (!defer_push) {\n        if (!(cmd->flags & RWNX_CMD_FLAG_NONBLOCK))\n            atomic_inc(&cmd_mgr->active_waiters);\n\t\tspin_unlock_bh(&cmd_mgr->lock);",
    "count direct synchronous command waiters"
)
part = replace_once(
    part,
    "        #endif\n    } else {\n        cmd->result = 0;",
    "        #endif\n        if (atomic_dec_and_test(&cmd_mgr->active_waiters))\n            wake_up_all(&cmd_mgr->waiters_wq);\n    } else {\n        cmd->result = 0;",
    "release direct synchronous command waiter"
)
s = s[:a] + part + s[b:]

# Stop submissions, drain and flush the worker, then wait for direct senders
# before destroying the workqueue or clearing manager storage.
s = replace_once(
    s,
    "void rwnx_cmd_mgr_deinit(struct rwnx_cmd_mgr *cmd_mgr)\n{\n    if(cmd_mgr->print && cmd_mgr->drain){",
    "void rwnx_cmd_mgr_deinit(struct rwnx_cmd_mgr *cmd_mgr)\n{\n    spin_lock_bh(&cmd_mgr->lock);\n    cmd_mgr->state = RWNX_CMD_MGR_STATE_DEINIT;\n    spin_unlock_bh(&cmd_mgr->lock);\n\n    if(cmd_mgr->print && cmd_mgr->drain){",
    "close command manager before drain"
)
s = replace_once(
    s,
    "        flush_workqueue(cmd_mgr->cmd_wq);\n        destroy_workqueue(cmd_mgr->cmd_wq);",
    "        flush_workqueue(cmd_mgr->cmd_wq);\n        wait_event(cmd_mgr->waiters_wq, atomic_read(&cmd_mgr->active_waiters) == 0);\n        destroy_workqueue(cmd_mgr->cmd_wq);",
    "wait for synchronous senders before manager destruction"
)
p.write_text(s)

# Wakeup-source pointers are cleared by platform teardown. Treat NULL as
# an inactive source rather than passing it into the PM core.
p = root / "drivers/aic8800/aic8800_fdrv/rwnx_wakelock.c"
s = p.read_text()
s = replace_once(s, "\t__pm_stay_awake(ws);", "\tif (ws)\n\t\t__pm_stay_awake(ws);", "NULL-safe wakeup lock")
s = replace_once(s, "\t__pm_relax(ws);\n}", "\tif (ws)\n\t\t__pm_relax(ws);\n}", "NULL-safe wakeup unlock")
s = replace_once(s, "\t__pm_wakeup_event(ws, msec);", "\tif (ws)\n\t\t__pm_wakeup_event(ws, msec);", "NULL-safe timed wakeup")
p.write_text(s)

print("AIC8800D80: command shutdown waits for synchronous senders; wakeup helpers accept NULL")
PYR20
}

