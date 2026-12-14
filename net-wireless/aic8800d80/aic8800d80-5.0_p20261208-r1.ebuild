EAPI=8

inherit git-r3 linux-mod-r1

DESCRIPTION="AICsemi AIC8800D80 USB WLAN driver, firmware loader and Bluetooth HCI transport"
HOMEPAGE="https://github.com/radxa-pkg/aic8800"

EGIT_REPO_URI="https://github.com/radxa-pkg/aic8800.git"
EGIT_BRANCH="main"
EGIT_COMMIT="09e8436256e4797706a4b87d30f54ec0ace2a8dd"
S="${WORKDIR}/${P}"

# The source is pinned to an immutable commit; this is not a live build.
PROPERTIES=""

LICENSE="GPL-2"
SLOT="0"
KEYWORDS="amd64"

CONFIG_CHECK="USB CFG80211 BT"

src_prepare() {
    # Radxa ships this loader source with CRLF; normalize it before the upstream path patch.
    sed -i 's/\r$//' "${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth.c"
    local patch
    local -a patches=(
        fix-usb-firmware-path.patch
        fix-usb-build.patch
        fix-aic_btusb-use-bluez-by-default.patch
        fix-build-on-low-memory-devices.patch
        fix-linux-6.1-build.patch
        fix-linux-6.12-build.patch
        fix-linux-6.14-build.patch
        fix-linux-6.17-build.patch
        fix-linux-6.19-build.patch
        fix-linux-7.1-build.patch
        fix-linux-7.2-build.patch
        fix-linux-7.3-build.patch
        fix-sprintf-fw-path-overlap.patch
    )

    local filtered
    for patch in "${patches[@]}"; do
        filtered="${T}/${patch}.usb"
        awk '
            /^diff --git / {
                path = $3
                sub(/^a\//, "", path)
                keep = (path ~ /(^|\/)src\/USB\//)
            }
            /^Index: / {
                path = substr($0, 8)
                keep = (path ~ /(^|\/)src\/USB\//)
            }
            keep { print }
        ' "${S}/debian/patches/${patch}" > "${filtered}"
        [[ ! -s ${filtered} ]] || eapply "${filtered}"
    done

    # Do not pin the USB TX/RX kthreads to CPU 1. Keep Radxa's thread-priority
    # handling and all queueing, timing, allocation and teardown behavior intact.
    local usb_source="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    sed -i \
        -e '/^[[:space:]]*int set_cpu_ret = 0;$/d' \
        -e '/set_cpu_ret = set_cpus_allowed_ptr(current, cpumask_of(1));/d' \
        -e '/set_cpu_ret is:%d/d' \
        -e '/change cpu to:%d/d' \
        "${usb_source}"

    eapply_user
}

src_compile() {
    local wifi_dir="${S}/src/USB/driver_fw/drivers/aic8800"

    # Radxa's parent Kbuild is required: it builds aic_load_fw and aic8800_fdrv
    # in one modpost pass so the WLAN module can resolve loader/preallocation symbols.
    emake -C "${wifi_dir}" \
        KDIR="${KV_OUT_DIR}" \
        KVER="${KV_FULL}" \
        ARCH=x86 \
        CROSS_COMPILE= \
        CONFIG_PLATFORM_UBUNTU=y \
        CONFIG_USE_FW_REQUEST=n \
        CONFIG_PREALLOC_RX_SKB=y \
        CONFIG_PREALLOC_TXQ=y

    # Bluetooth is an independent module and can use linux-mod-r1 normally.
    local -a modlist=(
        "aic_btusb=kernel/drivers/bluetooth/aic8800:${S}/src/USB/driver_fw/drivers/aic_btusb"
    )

    local -a modargs=(
        "KDIR=${KV_OUT_DIR}"
        "KVER=${KV_FULL}"
        "CONFIG_PLATFORM_UBUNTU=y"
        "CONFIG_USE_FW_REQUEST=n"
        "CONFIG_AIC8800_BTUSB_SUPPORT=m"
    )

    linux-mod-r1_src_compile

    # Radxa ships these userspace RF diagnostic tools in its separate aicrf-test package.
    emake -C "${S}/src/tools/aicrf_test" CROSS_COMPILE=
}

src_install() {
    # Stage the two Wi-Fi modules before linux-mod-r1_src_install so its
    # modules_post_process handles all three kernel modules together.
    insinto "/lib/modules/${KV_FULL}/kernel/drivers/net/wireless/aic8800"
    doins \
        "${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aic_load_fw.ko" \
        "${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aic8800_fdrv.ko"

    linux-mod-r1_src_install

    # Match Radxa's aic8800-firmware.install for the USB transport:
    # install every USB chipset firmware directory, not only D80.
    insinto /lib/firmware/aic8800_fw/USB
    doins -r "${S}/src/USB/driver_fw/fw/"*

    dobin "${S}/src/tools/aicrf_test/wifi_test"
    dobin "${S}/src/tools/aicrf_test/bt_test"
}

pkg_postinst() {
    linux-mod-r1_pkg_postinst
}
