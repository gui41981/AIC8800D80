# AIC8800D80 Gentoo ebuild

This overlay package is rebuilt from the Radxa-maintained AIC8800 USB driver.

- Upstream: https://github.com/radxa-pkg/aic8800
- Pinned source commit: `09e8436256e4797706a4b87d30f54ec0ace2a8dd`
- Source commit date: 2026-12-08 (committer timestamp)
- Target kernel: Linux 7.3.8 (the user's current kernel; compilation still needs validation)
- Firmware family: AIC8800D80 U02

## Modules

The ebuild builds and installs all three upstream USB modules:

- `aic_load_fw`: USB firmware loader and D80 patch/configuration upload.
- `aic8800_fdrv`: WLAN driver.
- `aic_btusb`: Bluetooth USB HCI transport, using the BlueZ configuration.

The build keeps Radxa's parent-Makefile defaults for RX skb and TX queue
preallocation instead of silently changing them by building the subdirectories
independently.

The D80 U02 firmware files are installed under:

`/lib/firmware/aic8800_fw/USB/aic8800D80/`

## Upstream patches applied

The ebuild extracts and applies only the USB-file sections of the corresponding
patches already present in the pinned Radxa source tree, in Debian series order:

- USB firmware path (the loader source's CRLF line endings are normalized before applying this patch)
- USB build warning fixes
- BlueZ default for `aic_btusb`
- removal of nested `nproc` parallelism from the USB build
- USB-specific hunks from the Linux 6.1, 6.12, 6.14, 6.17, 6.19, 7.1, 7.2 and 7.3 compatibility patches
- firmware-path overlap fix

The USB suspend/reboot patch is deliberately not applied: it removes existing
disconnect synchronization and changes USB teardown behavior. The 7.4 patch
is not applied to the Linux 7.3.8 target. The missing-ID patch for `368b:8d81`
is also omitted because this package targets the user's `a69c` device IDs.

## CPU affinity

The upstream `CONFIG_TXRX_THREAD_PRIO` and USB RX/TX thread CPU-1 affinity
behavior are retained unchanged. If HDMI/i915 instability returns, the first
isolated diagnostic is to remove only that CPU affinity, without changing USB
queueing, timing, or teardown logic.

## Build validation

The GitHub Actions workflow checks out the pinned Radxa commit, applies the
selected upstream patches in order, and checks the ebuild and source layout.
It does not replace a real module build against the target Gentoo 7.3.8 kernel.
