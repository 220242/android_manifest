# Kernel: mainline 6.12 LTS on the Khadas Edge1

## Why not the 4.19 BSP

The port started on Khadas' own 4.19.111, which was the obvious choice: every
Rockchip driver the board needs was already in it and known to work under Android
10. It built, too - `Image`, the DTB and five modules.

The problem was never the kernel, it was everything above it. The BSP's value is
its drivers; the Android 10 userspace that talked to those drivers is what would
have had to be forward-ported, piece by piece:

| piece | what porting it meant |
|---|---|
| `libGLES_mali` r18 | the blob talks to the BSP's midgard kmod *and* to gralloc. Android 14 uses Gralloc4/IMapper 5. Bridging that is the single largest unknown in the whole port. |
| `libgralloc_rk3399` | build against the 14 VNDK, against an IMapper it was never written for |
| `librockchip_mpp`, `libcodec2_rk` | a Codec2 store for Android 14 |
| `hwcomposer` | HWC2 against a composer3 world |

Mainline inverts the trade. The drivers are upstream, and AOSP already ships the
userspace for them:

| | driver | userspace, already in AOSP 14 |
|---|---|---|
| GPU | `drivers/gpu/drm/panfrost` | `external/mesa3d`, `libmesa_pipe_panfrost` → `libGLES_mesa` |
| Display | `drivers/gpu/drm/rockchip` | `external/drm_hwcomposer` + minigbm |
| Decode | `rkvdec` (staging), `hantro` - V4L2 stateless | none yet: `v4l2_codec2` is stateful-only; FFmpeg v4l2-request, [`HW_DECODE.md`](HW_DECODE.md) |
| Wi-Fi | `brcmfmac` over SDIO | AOSP `wpa_supplicant`, no vendor Wi-Fi HAL |
| Bluetooth | `hci_bcm` over uart0 (serdev) | AOSP AIDL HAL, HCI user channel |
| Audio | `simple-audio-card` → HDMI codec | AOSP AIDL audio HAL over ALSA |

Not one proprietary blob is required, and nothing in `hardware/rockchip` or
`vendor/rockchip` is used - which is why the manifest no longer syncs them.

The decisive detail: **AOSP 14 has no software GLES driver a real device can
load.** `libGLES_android` was removed years ago and swiftshader is packaged for
the emulator's host side - the tree defines no `libEGL_swiftshader`. Without a
driver, SurfaceFlinger does not start. So "boot on software rendering and sort the
GPU out later" was never available, and the GPU question had to be answered before
first boot either way. panfrost answers it without a blob.

## What is pinned, and why that version

`v6.12.111`, the newest point release of the 6.12 LTS series, from
`github.com/gregkh/linux` with `clone-depth="1"` - the full history is about 5 GiB
and nothing here needs it.

The series is not arbitrary. This board already runs 6.12 in its owner's OpenWrt
build (`github.com/220242/khadas_edge-openwrt`, Linux 6.12.94, mainline U-Boot +
TF-A), so HDMI, eMMC, Ethernet and Wi-Fi are known good on this kernel before
Android is added on top. That build is also where the Wi-Fi firmware and the board
NVRAM in `device/khadas/edge/wifi/firmware/brcm` come from.

Board DTS: `arch/arm64/boot/dts/rockchip/rk3399-khadas-edge-v.dts`.

All three Khadas Edge boards share `rk3399-khadas-edge.dtsi`, which is where
everything this port depends on lives: `&gpu` (panfrost), `&hdmi` with
`&hdmi_sound`, the `wifi@1` SDIO node with its power sequence, eMMC and USB. The
per-board files only add what that carrier wires up, and the plain `edge` one adds
nothing - thirteen lines, a model name and a compatible string:

| dts | adds |
|---|---|
| `rk3399-khadas-edge.dts` | nothing: no Ethernet, no PCIe |
| `rk3399-khadas-edge-v.dts` | `&gmac`, and `&pcie0` with four lanes |
| `rk3399-khadas-edge-captain.dts` | its own carrier's set |

So "Edge1 and Edge-V are the same board" is right about the hardware that matters
here and wrong in one expensive way: building the plain `edge` dtb would produce a
device with no Ethernet and no M.2 slot. `EDGE1_DTB` defaults to the Edge-V dtb,
which is also the one this board is known to run - the owner's OpenWrt build
targets `khadas_edge-v` and exists to route Ethernet.

## The config

`arch/arm64/configs/defconfig` plus `device/khadas/edge/kernel/edge1_mainline.config`,
merged by `scripts/kconfig/merge_config.sh`. All 121 symbols in the fragment were
checked to exist in v6.12.111's Kconfig files, and the module probe re-checks them
against the synced tree on every run - on the 4.19 BSP three rounds were spent on
symbols that simply did not exist, because `merge_config.sh` mentions those in
passing and carries on.

Two things about the fragment are worth knowing:

**Everything is built in, nothing is a module.** arm64 `defconfig` builds DRM,
panfrost and brcmfmac as modules. This layout has no `vendor_dlkm` and loads
nothing in first-stage init, so a module here is a driver that does not exist.
The fragment only fixes what it names: the fan (`SENSORS_PWM_FAN`) and the hantro
decoder stayed `=m`, and absent, until card 18 - a driver nobody listed is worth a
look at `.config` before a card.

**Bluetooth is the kernel's.** uart0 carries the BCM4359 and the DTS describes it as
a serdev child (`brcm,bcm43438-bt`), so `BT_HCIUART_BCM` (built in, which takes
`BT_HCIUART=y` and `POWER_SEQUENCING=y`) powers the chip, loads
`brcm/BCM4359C0.hcd` and registers hci0. Android's Bluetooth HAL then binds hci0 as
an HCI user channel; there is no tty for userspace to own.

**Firmware for built-in drivers lives in the ramdisk.** brcmfmac and hci_bcm ask for
their firmware within two seconds of power-on, before Android mounts `/vendor`. The
firmware loader waits for the initramfs and searches `/lib/firmware`, so device.mk
installs every file under `/vendor/firmware` into the ramdisk's `/lib/firmware` as
well (verify-tree [11] checks it).

## Patches

The kernel is v6.12.111 as tagged, plus the patches in
`device/khadas/edge/kernel/patches/`, applied in name order by `build-kernel.sh`. The
script keeps a copy of the applied set in `kernel/mainline/.edge1-patches/` and reverts
it before applying a changed set, so the tree is always the tag plus exactly what is in
the directory; an unchanged set is left alone and nothing recompiles. A patch that does
not apply stops the Kernel stage. The orchestrator re-runs Kernel and Build when the
directory changes (`kernelPatchesHash`).

| Patch | Why |
|---|---|
| `0001-drm-master-to-the-client-that-asks` | The kernel makes the first opener of `/dev/dri/card0` DRM master. On this board that is minigbm's allocator (rockchip-drm has no render node), not drm_hwcomposer, which opens the device only when SurfaceFlinger registers with it - so the composer could not get master and ran headless (cards 12 and 13). With the patch, opening gives no master; the composer's `SET_MASTER` does. `drm.master_on_open=1` restores upstream. |
| `0002-cgroup-v1-cap-sys-nice-moves-tasks` | system_server (uid system, CAP_SYS_NICE) moves app processes between cpuset/cpu/blkio groups; mainline cgroup v1 allows that only to root or the task's owner, so every move failed with EACCES (card 14, ~700 times). Android's common kernels let CAP_SYS_NICE do it; so does this, checked on the opener's credentials. |
| `0003-usb-gadget-configfs-android-usb-class` | Android's UsbService creates its USB device manager only if `/sys/class/android_usb` exists (Android's common kernels provide it); without one, `UsbManager.getCurrentFunctions()` throws and TvSettings' developer options crashed on opening (card 17). The patch registers the class, `android0`, and a read-only `state` of DISCONNECTED - true here, where the dwc3 port is a host. |
| `0004-media-rkvdec-hantro-cached-decoded-frames` | Decoded frames in cached memory: the CAPTURE queues of rkvdec and hantro allow cache hints, so FFmpeg's `V4L2_MEMORY_FLAG_NON_COHERENT` gives buffers the CPU reads at full speed (uncached, 4K played at 9 fps, card 23); vb2-dma-contig passes `dma_alloc_noncontiguous()` only the attribute it accepts (card 24: ENOMEM). |
| `0005-arm64-dts-khadas-edge-usb-pd-sink` | Both FUSB302s for mainline's fusb302/tcpm, sink only, asking for 5, 9 or 12V: without them the USB-C inputs stay at 5V and the board browns out under load (card 24). `pd=` in edge1-options.txt rewrites the list in boot.scr. |
| `0006-usb-typec-tcpm-no-hard-reset-on-the-powering-port` | A Hard Reset makes the supply cut VBUS - on a board without a battery, a power cut (card 25). The port that powers the board sends Get_Source_Cap once instead and otherwise stays at 5V. |
| `0007-arm64-dts-khadas-edge-rkvdec-clocks` | rkvdec's core and CABAC clocks at 400 MHz; nothing in mainline sets them (card 26). |
| `0008-arm64-dts-khadas-edge-hdmi-on-the-big-vop` | The little VOP disabled, so HDMI runs from the big one: three planes for drm_hwcomposer instead of one, NV12 and scaling on two, 4096x2160. On the little VOP every layer was composed by the GPU (card 27). `vop=lit` in edge1-options.txt turns it back on. |
| `0009-hwrng-rockchip-rk3399-crypto-trng` | rockchip-rng learns the RK3399's TRNG, which sits in each crypto engine (the RK3288 "crypto v1" one) rather than in a block of its own as on the RK3568; Rockchip's register sequence (`rockchip,cryptov1-rng` in their kernel). Without it there is no `/dev/hw_random` and prng_seeder fails at every boot. Quality 500, not measured. Not yet run on the board. |
| `0010-arm64-dts-khadas-edge-hardware-rng` | The node for 0009: `rng@ff8b8000`, crypto1's registers and clocks as in Rockchip's DT; crypto1 itself disabled (its driver is not built). |

**USB Wi-Fi and Bluetooth adapters** are built in too: rtw88 USB (RTL8811CU/8821CU,
8812BU/8822BU, 8822CU, 8723DU), rtl8xxxu (the 802.11n nano dongles), mt7601u, mt76x0u,
mt76x2u, mt7921u, ath9k_htc, rt2800usb, and btusb with its Broadcom, Realtek and
MediaTek parts. Their firmware is in `device/khadas/edge/firmware/usb/` (README there),
in the ramdisk and `/vendor`. Android drives one Wi-Fi interface and one Bluetooth
controller, and the onboard AP6398S takes `wlan0`/`hci0` first; a USB Wi-Fi adapter is
used after `setprop persist.vendor.edge1.wifi.iface wlan1` and a reboot.

## Toolchain

The distro cross GCC, `aarch64-linux-gnu-` from Ubuntu's
`gcc-aarch64-linux-gnu`. `KERNEL_USE_CLANG=1` switches to AOSP's clang with
`LLVM=1`.

Everything the 4.19 build needed here is gone, because none of it exists upstream:
the bypass for `scripts/gcc-wrapper.py` (which failed the build on any compiler
warning from a file not in its allowlist), `HOSTCFLAGS=-fcommon` for
`scripts/dtc`'s `yylloc`, a probed list of `-Wno-` flags for 2019-vintage code, and
Rockchip's `resource.img` container. 6.12 compiles clean with a current toolchain.

## How the kernel reaches the image

Two files, both read by Kati at parse time, which is why the kernel is built
before `m`:

- `Image` → `$(PRODUCT_OUT)/kernel`, via `PRODUCT_COPY_FILES` in `device.mk`.
  AOSP 14 has no `TARGET_PREBUILT_KERNEL`: the string `PREBUILT_KERNEL` appears
  nowhere in `build/make`. `core/Makefile:1018` defines `INSTALLED_KERNEL_TARGET`
  as that path and leaves producing it to the device.
- the board dtb → `dtb.img` inside `boot.img` (header v2), via
  `BOARD_INCLUDE_DTB_IN_BOOTIMG` and `BOARD_PREBUILT_DTBIMAGE_DIR`. That variable
  is globbed for `*.dtb` and everything found is concatenated, so it points at a
  directory `build-kernel.sh` stages with exactly one dtb - not at the kernel's
  own dts output, which holds about ninety.

## The command line

`BOARD_KERNEL_CMDLINE` in `BoardConfig.mk` goes into `boot.img`'s header:
`console=ttyS2,1500000n8`, `androidboot.hardware=edge1`, `firmware_class.path`, and
`androidboot.verifiedbootstate=orange`, without which the `avb` mounts in the fstab refuse
to proceed with no vbmeta digest from the bootloader. A userdebug build adds
`androidboot.init_fatal_panic=true` and `panic=20`.

What the screen shows is the boot script's choice, since card 33: the logo
(`kernel/logo.ppm.gz`, put into the kernel by `build-kernel.sh`, drawn by
`build/dev/make-logo.py`), or with `bootlog=1` in edge1-options.txt `console=tty0`, the
kernel log on HDMI through fbcon. `androidboot.selinux=permissive` is its choice too
([`BOOT.md`](BOOT.md#quiet-enforcing-and-back)).

Without a UART, two more things carry the kernel's state off the board, both added to
the dtb by `build-kernel.sh` in its staged copy (the kernel tree is not touched):
`sys_led` becomes a `panic-indicator` (an even 2.5Hz blink after a panic), and a 1MiB
ramoops region at `0x30100000` keeps the console log, the panic record and logcat in RAM
across the reset `panic=20` causes. The boot script saves it to the card as
`edge1-pstore.bin`; [`BOOT.md`](BOOT.md#watching-it-boot) has how to read both.

What `boot.img` must **not** carry is `androidboot.boot_devices`: it names the storage
controller the system booted from, differs per medium, and is added by whichever
bootloader starts the kernel. [`BOOT.md`](BOOT.md#what-the-kernel-has-to-be-told) has the
AOSP source lines behind both arguments.

A change to `kernel/edge1_mainline.config` re-runs both the `Kernel` and the `Build`
stage; before that was tracked, a fragment change re-packed the old `Image`.

## The LSM list

`CONFIG_SECURITY_SELINUX=y` builds SELinux; it does not turn it on. Only the LSMs named in
`CONFIG_LSM` are initialised, and `build-kernel.sh` runs `make defconfig` before it merges
the fragment. arm64 defconfig enables no major LSM, so at that point `CONFIG_LSM` is
computed as the DAC default, `"landlock,lockdown,yama,loadpin,safesetid,ipe,bpf"`
(`security/Kconfig`), and a string symbol that already has a value is kept by both
`merge_config.sh` and `olddefconfig`. The first kernel to boot on the board printed

```
LSM: initializing lsm=capability
...
init: mount("selinuxfs", "/sys/fs/selinux", "selinuxfs", 0, NULL) failed Invalid argument
init: Init encountered errors starting first stage, aborting
```

The fragment now sets `CONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,selinux,bpf"`
and `CONFIG_SECURITY_SELINUX_DEVELOP=y` (without which `androidboot.selinux=permissive`
cannot be honoured), and `verify-tree.sh` check 7 refuses a fragment whose `CONFIG_LSM`
lacks `selinux`. Reproduced off the board with the kernel's own Kconfig and
`scripts/dummy-tools`: `make defconfig` gives the list above, the fragment merge gives one
with `selinux`, and every symbol in the fragment takes.

## Android's base requirements, and the binder devices

The fragment ends with the list Android's `kernel/configs` keeps as `android-base.config`
for 6.1 — the one VTS checks — as GloDroid carries it for Android 14 on mainline kernels.
arm64 defconfig on its own leaves IPv6, iptables and conntrack as modules and most `xt_`
matches out, and netd builds its chains from exactly those; with no module loading here, a
module is a missing driver. What the list names that upstream 6.12 does not have
(`ASHMEM`, `UID_SYS_STATS`, `DM_DEFAULT_KEY`, `xt_quota2`, the Android-only USB configfs
functions) or that cannot take on this build (toolchain facts, `HID_PLAYSTATION` held at
`m`) is left out, with the reason in the fragment. The rest was merged with the kernel's own
tools — `make defconfig`, `merge_config.sh -m`, `olddefconfig`, against `scripts/dummy-tools`
— and every symbol in the fragment takes; `build-kernel.sh` checks the same on the real build.

`CONFIG_ANDROID_BINDER_DEVICES` was `""`. With binderfs that is not "use the default": each
mount of binderfs creates exactly the devices it names (`binderfs_fill_super`), and init.rc
only symlinks `/dev/binder`, `/dev/hwbinder` and `/dev/vndbinder` into the mount. It is now
`"binder,hwbinder,vndbinder"`, and `verify-tree.sh` check 7 holds it there.
