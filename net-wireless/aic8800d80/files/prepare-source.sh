#!/usr/bin/env bash
# Shared, distro-independent preparation of the pinned Radxa USB source.
# Usage: prepare-source.sh <source-tree> <patch-directory>
set -euo pipefail

SOURCE_DIR=${1:?source tree required}
PATCH_DIR=${2:?patch directory required}
[[ -d "$SOURCE_DIR" ]] || { echo "missing source tree: $SOURCE_DIR" >&2; exit 1; }
[[ -d "$PATCH_DIR" ]] || { echo "missing patch directory: $PATCH_DIR" >&2; exit 1; }
SOURCE_DIR="$(cd "$SOURCE_DIR" && pwd -P)"
PATCH_DIR="$(cd "$PATCH_DIR" && pwd -P)"

PREPARE_VERSION=14
PREPARED_MARKER="$SOURCE_DIR/.aic8800-prepared-v${PREPARE_VERSION}"

for old_marker in "$SOURCE_DIR"/.aic8800-prepared-v*; do
    [[ -e "$old_marker" ]] || continue
    [[ "$old_marker" == "$PREPARED_MARKER" ]] && continue
    echo "source tree has an older AIC8800 preparation marker: ${old_marker##*/}" >&2
    echo "unpack a pristine pinned source tree before preparation version ${PREPARE_VERSION}" >&2
    exit 1
done
verify_prepared() {
    local fdrv="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv"
    local loader="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800/aic_load_fw"
    grep -Fq 'aicwf_usb_stop_rx' "$fdrv/aicwf_usb.c" || return 1
    grep -Fq 'aicwf_rx_release' "$fdrv/aicwf_txrxif.c" || return 1
    grep -Fq 'round_down(skb_tailroom(skb), 1024)' "$loader/aicwf_usb.c" || return 1
    grep -Fq 'return -EBUSY;' "$fdrv/rwnx_main.c" || return 1
    grep -Fq 'req->ie_len = sme->ie_len;' "$fdrv/rwnx_msg_tx.c" || return 1
    grep -Fq 'CONFIG_PLATFORM_GENERIC ?= y' "$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800/Makefile" || return 1
    grep -Fq 'CONFIG_PLATFORM_GENERIC ?= y' "$SOURCE_DIR/src/USB/driver_fw/drivers/aic_btusb/Makefile" || return 1
    python3 "${PATCH_DIR}/validate-source.py" "$SOURCE_DIR"
}
if [[ -e "$PREPARED_MARKER" ]]; then
    verify_prepared || { echo "prepared-source marker exists but final invariants are missing" >&2; exit 1; }
    echo "AIC8800 source already prepared (version $PREPARE_VERSION)"
    exit 0
fi

TMP_DIR="$(mktemp -d "$SOURCE_DIR/.aic8800-prepare.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

fatal() {
    echo "AIC8800 preparation failed: $*" >&2
    exit 1
}

apply_patch() {
    local patch_file="$1"
    [[ -f "$patch_file" ]] || fatal "missing patch: $patch_file"
    [[ -s "$patch_file" ]] || return 0
    # Some Debian patch files contain no USB hunks; do not treat header-only
    # filtered patches as proof that a patch was previously applied.
    grep -q '^@@' "$patch_file" || return 0
    # --forward is idempotent for already-applied hunks and applies remaining
    # hunks after an interrupted preparation. The full-run marker handles a
    # second invocation without repeating source transformations.
    patch --batch --forward -p1 -d "$SOURCE_DIR" -i "$patch_file" ||
        fatal "patch did not apply cleanly: $patch_file"
}

prepare_source() {
    sed -i 's/\r$//' "${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth.c"
    local patch
    # Apply against pristine aicbluetooth.c before the vendor path patch.
    apply_patch "${PATCH_DIR}/use-kernel-firmware-loader.patch"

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
        filtered="${TMP_DIR}/${patch}.usb"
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
        ' "${SOURCE_DIR}/debian/patches/${patch}" > "${filtered}"
        [[ ! -s ${filtered} ]] || apply_patch "${filtered}"
    done

    apply_patch "${PATCH_DIR}/force-kernel-firmware-loader.patch"
    apply_patch "${PATCH_DIR}/force-fdrv-firmware-loader.patch"
    apply_patch "${PATCH_DIR}/make-platform-generic.patch"

    # Keep USB worker scheduling independent of a forced CPU-1 affinity.
    local usb_source="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    sed -i \
        -e '/^[[:space:]]*int set_cpu_ret = 0;$/d' \
        -e '/set_cpu_ret = set_cpus_allowed_ptr(current, cpumask_of(1));/d' \
        -e '/set_cpu_ret is:%d/d' \
        -e '/change cpu to:%d/d' \
        "${usb_source}"

    # Loader command transport: preserve completion status and propagate TX errors.
    local loader_usb="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicwf_usb.c"
    local loader_usb_h="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicwf_usb.h"
    local loader_cmds="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth_cmds.c"
    local loader_cmds_h="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicbluetooth_cmds.h"

    grep -Fq 'int msg_finished;' "${loader_usb_h}" || fatal "Unexpected aic_usb_dev layout"
    grep -Fq 'usb_dev->msg_finished = true;' "${loader_usb}" || fatal "Unexpected USB completion callback"
    grep -Fq 'usb_dev->msg_finished = false;' "${loader_usb}" || fatal "Unexpected USB message submission path"
    grep -Fq 'usb_dev->msg_finished, msecs_to_jiffies(CMD_TX_TIMEOUT)' "${loader_usb}" || fatal "Unexpected USB message wait"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len)' "${loader_cmds}" || fatal "Unexpected command TX implementation"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len);' "${loader_cmds_h}" || fatal "Unexpected command TX declaration"
    grep -Fq 'aicwf_set_cmd_tx((void *)(usbdev), cmd->a2e_msg, sizeof(struct lmac_msg) + cmd->a2e_msg->param_len);' "${loader_cmds}" || fatal "Unexpected unconfirmed command path"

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
    local msg_tx="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_msg_tx.c"
    grep -Fq 'mdelay(100);' "${msg_tx}" || fatal "Unexpected WLAN command allocator"
    [[ $(grep -Fc 'cmd = rwnx_cmd_malloc();' "${msg_tx}") -eq 2 ]] || fatal "Unexpected WLAN command allocation call sites"
    sed -i \
        -e '/^[[:space:]]*mdelay(100);$/d' \
        -e '/cmd = rwnx_cmd_malloc();/a\    if (!cmd) {\n        rwnx_msg_free(rwnx_hw, msg_params);\n        return -ENOMEM;\n    }' \
        "${msg_tx}"

    # RX pool replenishment can run from USB completion context. Do not spin
    # for 10 ms while holding the pool spinlock with local IRQs disabled.
    local rx_prealloc="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic_load_fw/aicwf_rx_prealloc.c"
    grep -Fq 'mdelay(10);' "${rx_prealloc}" || fatal "Unexpected RX preallocation low-water path"
    sed -i '/^[[:space:]]*mdelay(10);$/d' "${rx_prealloc}"

    # USB RX submission failures must not busy-wait in completion context.
    # The message-endpoint submitter must propagate errors, and its refill loop
    # must stop on failure instead of repeatedly reusing the returned buffer.
    local usb_rx="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    [[ $(grep -Fc 'mdelay(100);' "${usb_rx}") -eq 3 ]] || fatal "Unexpected USB RX submit failure paths"
    grep -Fq 'usb msg rx refill fail' "${usb_rx}" || fatal "Unexpected USB message RX refill loop"
    grep -Fq 'usb submit msg rx urb fail:%d' "${usb_rx}" || fatal "Unexpected USB message RX submit path"
    sed -i \
        -e '/^[[:space:]]*mdelay(100);$/d' \
        -e '/usb submit msg rx urb fail:/,/^    return 0;$/ s/^    return 0;$/    return ret;/' \
        -e '/usb msg rx refill fail/{n;N;s/if (usb_dev->state != USB_UP_ST)\n[[:space:]]*return;/return;/;}' \
        "${usb_rx}"

        apply_patch "${PATCH_DIR}/fix-usb-probe-lifecycle.patch"
        # Stop USB RX workers before platform teardown; keep rx_priv until teardown releases reorder state.
        apply_patch "${PATCH_DIR}/fix-usb-rx-lifecycle.patch"
        # Avoid host-controller packet rounding writing beyond firmware-loader skb tailroom.
        apply_patch "${PATCH_DIR}/fix-loader-bulk-rx-length.patch"
        # Keep semaphore ownership in process context; URB completions only publish disconnect state.
        apply_patch "${PATCH_DIR}/fix-usb-suspend-reboot-hang.patch"
apply_patch "${PATCH_DIR}/usb-async-cmd-worker-only.patch"
apply_patch "${PATCH_DIR}/usb-async-cmd-serialize.patch"
    # Keep WAIT_PUSH NONBLOCK commands owned by the worker until it dequeues them.
    apply_patch "${PATCH_DIR}/fix-nonblock-cmd-lifetime.patch"
    apply_patch "${PATCH_DIR}/usb-cmd-tx-mutex.patch"
    # Defer fire-and-forget firmware commands to cmd_wq; ndo_start_xmit may be atomic.
    apply_patch "${PATCH_DIR}/fix-atomic-mesh-cmd-tx.patch"
    # Stop command producers and synchronize cmd_wq before draining queued commands.
    apply_patch "${PATCH_DIR}/fix-cmd-manager-shutdown.patch"
    # FDRV USB command transport: retain the completion status and expose
    # the transport result to callers. Match source statements, not line
    # numbers, so preceding kernel patches cannot shift these edits.
    local fdrv_usb="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.c"
    local fdrv_usb_h="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aicwf_usb.h"
    local fdrv_cmds="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
    local fdrv_cmds_h="${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_cmds.h"

    grep -Fq 'int msg_finished;' "${fdrv_usb_h}" || fatal "Unexpected FDRV USB device layout"
    grep -Fq 'struct mutex cmd_tx_lock;' "${fdrv_usb_h}" || fatal "FDRV command TX mutex missing"
    grep -Fq 'mutex_lock(&usbdev->cmd_tx_lock);' "${fdrv_cmds}" || fatal "FDRV command TX lock missing"
    grep -Fq 'usb_dev->msg_finished = true;' "${fdrv_usb}" || fatal "Unexpected FDRV USB completion callback"
    grep -Fq 'usb_dev->msg_finished = false;' "${fdrv_usb}" || fatal "Unexpected FDRV USB TX submission"
    grep -Fq 'usb_dev->msg_finished, msecs_to_jiffies(CMD_TX_TIMEOUT)' "${fdrv_usb}" || fatal "Unexpected FDRV USB completion wait"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len)' "${fdrv_cmds}" || fatal "Unexpected FDRV command TX function"
    grep -Fq 'void aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len);' "${fdrv_cmds_h}" || fatal "Unexpected FDRV command TX prototype"
    grep -Fq 'aicwf_bus_txmsg(bus, buffer, len + 8);' "${fdrv_cmds}" || fatal "Unexpected FDRV bus TX call"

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
    python3 "${PATCH_DIR}/fix-fdrv-cmd-tx-error.py" "${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_cmds.c"
    python3 "${PATCH_DIR}/fix-cmd-manager-timeout-ownership.py" "${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv"
    python3 "${PATCH_DIR}/fix-cmd-queue-no-poll.py" "${fdrv_cmds}"
    # Confirmation buffers may be stack-owned: wait synchronously for prior commands.
    python3 "${PATCH_DIR}/fix-cmd-queue-cfm-sync.py" "${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv"

    grep -Fq 'int msg_status;' "${fdrv_usb_h}" || fatal "FDRV TX status field was not added"
    grep -Fq 'WRITE_ONCE(usb_dev->msg_status, urb->status);' "${fdrv_usb}" || fatal "FDRV USB completion status was not captured"
    grep -Fq 'READ_ONCE(usb_dev->msg_finished)' "${fdrv_usb}" || fatal "FDRV USB completion wait was not synchronized"
    grep -Fq 'int aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len)' "${fdrv_cmds}" || fatal "FDRV command TX return type was not changed"
    grep -Fq 'return -EIO;' "${fdrv_cmds}" || fatal "FDRV command TX down-state error was not added"
    grep -Fq 'ret = aicwf_bus_txmsg(bus, buffer, len + 8);' "${fdrv_cmds}" || fatal "FDRV bus TX result was not captured"
    grep -Fq 'int aicwf_set_cmd_tx(void *dev, struct lmac_msg *msg, uint len);' "${fdrv_cmds_h}" || fatal "FDRV command TX prototype was not changed"
    apply_patch "${PATCH_DIR}/fix-usb-rx-scan-bounds.patch"
    apply_patch "${PATCH_DIR}/fix-fdrv-usb-rx-scan-bounds.patch"
    # Refill RX URBs from process context, never recursively from completion callbacks.
    python3 "${PATCH_DIR}/defer-usb-rx-urb-refill.py" "${usb_rx}"
    apply_patch "${PATCH_DIR}/fix-fdrv-tx-cfm-length.patch"
    # cfg80211 key callbacks changed from bool pairwise to nl80211_key_type in Linux 7.4.
    apply_patch "${PATCH_DIR}/fix-linux-7.4-cfg80211-key-type.patch"
    # Preserve AIC WEXT handlers and fill their missing standard ioctls from cfg80211.
    apply_patch "${PATCH_DIR}/use-cfg80211-wext-compat.patch"
    # Never report a connect request as successful when no firmware request was sent.
    apply_patch "${PATCH_DIR}/fix-connect-state-recovery.patch"
    python3 "${PATCH_DIR}/fix-scanu-cfm-status.py" "${SOURCE_DIR}/src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/rwnx_msg_rx.c"
    apply_patch "${PATCH_DIR}/fix-scan-command-ownership.patch"
    apply_patch "${PATCH_DIR}/fix-stale-scan-busy.patch"
    apply_patch "${PATCH_DIR}/fix-sched-scan-request-memory.patch"
    apply_patch "${PATCH_DIR}/fix-close-on-usb-shutdown.patch"
    python3 "${PATCH_DIR}/fix-explicit-fallthrough.py" "${SOURCE_DIR}"
    apply_patch "${PATCH_DIR}/fix-priv-cmd-vmalloc-include.patch"

    verify_prepared || fatal "prepared source does not satisfy final invariants"
    : > "$PREPARED_MARKER"
}

prepare_source
