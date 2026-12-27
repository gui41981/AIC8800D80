#!/usr/bin/env bash
# Build the AIC8800D80 USB modules against an arbitrary Linux kernel build tree.
# Usage: KDIR=... KVER=... ARCH=x86 [CROSS_COMPILE=...] BUILD_BT=y build-modules.sh <prepared-source>
set -euo pipefail

SOURCE_DIR=${1:?prepared source tree required}
SOURCE_DIR="$(cd "$SOURCE_DIR" && pwd -P)"
KDIR=${KDIR:?KDIR must name the target kernel build tree}
KDIR="$(cd "$KDIR" && pwd -P)"
KVER=${KVER:?KVER must be the exact target kernel release}
ARCH=${ARCH:-x86}
CROSS_COMPILE=${CROSS_COMPILE:-}
JOBS=${JOBS:-1}
BUILD_BT=${BUILD_BT:-y}
CONFIG_PLATFORM_GENERIC=${CONFIG_PLATFORM_GENERIC:-y}
CONFIG_USE_FW_REQUEST=${CONFIG_USE_FW_REQUEST:-y}
CONFIG_PREALLOC_RX_SKB=${CONFIG_PREALLOC_RX_SKB:-y}
CONFIG_PREALLOC_TXQ=${CONFIG_PREALLOC_TXQ:-y}
CONFIG_TXRX_THREAD_PRIO=${CONFIG_TXRX_THREAD_PRIO:-n}
CONFIG_USE_WIRELESS_EXT=${CONFIG_USE_WIRELESS_EXT:-n}

fatal() {
    echo "AIC8800 module build failed: $*" >&2
    exit 1
}

[[ -d "$SOURCE_DIR" ]] || fatal "source directory does not exist: $SOURCE_DIR"
[[ -d "$KDIR" && -f "$KDIR/Makefile" ]] || fatal "kernel build tree is incomplete: $KDIR"
actual_kver="$(make -s -C "$KDIR" ARCH="$ARCH" CROSS_COMPILE="$CROSS_COMPILE" kernelrelease)" || fatal "cannot read kernel release from $KDIR"
[[ "$actual_kver" == "$KVER" ]] || fatal "KVER mismatch: requested $KVER, kernel tree reports $actual_kver"
if [[ -f "$KDIR/include/config/auto.conf" ]]; then
    grep -Fq 'CONFIG_MODULES=y' "$KDIR/include/config/auto.conf" || fatal "target kernel has CONFIG_MODULES disabled"
elif [[ -f "$KDIR/include/generated/autoconf.h" ]]; then
    grep -Fq '#define CONFIG_MODULES 1' "$KDIR/include/generated/autoconf.h" || fatal "target kernel has CONFIG_MODULES disabled"
else
    fatal "kernel configuration headers are missing from $KDIR"
fi
if [[ -f "$KDIR/include/config/auto.conf" ]]; then
    grep -Eq '^CONFIG_USB=(y|m)[[ -f "$SOURCE_DIR/.aic8800-prepared-v2" ]] || fatal "run prepare-source.sh before building"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fatal "JOBS must be a positive integer"
[[ "$BUILD_BT" == y || "$BUILD_BT" == n ]] || fatal "BUILD_BT must be y or n"
[[ "$CONFIG_PLATFORM_GENERIC" == y || "$CONFIG_PLATFORM_GENERIC" == n ]] || fatal "CONFIG_PLATFORM_GENERIC must be y or n"
[[ "$CONFIG_USE_WIRELESS_EXT" == y || "$CONFIG_USE_WIRELESS_EXT" == n ]] || fatal "CONFIG_USE_WIRELESS_EXT must be y or n"

WIFI_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800"
BT_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic_btusb"
[[ -f "$WIFI_DIR/Makefile" ]] || fatal "Wi-Fi module Makefile is missing"
[[ -f "$BT_DIR/Makefile" ]] || fatal "Bluetooth module Makefile is missing"

# Portage supplies MAKEOPTS; Debian/DKMS and DSM builds can supply JOBS.
if [[ -n "${MAKEOPTS:-}" ]]; then
    export MAKEFLAGS="$MAKEOPTS"
elif [[ -z "${MAKEFLAGS:-}" ]]; then
    export MAKEFLAGS="-j$JOBS"
fi

echo "Building AIC8800D80 modules"
echo "  KDIR=$KDIR"
echo "  KVER=$KVER ARCH=$ARCH CROSS_COMPILE=$CROSS_COMPILE"
echo "  BUILD_BT=$BUILD_BT WEXT=$CONFIG_USE_WIRELESS_EXT JOBS=$JOBS"

make -C "$WIFI_DIR" \
    KDIR="$KDIR" \
    KVER="$KVER" \
    ARCH="$ARCH" \
    CROSS_COMPILE="$CROSS_COMPILE" \
    CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
    CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
    CONFIG_PREALLOC_RX_SKB="$CONFIG_PREALLOC_RX_SKB" \
    CONFIG_PREALLOC_TXQ="$CONFIG_PREALLOC_TXQ" \
    CONFIG_TXRX_THREAD_PRIO="$CONFIG_TXRX_THREAD_PRIO" \
    CONFIG_USE_WIRELESS_EXT="$CONFIG_USE_WIRELESS_EXT"

[[ -s "$WIFI_DIR/aic_load_fw/aic_load_fw.ko" ]] || fatal "aic_load_fw.ko was not produced"
[[ -s "$WIFI_DIR/aic8800_fdrv/aic8800_fdrv.ko" ]] || fatal "aic8800_fdrv.ko was not produced"

if [[ "$BUILD_BT" == y ]]; then
    make -C "$BT_DIR" \
        KDIR="$KDIR" \
        KVER="$KVER" \
        ARCH="$ARCH" \
        CROSS_COMPILE="$CROSS_COMPILE" \
        CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
        CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
        CONFIG_AIC8800_BTUSB_SUPPORT=m
    [[ -s "$BT_DIR/aic_btusb.ko" ]] || fatal "aic_btusb.ko was not produced"
fi

echo "AIC8800 module build completed"
 "$KDIR/include/config/auto.conf" || fatal "target kernel lacks USB support"
    grep -Eq '^CONFIG_CFG80211=(y|m)[[ -f "$SOURCE_DIR/.aic8800-prepared-v2" ]] || fatal "run prepare-source.sh before building"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fatal "JOBS must be a positive integer"
[[ "$BUILD_BT" == y || "$BUILD_BT" == n ]] || fatal "BUILD_BT must be y or n"
[[ "$CONFIG_PLATFORM_GENERIC" == y || "$CONFIG_PLATFORM_GENERIC" == n ]] || fatal "CONFIG_PLATFORM_GENERIC must be y or n"
[[ "$CONFIG_USE_WIRELESS_EXT" == y || "$CONFIG_USE_WIRELESS_EXT" == n ]] || fatal "CONFIG_USE_WIRELESS_EXT must be y or n"

WIFI_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800"
BT_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic_btusb"
[[ -f "$WIFI_DIR/Makefile" ]] || fatal "Wi-Fi module Makefile is missing"
[[ -f "$BT_DIR/Makefile" ]] || fatal "Bluetooth module Makefile is missing"

# Portage supplies MAKEOPTS; Debian/DKMS and DSM builds can supply JOBS.
if [[ -n "${MAKEOPTS:-}" ]]; then
    export MAKEFLAGS="$MAKEOPTS"
elif [[ -z "${MAKEFLAGS:-}" ]]; then
    export MAKEFLAGS="-j$JOBS"
fi

echo "Building AIC8800D80 modules"
echo "  KDIR=$KDIR"
echo "  KVER=$KVER ARCH=$ARCH CROSS_COMPILE=$CROSS_COMPILE"
echo "  BUILD_BT=$BUILD_BT WEXT=$CONFIG_USE_WIRELESS_EXT JOBS=$JOBS"

make -C "$WIFI_DIR" \
    KDIR="$KDIR" \
    KVER="$KVER" \
    ARCH="$ARCH" \
    CROSS_COMPILE="$CROSS_COMPILE" \
    CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
    CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
    CONFIG_PREALLOC_RX_SKB="$CONFIG_PREALLOC_RX_SKB" \
    CONFIG_PREALLOC_TXQ="$CONFIG_PREALLOC_TXQ" \
    CONFIG_TXRX_THREAD_PRIO="$CONFIG_TXRX_THREAD_PRIO" \
    CONFIG_USE_WIRELESS_EXT="$CONFIG_USE_WIRELESS_EXT"

[[ -s "$WIFI_DIR/aic_load_fw/aic_load_fw.ko" ]] || fatal "aic_load_fw.ko was not produced"
[[ -s "$WIFI_DIR/aic8800_fdrv/aic8800_fdrv.ko" ]] || fatal "aic8800_fdrv.ko was not produced"

if [[ "$BUILD_BT" == y ]]; then
    make -C "$BT_DIR" \
        KDIR="$KDIR" \
        KVER="$KVER" \
        ARCH="$ARCH" \
        CROSS_COMPILE="$CROSS_COMPILE" \
        CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
        CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
        CONFIG_AIC8800_BTUSB_SUPPORT=m
    [[ -s "$BT_DIR/aic_btusb.ko" ]] || fatal "aic_btusb.ko was not produced"
fi

echo "AIC8800 module build completed"
 "$KDIR/include/config/auto.conf" || fatal "target kernel lacks cfg80211"
    if [[ "$CONFIG_USE_FW_REQUEST" == y ]]; then
        grep -Eq '^CONFIG_FW_LOADER=(y|m)[[ -f "$SOURCE_DIR/.aic8800-prepared-v2" ]] || fatal "run prepare-source.sh before building"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fatal "JOBS must be a positive integer"
[[ "$BUILD_BT" == y || "$BUILD_BT" == n ]] || fatal "BUILD_BT must be y or n"
[[ "$CONFIG_PLATFORM_GENERIC" == y || "$CONFIG_PLATFORM_GENERIC" == n ]] || fatal "CONFIG_PLATFORM_GENERIC must be y or n"
[[ "$CONFIG_USE_WIRELESS_EXT" == y || "$CONFIG_USE_WIRELESS_EXT" == n ]] || fatal "CONFIG_USE_WIRELESS_EXT must be y or n"

WIFI_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800"
BT_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic_btusb"
[[ -f "$WIFI_DIR/Makefile" ]] || fatal "Wi-Fi module Makefile is missing"
[[ -f "$BT_DIR/Makefile" ]] || fatal "Bluetooth module Makefile is missing"

# Portage supplies MAKEOPTS; Debian/DKMS and DSM builds can supply JOBS.
if [[ -n "${MAKEOPTS:-}" ]]; then
    export MAKEFLAGS="$MAKEOPTS"
elif [[ -z "${MAKEFLAGS:-}" ]]; then
    export MAKEFLAGS="-j$JOBS"
fi

echo "Building AIC8800D80 modules"
echo "  KDIR=$KDIR"
echo "  KVER=$KVER ARCH=$ARCH CROSS_COMPILE=$CROSS_COMPILE"
echo "  BUILD_BT=$BUILD_BT WEXT=$CONFIG_USE_WIRELESS_EXT JOBS=$JOBS"

make -C "$WIFI_DIR" \
    KDIR="$KDIR" \
    KVER="$KVER" \
    ARCH="$ARCH" \
    CROSS_COMPILE="$CROSS_COMPILE" \
    CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
    CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
    CONFIG_PREALLOC_RX_SKB="$CONFIG_PREALLOC_RX_SKB" \
    CONFIG_PREALLOC_TXQ="$CONFIG_PREALLOC_TXQ" \
    CONFIG_TXRX_THREAD_PRIO="$CONFIG_TXRX_THREAD_PRIO" \
    CONFIG_USE_WIRELESS_EXT="$CONFIG_USE_WIRELESS_EXT"

[[ -s "$WIFI_DIR/aic_load_fw/aic_load_fw.ko" ]] || fatal "aic_load_fw.ko was not produced"
[[ -s "$WIFI_DIR/aic8800_fdrv/aic8800_fdrv.ko" ]] || fatal "aic8800_fdrv.ko was not produced"

if [[ "$BUILD_BT" == y ]]; then
    make -C "$BT_DIR" \
        KDIR="$KDIR" \
        KVER="$KVER" \
        ARCH="$ARCH" \
        CROSS_COMPILE="$CROSS_COMPILE" \
        CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
        CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
        CONFIG_AIC8800_BTUSB_SUPPORT=m
    [[ -s "$BT_DIR/aic_btusb.ko" ]] || fatal "aic_btusb.ko was not produced"
fi

echo "AIC8800 module build completed"
 "$KDIR/include/config/auto.conf" || fatal "target kernel lacks firmware loader support"
    fi
    if [[ "$BUILD_BT" == y ]]; then
        grep -Eq '^CONFIG_BT=(y|m)[[ -f "$SOURCE_DIR/.aic8800-prepared-v2" ]] || fatal "run prepare-source.sh before building"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fatal "JOBS must be a positive integer"
[[ "$BUILD_BT" == y || "$BUILD_BT" == n ]] || fatal "BUILD_BT must be y or n"
[[ "$CONFIG_PLATFORM_GENERIC" == y || "$CONFIG_PLATFORM_GENERIC" == n ]] || fatal "CONFIG_PLATFORM_GENERIC must be y or n"
[[ "$CONFIG_USE_WIRELESS_EXT" == y || "$CONFIG_USE_WIRELESS_EXT" == n ]] || fatal "CONFIG_USE_WIRELESS_EXT must be y or n"

WIFI_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800"
BT_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic_btusb"
[[ -f "$WIFI_DIR/Makefile" ]] || fatal "Wi-Fi module Makefile is missing"
[[ -f "$BT_DIR/Makefile" ]] || fatal "Bluetooth module Makefile is missing"

# Portage supplies MAKEOPTS; Debian/DKMS and DSM builds can supply JOBS.
if [[ -n "${MAKEOPTS:-}" ]]; then
    export MAKEFLAGS="$MAKEOPTS"
elif [[ -z "${MAKEFLAGS:-}" ]]; then
    export MAKEFLAGS="-j$JOBS"
fi

echo "Building AIC8800D80 modules"
echo "  KDIR=$KDIR"
echo "  KVER=$KVER ARCH=$ARCH CROSS_COMPILE=$CROSS_COMPILE"
echo "  BUILD_BT=$BUILD_BT WEXT=$CONFIG_USE_WIRELESS_EXT JOBS=$JOBS"

make -C "$WIFI_DIR" \
    KDIR="$KDIR" \
    KVER="$KVER" \
    ARCH="$ARCH" \
    CROSS_COMPILE="$CROSS_COMPILE" \
    CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
    CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
    CONFIG_PREALLOC_RX_SKB="$CONFIG_PREALLOC_RX_SKB" \
    CONFIG_PREALLOC_TXQ="$CONFIG_PREALLOC_TXQ" \
    CONFIG_TXRX_THREAD_PRIO="$CONFIG_TXRX_THREAD_PRIO" \
    CONFIG_USE_WIRELESS_EXT="$CONFIG_USE_WIRELESS_EXT"

[[ -s "$WIFI_DIR/aic_load_fw/aic_load_fw.ko" ]] || fatal "aic_load_fw.ko was not produced"
[[ -s "$WIFI_DIR/aic8800_fdrv/aic8800_fdrv.ko" ]] || fatal "aic8800_fdrv.ko was not produced"

if [[ "$BUILD_BT" == y ]]; then
    make -C "$BT_DIR" \
        KDIR="$KDIR" \
        KVER="$KVER" \
        ARCH="$ARCH" \
        CROSS_COMPILE="$CROSS_COMPILE" \
        CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
        CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
        CONFIG_AIC8800_BTUSB_SUPPORT=m
    [[ -s "$BT_DIR/aic_btusb.ko" ]] || fatal "aic_btusb.ko was not produced"
fi

echo "AIC8800 module build completed"
 "$KDIR/include/config/auto.conf" || fatal "target kernel lacks Bluetooth core"
    fi
    if [[ "$CONFIG_USE_WIRELESS_EXT" == y ]]; then
        grep -Fq 'CONFIG_CFG80211_WEXT=y' "$KDIR/include/config/auto.conf" ||
            fatal "WEXT requested but target kernel lacks CONFIG_CFG80211_WEXT"
    fi
else
    grep -Fq '#define CONFIG_USB 1' "$KDIR/include/generated/autoconf.h" || fatal "target kernel lacks USB support"
    grep -Eq '#define CONFIG_CFG80211(_MODULE)? 1' "$KDIR/include/generated/autoconf.h" || fatal "target kernel lacks cfg80211"
    if [[ "$CONFIG_USE_FW_REQUEST" == y ]]; then
        grep -Eq '#define CONFIG_FW_LOADER(_MODULE)? 1' "$KDIR/include/generated/autoconf.h" || fatal "target kernel lacks firmware loader support"
    fi
    if [[ "$BUILD_BT" == y ]]; then
        grep -Eq '#define CONFIG_BT(_MODULE)? 1' "$KDIR/include/generated/autoconf.h" || fatal "target kernel lacks Bluetooth core"
    fi
    if [[ "$CONFIG_USE_WIRELESS_EXT" == y ]]; then
        grep -Fq '#define CONFIG_CFG80211_WEXT 1' "$KDIR/include/generated/autoconf.h" ||
            fatal "WEXT requested but target kernel lacks CONFIG_CFG80211_WEXT"
    fi
fi
[[ -f "$SOURCE_DIR/.aic8800-prepared-v2" ]] || fatal "run prepare-source.sh before building"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fatal "JOBS must be a positive integer"
[[ "$BUILD_BT" == y || "$BUILD_BT" == n ]] || fatal "BUILD_BT must be y or n"
[[ "$CONFIG_PLATFORM_GENERIC" == y || "$CONFIG_PLATFORM_GENERIC" == n ]] || fatal "CONFIG_PLATFORM_GENERIC must be y or n"
[[ "$CONFIG_USE_WIRELESS_EXT" == y || "$CONFIG_USE_WIRELESS_EXT" == n ]] || fatal "CONFIG_USE_WIRELESS_EXT must be y or n"

WIFI_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic8800"
BT_DIR="$SOURCE_DIR/src/USB/driver_fw/drivers/aic_btusb"
[[ -f "$WIFI_DIR/Makefile" ]] || fatal "Wi-Fi module Makefile is missing"
[[ -f "$BT_DIR/Makefile" ]] || fatal "Bluetooth module Makefile is missing"

# Portage supplies MAKEOPTS; Debian/DKMS and DSM builds can supply JOBS.
if [[ -n "${MAKEOPTS:-}" ]]; then
    export MAKEFLAGS="$MAKEOPTS"
elif [[ -z "${MAKEFLAGS:-}" ]]; then
    export MAKEFLAGS="-j$JOBS"
fi

echo "Building AIC8800D80 modules"
echo "  KDIR=$KDIR"
echo "  KVER=$KVER ARCH=$ARCH CROSS_COMPILE=$CROSS_COMPILE"
echo "  BUILD_BT=$BUILD_BT WEXT=$CONFIG_USE_WIRELESS_EXT JOBS=$JOBS"

make -C "$WIFI_DIR" \
    KDIR="$KDIR" \
    KVER="$KVER" \
    ARCH="$ARCH" \
    CROSS_COMPILE="$CROSS_COMPILE" \
    CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
    CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
    CONFIG_PREALLOC_RX_SKB="$CONFIG_PREALLOC_RX_SKB" \
    CONFIG_PREALLOC_TXQ="$CONFIG_PREALLOC_TXQ" \
    CONFIG_TXRX_THREAD_PRIO="$CONFIG_TXRX_THREAD_PRIO" \
    CONFIG_USE_WIRELESS_EXT="$CONFIG_USE_WIRELESS_EXT"

[[ -s "$WIFI_DIR/aic_load_fw/aic_load_fw.ko" ]] || fatal "aic_load_fw.ko was not produced"
[[ -s "$WIFI_DIR/aic8800_fdrv/aic8800_fdrv.ko" ]] || fatal "aic8800_fdrv.ko was not produced"

if [[ "$BUILD_BT" == y ]]; then
    make -C "$BT_DIR" \
        KDIR="$KDIR" \
        KVER="$KVER" \
        ARCH="$ARCH" \
        CROSS_COMPILE="$CROSS_COMPILE" \
        CONFIG_PLATFORM_GENERIC="$CONFIG_PLATFORM_GENERIC" \
        CONFIG_USE_FW_REQUEST="$CONFIG_USE_FW_REQUEST" \
        CONFIG_AIC8800_BTUSB_SUPPORT=m
    [[ -s "$BT_DIR/aic_btusb.ko" ]] || fatal "aic_btusb.ko was not produced"
fi

echo "AIC8800 module build completed"
