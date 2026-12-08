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

src_prepare() {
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

src_compile() {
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

src_compile() {
    python3 - "${S}" <<'PYR5' || die "AIC8800D80 latency patch failed"
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])

def patch_lines(rel, old, marker, replacement, expected, description):
    path = root / rel
    content = path.read_text()
    old_count = len(re.findall(old, content, re.M))
    marker_count = content.count(marker)

    if old_count == expected and marker_count == 0:
        content, changed = re.subn(old, replacement, content, count=expected, flags=re.M)
        if changed != expected:
            raise SystemExit(f"{description}: incomplete patch")
        path.write_text(content)
    elif old_count == 0 and marker_count == expected:
        pass
    else:
        raise SystemExit(
            f"{description}: unexpected source state "
            f"(original={old_count}, patched={marker_count}, expected={expected})"
        )

    print(f"OK: {description}")

def replace_one(rel, old, new, description):
    path = root / rel
    content = path.read_text()
    old_count = content.count(old)
    new_count = content.count(new)

    if old_count == 1 and new_count == 0:
        content = content.replace(old, new, 1)
        path.write_text(content)
    elif old_count == 0 and new_count == 1:
        pass
    else:
        raise SystemExit(
            f"{description}: unexpected source state "
            f"(original={old_count}, patched={new_count})"
        )

    print(f"OK: {description}")

patch_lines(
    "drivers/aic8800/aic_load_fw/aicwf_rx_prealloc.c",
    r"^[ \t]*mdelay\(10\);[ \t]*$",
    "AIC8800D80: no busy-wait under rxbuff_lock",
    "        /* AIC8800D80: no busy-wait under rxbuff_lock */",
    1,
    "RX preallocation spinlock"
)

patch_lines(
    "drivers/aic8800/aic8800_fdrv/aicwf_usb.c",
    r"^[ \t]*mdelay\(100\);[ \t]*$",
    "AIC8800D80: no busy-wait in USB RX submission",
    "        /* AIC8800D80: no busy-wait in USB RX submission */",
    3,
    "USB RX submission paths"
)

patch_lines(
    "drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c",
    r"^[ \t]*mdelay\(100\);[ \t]*$",
    "AIC8800D80: no wait under cmd_array_lock",
    "\t\t/* AIC8800D80: no wait under cmd_array_lock */",
    1,
    "Command array spinlock"
)

replace_one(
    "drivers/aic8800/aic8800_fdrv/rwnx_cmds.c",
    "mdelay(10);",
    "udelay(100);",
    "Softirq command queue polling"
)
PYR5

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
