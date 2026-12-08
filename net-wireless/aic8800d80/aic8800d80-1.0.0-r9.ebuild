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

src_prepare() {
    local patch

    for patch in "${FILESDIR}"/[0-9][0-9][0-9][0-9]-*.patch; do
        eapply "${patch}"
    done

    eapply_user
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
