EAPI=8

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
    sed -i 's/\r$//' "${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth.c"
    local patch
    # Apply against pristine aicbluetooth.c before the vendor path patch.
    eapply "${FILESDIR}/use-kernel-firmware-loader.patch"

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

    eapply "${FILESDIR}/force-kernel-firmware-loader.patch"
    eapply "${FILESDIR}/force-fdrv-firmware-loader.patch"

    # Keep USB worker scheduling independent of a forced CPU-1 affinity.
    local usb_source="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    sed -i \
        -e '/^[[:space:]]*int set_cpu_ret = 0;$/d' \
        -e '/set_cpu_ret = set_cpus_allowed_ptr(current, cpumask_of(1));/d' \
        -e '/set_cpu_ret is:%d/d' \
        -e '/change cpu to:%d/d' \
        "${usb_source}"

    # Loader command transport: preserve completion status and propagate TX errors.
    local loader_usb="${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicwf_usb.c"
    local loader_usb_h="${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicwf_usb.h"
    local loader_cmds="${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth_cmds.c"
    local loader_cmds_h="${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth_cmds.h"

    grep -Fq 'int msg_finished;' "${loader_usb_h}" || die "Unexpected aic_usb_dev layout"
    grep -Fq 'usb_dev->msg_finished = true;' "${loader_usb}" || die "Unexpected USB completion callback"
    grep -Fq 'usb_dev->msg_finished = false;' "${loader_usb}" || die "Unexpected USB message submission path"
    grep -Fq 'usb_dev->msg_finished, msecs_to_jiffies(CMD_TX_TIMEOUT)' "${loader_usb}" || die "Unexpected USB message wait"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len)' "${loader_cmds}" || die "Unexpected command TX implementation"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len);' "${loader_cmds_h}" || die "Unexpected command TX declaration"
    grep -Fq 'aicwf_set_cmd_tx((void *)(usbdev), cmd->a2e_msg, sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);' "${loader_cmds}" || die "Unexpected unconfirmed command path"

    sed -i '/int msg_finished;/a\    int msg_status;' "${loader_usb_h}"
    sed -i \
        -e 's/usb_dev->msg_finished = true;/WRITE_ONCE(usb_dev->msg_status, urb->status);\n    WRITE_ONCE(usb_dev->msg_finished, true);/' \
        -e 's/usb_dev->msg_finished = false;/WRITE_ONCE(usb_dev->msg_status, 0);\n    WRITE_ONCE(usb_dev->msg_finished, false);/' \
        -e 's/        usb_dev->msg_finished, msecs_to_jiffies(CMD_TX_TIMEOUT));/        READ_ONCE(usb_dev->msg_finished), msecs_to_jiffies(CMD_TX_TIMEOUT));/' \
        -e '/    if (usb_dev->msg_finished == false) {/i\    ret = READ_ONCE(usb_dev->msg_status);\n    if (ret)\n        goto exit;\n    ret = 0;\n' \
        -e 's/if (usb_dev->msg_finished == false)/if (!READ_ONCE(usb_dev->msg_finished))/' \
        "${loader_usb}"

    sed -i \
        -e 's/^void aicwf_set_cmd_tx(/int aicwf_set_cmd_tx(/' \
        -e 's/^    aicwf_bus_txmsg(bus, buffer, len + 8);/    return aicwf_bus_txmsg(bus, buffer, len + 8);/' \
        "${loader_cmds}"
    sed -i 's/^void aicwf_set_cmd_tx(/int aicwf_set_cmd_tx(/' "${loader_cmds_h}"

    sed -i \
        -e '/if(usbdev->bus_if->state == BUS_DOWN_ST) {/,/}/ s/return 0;/return -EIO;/' \
        -e '/cmd = kzalloc(sizeof(struct rwnx_cmd), nonblock ? GFP_ATOMIC : GFP_KERNEL);/a\    if (!cmd) {\n        rwnx_msg_free(msg, msg_params);\n        return -ENOMEM;\n    }' \
        -e 's/^        aicwf_set_cmd_tx((void *)(usbdev), cmd->a2e_msg, sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);/        ret = aicwf_set_cmd_tx((void *)(usbdev), cmd->a2e_msg, sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);/' \
        "${loader_cmds}"

    # WLAN command allocator: never busy-wait with local IRQs disabled, and
    # handle exhaustion at both call sites without dereferencing a NULL cmd.
    local msg_tx="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c"
    grep -Fq 'mdelay(100);' "${msg_tx}" || die "Unexpected WLAN command allocator"
    [[ $(grep -Fc 'cmd = rwnx_cmd_malloc();' "${msg_tx}") -eq 2 ]] || die "Unexpected WLAN command allocation call sites"
    sed -i \
        -e '/^[[:space:]]*mdelay(100);$/d' \
        -e '/cmd = rwnx_cmd_malloc();/a\    if (!cmd) {\n        rwnx_msg_free(rwnx_hw, msg_params);\n        return -ENOMEM;\n    }' \
        "${msg_tx}"

    # RX pool replenishment can run from USB completion context. Do not spin
    # for 10 ms while holding the pool spinlock with local IRQs disabled.
    local rx_prealloc="${S}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicwf_rx_prealloc.c"
    grep -Fq 'mdelay(10);' "${rx_prealloc}" || die "Unexpected RX preallocation low-water path"
    sed -i '/^[[:space:]]*mdelay(10);$/d' "${rx_prealloc}"

    # USB RX submission failures must not busy-wait in completion context.
    # The message-endpoint submitter must propagate errors, and its refill loop
    # must stop on failure instead of repeatedly reusing the returned buffer.
    local usb_rx="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    [[ $(grep -Fc 'mdelay(100);' "${usb_rx}") -eq 3 ]] || die "Unexpected USB RX submit failure paths"
    grep -Fq 'usb msg rx refill fail' "${usb_rx}" || die "Unexpected USB message RX refill loop"
    grep -Fq 'usb submit msg rx urb fail:%d' "${usb_rx}" || die "Unexpected USB message RX submit path"
    sed -i \
        -e '/^[[:space:]]*mdelay(100);$/d' \
        -e '/usb submit msg rx urb fail:/,/^    return 0;$/ s/^    return 0;$/    return ret;/' \
        -e '/usb msg rx refill fail/{n;N;s/if (usb_dev->state != USB_UP_ST)\n[[:space:]]*return;/return;/;}' \
        "${usb_rx}"

        eapply "${FILESDIR}/fix-usb-probe-lifecycle.patch"
        # Stop USB RX workers before platform teardown; keep rx_priv until teardown releases reorder state.
        eapply "${FILESDIR}/fix-usb-rx-lifecycle.patch"
        # Avoid host-controller packet rounding writing beyond firmware-loader skb tailroom.
        eapply "${FILESDIR}/fix-loader-bulk-rx-length.patch"
        # URB completion callbacks run in atomic context: never wait on the deinit semaphore there.
        eapply "${FILESDIR}/fix-usb-suspend-reboot-hang.patch"
eapply "${FILESDIR}/usb-async-cmd-worker-only.patch"
eapply "${FILESDIR}/usb-async-cmd-serialize.patch"
    # Keep WAIT_PUSH NONBLOCK commands owned by the worker until it dequeues them.
    eapply "${FILESDIR}/fix-nonblock-cmd-lifetime.patch"
    eapply "${FILESDIR}/usb-cmd-tx-mutex.patch"
    # Defer fire-and-forget firmware commands to cmd_wq; ndo_start_xmit may be atomic.
    eapply "${FILESDIR}/fix-atomic-mesh-cmd-tx.patch"
    # Stop command producers and synchronize cmd_wq before draining queued commands.
    eapply "${FILESDIR}/fix-cmd-manager-shutdown.patch"
    # FDRV USB command transport: retain the completion status and expose
    # the transport result to callers. Match source statements, not line
    # numbers, so preceding kernel patches cannot shift these edits.
    local fdrv_usb="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    local fdrv_usb_h="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.h"
    local fdrv_cmds="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
    local fdrv_cmds_h="${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_cmds.h"

    grep -Fq 'int msg_finished;' "${fdrv_usb_h}" || die "Unexpected FDRV USB device layout"
    grep -Fq 'struct mutex cmd_tx_lock;' "${fdrv_usb_h}" || die "FDRV command TX mutex missing"
    grep -Fq 'mutex_lock(&usbdev->cmd_tx_lock);' "${fdrv_cmds}" || die "FDRV command TX lock missing"
    grep -Fq 'usb_dev->msg_finished = true;' "${fdrv_usb}" || die "Unexpected FDRV USB completion callback"
    grep -Fq 'usb_dev->msg_finished = false;' "${fdrv_usb}" || die "Unexpected FDRV USB TX submission"
    grep -Fq 'usb_dev->msg_finished, msecs_to_jiffies(CMD_TX_TIMEOUT)' "${fdrv_usb}" || die "Unexpected FDRV USB completion wait"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len)' "${fdrv_cmds}" || die "Unexpected FDRV command TX function"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len);' "${fdrv_cmds_h}" || die "Unexpected FDRV command TX prototype"
    grep -Fq 'aicwf_bus_txmsg(bus, buffer, len + 8);' "${fdrv_cmds}" || die "Unexpected FDRV bus TX call"

    sed -i '/int msg_finished;/a\    int msg_status;' "${fdrv_usb_h}"
    sed -i \
        -e 's/usb_dev->msg_finished = true;/WRITE_ONCE(usb_dev->msg_status, urb->status);\n    WRITE_ONCE(usb_dev->msg_finished, true);/' \
        -e 's/usb_dev->msg_finished = false;/WRITE_ONCE(usb_dev->msg_status, 0);\n    WRITE_ONCE(usb_dev->msg_finished, false);/' \
        -e 's/        usb_dev->msg_finished, msecs_to_jiffies(CMD_TX_TIMEOUT));/        READ_ONCE(usb_dev->msg_finished), msecs_to_jiffies(CMD_TX_TIMEOUT));/' \
        -e '/    if (usb_dev->msg_finished == false) {/,/^    }/c\    ret = READ_ONCE(usb_dev->msg_status);\n    if (ret)\n        goto exit;\n    ret = 0;' \
        "${fdrv_usb}"

    sed -i \
        -e 's/^void aicwf_set_cmd_tx(/int aicwf_set_cmd_tx(/' \
        -e '/^int aicwf_set_cmd_tx/,/^}/ s/^[[:space:]]*u16 index = 0;/    u16 index = 0;\n    int ret;/' \
        -e '/^int aicwf_set_cmd_tx/,/^}/ s/^[[:space:]]*return;$/        return -EIO;/' \
        -e '/^int aicwf_set_cmd_tx/,/^}/ s/^[[:space:]]*aicwf_bus_txmsg(bus, buffer, len + 8);/    ret = aicwf_bus_txmsg(bus, buffer, len + 8);/' \
        -e '/^int aicwf_set_cmd_tx/,/^}/ s/^}$/    return ret;\n}/' \
        "${fdrv_cmds}"
    sed -i 's/^void aicwf_set_cmd_tx(/int aicwf_set_cmd_tx(/' "${fdrv_cmds_h}"

    # Propagate FDRV USB TX failures through both command-manager send paths.
    python3 "${FILESDIR}/fix-fdrv-cmd-tx-error.py" "${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
    python3 "${FILESDIR}/fix-cmd-manager-timeout-ownership.py" "${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv"
    python3 "${FILESDIR}/fix-cmd-queue-no-poll.py" "${fdrv_cmds}"
    # Confirmation buffers may be stack-owned: wait synchronously for prior commands.
    python3 "${FILESDIR}/fix-cmd-queue-cfm-sync.py" "${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv"

    grep -Fq 'int msg_status;' "${fdrv_usb_h}" || die "FDRV TX status field was not added"
    grep -Fq 'WRITE_ONCE(usb_dev->msg_status, urb->status);' "${fdrv_usb}" || die "FDRV USB completion status was not captured"
    grep -Fq 'READ_ONCE(usb_dev->msg_finished)' "${fdrv_usb}" || die "FDRV USB completion wait was not synchronized"
    grep -Fq 'int aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len)' "${fdrv_cmds}" || die "FDRV command TX return type was not changed"
    grep -Fq 'return -EIO;' "${fdrv_cmds}" || die "FDRV command TX down-state error was not added"
    grep -Fq 'ret = aicwf_bus_txmsg(bus, buffer, len + 8);' "${fdrv_cmds}" || die "FDRV bus TX result was not captured"
    grep -Fq 'int aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len);' "${fdrv_cmds_h}" || die "FDRV command TX prototype was not changed"
    eapply "${FILESDIR}/fix-usb-rx-scan-bounds.patch"
    eapply "${FILESDIR}/fix-fdrv-usb-rx-scan-bounds.patch"
    # Refill RX URBs from process context, never recursively from completion callbacks.
    python3 "${FILESDIR}/defer-usb-rx-urb-refill.py" "${usb_rx}"
    eapply "${FILESDIR}/fix-fdrv-tx-cfm-length.patch"
    # cfg80211 key callbacks changed from bool pairwise to nl80211_key_type in Linux 7.4.
    eapply "${FILESDIR}/fix-linux-7.4-cfg80211-key-type.patch"
    # Let cfg80211 provide the complete WEXT compatibility layer to wpa_supplicant.
    eapply "${FILESDIR}/use-cfg80211-wext-compat.patch"
    # Never report a connect request as successful when no firmware request was sent.
    eapply "${FILESDIR}/fix-connect-state-recovery.patch"
    python3 "${FILESDIR}/fix-scanu-cfm-status.py" "${S}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_msg_rx.c"
    eapply "${FILESDIR}/fix-scan-command-ownership.patch"
    eapply "${FILESDIR}/fix-stale-scan-busy.patch"
    eapply "${FILESDIR}/fix-sched-scan-request-memory.patch"
    eapply "${FILESDIR}/fix-close-on-usb-shutdown.patch"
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
