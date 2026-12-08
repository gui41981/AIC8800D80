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

    local usb_h="${S}/drivers/aic8800/aic8800_fdrv/aicwf_usb.h"
    local usb_c="${S}/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    local quirk="${S}/drivers/aic8800/aic_zlp_quirk/aic_zlp_quirk.c"

   local usb_mk="${S}/drivers/aic8800/aic8800_fdrv/Makefile"

   # Do not force USB TX/RX threads to real-time scheduling.
   sed -i 's/^CONFIG_TXRX_THREAD_PRIO = y$/CONFIG_TXRX_THREAD_PRIO = n/' \
       "${usb_mk}" || die "Failed to disable AIC real-time thread priority"

   # Do not pin USB TX/RX threads to CPU 1.
   python3 - "${usb_c}" <<'PYUSB'
import pathlib
import sys

p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = "set_cpu_ret = set_cpus_allowed_ptr(current, cpumask_of(1));"
if s.count(old) != 2:
    raise SystemExit("Unexpected number of forced CPU-affinity calls")
s = s.replace(old, "set_cpu_ret = 0;")
p.write_text(s)
PYUSB


    # Wi-Fi: add the real AIC8800D80 product ID in both config branches.
    sed -i \
        '/^#define USB_PRODUCT_ID_AIC8800D81[[:space:]]*0x8d81$/a\
#define USB_PRODUCT_ID_AIC8800D80        0x8d80' \
        "${usb_h}" || die "Failed to add AIC8800D80 product ID"

    # Wi-Fi: recognize the D80 USB network interface.
    sed -i \
        '/USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_PRODUCT_ID_AIC8800D81, 0xff, 0xff, 0xff)},/a\
    {USB_DEVICE_AND_INTERFACE_INFO(USB_VENDOR_ID_AIC, USB_PRODUCT_ID_AIC8800D80, 0xff, 0xff, 0xff)},' \
        "${usb_c}" || die "Failed to add AIC8800D80 Wi-Fi USB entry"

    grep -q 'USB_PRODUCT_ID_AIC8800D80' "${usb_h}" ||
        die "AIC8800D80 product ID missing from Wi-Fi header"

    grep -q 'USB_PRODUCT_ID_AIC8800D80' "${usb_c}" ||
        die "AIC8800D80 USB entry missing from Wi-Fi driver"

    # Bluetooth quirk: use the real vendor ID.
    sed -i \
        -e 's/#define AIC_USB_VENDOR_ID[[:space:]]*0x368b/#define AIC_USB_VENDOR_ID 0xa69c/' \
        -e 's/368b:8d81/a69c:8d81/g' \
        -e 's/usb:v368Bp8D81/usb:va69cp8D81/g' \
        "${quirk}" || die "Failed to update Bluetooth USB vendor ID"

    # Bluetooth quirk: accept both D80 and D81 product IDs.
    python3 - "${quirk}" <<'PYQUIRK' || die "Failed to extend Bluetooth PID support"
import pathlib
import sys

p = pathlib.Path(sys.argv[1])
s = p.read_text()

old = "le16_to_cpu(udev->descriptor.idProduct) != AIC_USB_PRODUCT_ID)"
new = """(le16_to_cpu(udev->descriptor.idProduct) != 0x8d80 &&
            le16_to_cpu(udev->descriptor.idProduct) != AIC_USB_PRODUCT_ID))"""

if s.count(old) != 1:
    raise SystemExit("Unexpected Bluetooth product-ID check")

s = s.replace(old, new)

alias = 'MODULE_ALIAS("usb:va69cp8D81d*dc*dsc*dp*ic*isc*ip*in*");'
new_alias = 'MODULE_ALIAS("usb:va69cp8D80d*dc*dsc*dp*ic*isc*ip*in*");'

if s.count(alias) != 1:
    raise SystemExit("Unexpected Bluetooth module alias")

s = s.replace(alias, alias + "\n" + new_alias)
p.write_text(s)
PYQUIRK

    grep -q 'MODULE_ALIAS("usb:va69cp8D80' "${quirk}" ||
        die "AIC8800D80 Bluetooth module alias missing"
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
        "CONFIG_USE_FW_REQUEST=n"
    )

    linux-mod-r1_src_compile
}

src_install() {
    linux-mod-r1_src_install

    insinto /lib/firmware/aic8800D80
    doins "${S}"/fw/aic8800D80/*
}
