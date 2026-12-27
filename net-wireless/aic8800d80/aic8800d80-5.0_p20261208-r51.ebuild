EAPI=8

BDEPEND="dev-lang/python sys-devel/patch"

inherit git-r3 linux-mod-r1

DESCRIPTION="AICsemi AIC8800D80 USB WLAN driver, firmware loader and Bluetooth HCI transport"
HOMEPAGE="https://github.com/radxa-pkg/aic8800"

EGIT_REPO_URI="https://github.com/radxa-pkg/aic8800.git"
EGIT_BRANCH="main"
EGIT_COMMIT="09e8436256e4797706a4b87d30f54ec0ace2a8dd"
S="${WORKDIR}/${P}"

PROPERTIES=""

LICENSE="GPL-2"
SLOT="0"
KEYWORDS="amd64"
IUSE="+wext"

CONFIG_CHECK="USB CFG80211 BT"

pkg_setup() {
    use wext && CONFIG_CHECK+=" CFG80211_WEXT"
    linux-mod-r1_pkg_setup
}

src_prepare() {
    # The same preparation pipeline is used by Gentoo, Debian/DKMS and DSM packaging.
    bash "${FILESDIR}/prepare-source.sh" "${S}" "${FILESDIR}"
    eapply_user
}

src_compile() {
    local wifi_dir="${S}/src/USB/driver_fw/drivers/aic8800"
    local wext=n
    use wext && wext=y
    emake -C "${wifi_dir}" \
        KDIR="${KV_OUT_DIR}" \
        KVER="${KV_FULL}" \
        ARCH=x86 \
        CROSS_COMPILE= \
        CONFIG_PLATFORM_UBUNTU=y \
        CONFIG_USE_FW_REQUEST=y \
        CONFIG_PREALLOC_RX_SKB=y \
        CONFIG_PREALLOC_TXQ=y \
        CONFIG_TXRX_THREAD_PRIO=n \
        CONFIG_USE_WIRELESS_EXT=${wext}

    local -a modlist=(
        "aic_btusb=kernel/drivers/bluetooth/aic8800:${S}/src/USB/driver_fw/drivers/aic_btusb"
    )
    local -a modargs=(
        "KDIR=${KV_OUT_DIR}"
        "KVER=${KV_FULL}"
        "CONFIG_PLATFORM_UBUNTU=y"
        "CONFIG_USE_FW_REQUEST=y"
        "CONFIG_AIC8800_BTUSB_SUPPORT=m"
    )
    linux-mod-r1_src_compile
    emake -C "${S}/src/tools/aicrf_test" CROSS_COMPILE=
}

src_install() {
    insinto "/lib/modules/${KV_FULL}/kernel/drivers/net/wireless/aic8800"
    doins \
        "${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aic_load_fw.ko" \
        "${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aic8800_fdrv.ko"
    linux-mod-r1_src_install
    insinto /lib/firmware/aic8800_fw/USB
    doins -r "${S}/src/USB/driver_fw/fw/"*
    dobin "${S}/src/tools/aicrf_test/wifi_test"
    dobin "${S}/src/tools/aicrf_test/bt_test"
}

pkg_postinst() {
    linux-mod-r1_pkg_postinst
}
