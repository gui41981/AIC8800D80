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

The two forced CPU-1 affinities in Radxa's `usb_bustx_thread()` and
`usb_busrx_thread()` are removed in the ebuild's `src_prepare()`. The
`CONFIG_TXRX_THREAD_PRIO` handling remains unchanged. No USB queueing, timing,
allocation, or teardown behavior is modified by this deviation. The reason is
to avoid concentrating both USB worker threads on one CPU while diagnosing
the HDMI/i915 instability observed on the target Latitude 5300.

## r3 targeted USB-path corrections

The r3 ebuild additionally removes the 100 ms busy-wait from the WLAN command
allocator while its IRQ-saving spinlock is held, and checks allocator exhaustion
in both WLAN message-send call sites before dereferencing the command object.
It also removes the 10 ms busy-wait from RX preallocation while its spinlock is
held; this allocation path can be reached while rearming USB RX transfers.
These changes remove long busy-waits from IRQ-disabled critical sections without
introducing replacement delays, changing CPU affinity, or altering USB queue
and teardown policy. They are source-level corrections; a build and runtime
validation against the target kernel are still required.

## Build validation

The GitHub Actions workflow checks out the pinned Radxa commit, applies the
selected upstream patches in order, and checks the ebuild and source layout.
It does not replace a real module build against the target Gentoo 7.3.8 kernel.

The r4 ebuild also removes the 100 ms busy-waits from USB RX URB submission
failure paths. The optional message-IN endpoint now returns the actual
submission error and stops refilling on that failure instead of reporting
success and cycling on the same returned buffer. No retry delay is added;
subsequent RX completions can refill the pool normally. The CI workflow checks
all ebuild shell syntax and exercises these source transformations against the
pinned Radxa revision.
