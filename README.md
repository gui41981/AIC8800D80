# AIC8800D80 Linux driver integration

This repository is the source of truth for the AIC8800D80 Linux driver
integration and its distribution packaging. The source preparation and module-build entry points are now shared with the Gentoo
ebuild; Debian/DKMS and DSM packaging adapters remain to be implemented.

## Source lineage

- **Radxa USB source:** `radxa-pkg/aic8800`, pinned at
  `09e8436256e4797706a4b87d30f54ec0ace2a8dd`.
- **Shenmintao source:** the independent/original driver lineage. Its current
  `main` is also reviewed for lifecycle, transport and compatibility fixes;
  changes are ported deliberately because its directory layout and source
  revision differ from Radxa.
- **This repository:** authoritative patch series, preparation logic and
  packaging. Do not treat either upstream tree as a drop-in replacement.

## Target platforms and status

| Target | Integration status | Required build inputs |
|---|---|---|
| Gentoo, x86_64 | Gentoo ebuild exists; source preparation and auxiliary checks run in CI. A real module build against the target kernel is still required. | Selected kernel build tree, kernel config, signing setup |
| Debian, HP Mini 110-4100, x86 32-bit | Target platform; Debian/DKMS packaging and 32-bit module build are not yet validated. | Matching i686 kernel headers/build tree and native or cross toolchain |
| Synology DS923+, DSM 7.2.2+ | Target platform; DSM package and module build are not yet validated. | Exact R1000 kernel source/build tree, R1000 Synology toolchain and SPK SDK |

The HP Mini target is the 32-bit Debian build, while the DS923+ target is x86_64 with Synology's R1000 package architecture; these must not be conflated as one generic x86 build. The driver code must not assume Gentoo, Portage, OpenRC, a particular CPU word
size, or a fixed kernel release. Distribution-specific dependencies belong in
packaging adapters. The shared preparation script is in place; the generic
module-build interface still needs to expose `KDIR`, `ARCH`, `CROSS_COMPILE`,
compiler and kernel release as explicit inputs. The current Gentoo ebuild still
supplies Gentoo-specific build defaults.

## Modules and firmware

The USB integration builds and installs these modules:

- `aic_load_fw`: USB firmware loader and D80 patch/configuration upload.
- `aic8800_fdrv`: WLAN driver.
- `aic_btusb`: Bluetooth USB HCI transport.

The firmware family is AIC8800D80 U02. Firmware is installed below
`/lib/firmware/aic8800_fw/USB/` for the kernel firmware loader.

## Current driver corrections

The maintained patch series includes:

- USB probe/error cleanup and completion-based worker startup, without polling
  task scheduler state.
- Separate RX readiness gates for platform data and command confirmations.
- URB cancellation and RX worker shutdown before platform teardown; RX
  reordering state is released only after platform teardown has finished using
  it.
- Packet-aligned bulk-IN request lengths in the firmware loader, preventing a
  host controller from writing a rounded final packet beyond skb tailroom.
- Bounds checks for USB data/configuration frames and IPC parameter lengths,
  plus validation of TX confirmation length.
- Serialized asynchronous USB command transport and command-manager shutdown.
- cfg80211 connect-state recovery: an in-flight duplicate request is rejected
  instead of being reported as a successful connection, and synchronous
  submission failures restore the connection state.
- WEXT compatibility preserves the AIC handler table and fills only its
  missing standard ioctls from cfg80211. This retains vendor scan/range
  handlers while supplying mode, frequency, AP, ESSID and encryption
  operations for `wpa_supplicant -D wext`. The Gentoo `wext` option requires
  kernel `CONFIG_CFG80211_WEXT`.
- USB disconnect and module unload serialize teardown with
  `aicwf_deinit_sem` in process context. URB completion callbacks only mark
  disconnect pending; they never sleep on or release that semaphore.

### WPS

WPS PBC and PIN are user-space WSC procedures handled by
`wpa_supplicant`. The driver must preserve the WSC information elements:
`cfg80211_connect` passes the supplicant IE to `SM_CONNECT_REQ`, and the
firmware association request/response IEs are returned through
`cfg80211_connect_result`. CI checks this source path; actual PBC/PIN
association still requires hardware validation.

## Gentoo packaging

The current Gentoo adapter is
`net-wireless/aic8800d80/aic8800d80-5.0_p20261208-r52.ebuild`. It calls
`files/prepare-source.sh`, which applies the shared patch series and source
transformations without Portage-specific commands. It uses
`files/build-modules.sh` for the Wi-Fi modules and Gentoo's `linux-mod-r1`
integration for Bluetooth. Debian/DKMS and DSM packaging can call the same
build script with `BUILD_BT=y`.

## Validation boundaries

GitHub Actions currently checks:

- application of the selected upstream and repository patch series through the same shared preparation script used by Gentoo; repeated invocation of that script;
- ebuild shell syntax, source layout and Manifest digests;
- source invariants for USB readiness/teardown, command ownership, connection
  state and WPS IE transport;
- compilation of the auxiliary RF test binaries.

These checks do **not** compile the kernel modules, build a Gentoo binary
package, validate Debian DKMS or Synology SPK packaging, or prove that Wi-Fi,
Bluetooth, WPS or USB teardown works on physical hardware. Those are separate
validation stages and must be reported separately.
