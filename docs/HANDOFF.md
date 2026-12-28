# Handoff: how this port is being brought up, and where it stands

For whoever picks the work up next — a new session, or the same one after its context
was compacted. Everything needed to continue without re-deriving it. The other docs
explain *why*; this one is the working state and the loop.

## The loop

The owner builds on Windows 11 (`D:\android_khadas`, WSL2 distro `Edge1Build`) and has
the board; there is **no serial adapter**. One iteration:

1. A fix is committed and pushed to `claude/determined-johnson-fwwaig` (the only branch).
2. The owner runs, in PowerShell:
   ```powershell
   cd D:\android_khadas\android_manifest; git pull; cd ..; .\Start-EdgeBuild.ps1
   ```
   Stages re-run by themselves when their inputs change (`TrackedInputs` and `Feeds` in
   `build/windows/Start-EdgeBuild.ps1`); nothing needs `-Force`.
3. They write `edge1-sdcard.img.gz` with Etcher, boot the board (Armbian stays on the
   eMMC), and send back from the card's `EDGE1BOOT` drive **`edge1-boot.log`**,
   **`edge1-pstore.bin`** and the whole **`edge1-logs`** folder (zipped), plus photos
   of the HDMI screen.
4. Run `build/edge1-logcheck.py <EDGE1BOOT folder or the zip>` first: it prints OK/FAIL/WARN
   for each open check (boots and resets, ui=, the RNG, HDMI audio, HDMI-CEC, video on a plane, the
   overlay's alpha, temperatures, crashes, signatures, the installer) and the `perf:`
   summary; `--all` for every boot, `--boot N` for one. A "--" is a check the logs
   could not answer, not a pass. Then read `edge1-logs/boots.txt`: one line per boot - when it started, its options,
   how long it lasted, whether it completed, whether its ramoops was saved. Then the
   boot directories, `edge1-logs/boot-NNNNN/` (the last ten): `logcat.txt` and
   `dmesg.txt` are the whole boot, streamed from its first line (main/system/crash/
   events; the kernel log); `alive.txt` is when it was last seen; `pstore/` (copied by
   the next boot from `/sys/fs/pstore`) is its last seconds if it ended in a reset; the
   `120s`, `completed`, `timeout` subfolders hold getprop, ps, mounts, `dumpsys -l`,
   SurfaceFlinger, connectivity and video state at that moment. Then
   `build/edge1-pstore.py edge1-pstore.bin` → the last reset's region as U-Boot saved
   it: kernel console, panic records, logcat (pmsg). Find the first fatal thing, fix
   it, also fix whatever else the log shows, verify offline (below), push, reply.
5. `EDGE1BOOT:edge1-options.txt` is read at every boot (CPU and GPU clock limits): the
   owner can change it in Windows between two boots, without a build. It ships with
   six modes described in Russian - power test (on), full speed, video, games, quiet,
   minimal - each setting all three limits; the lowest one left on wins.

Replies to the owner: **Russian, short, professional** — what broke, what was fixed,
the exact command to run, what to send back. They value a lot of work per round trip:
read the whole log, fix everything visible, and read ahead in AOSP/kernel sources for
the next failure before it costs a cycle.

## Reading what comes back

| Signal | Meaning |
|---|---|
| `edge1-logs/boots.txt` | a line per boot: start, options, last seen, completed or not, ramoops saved |
| `edge1-logs/boot-NNNNN/logcat.txt`, `dmesg.txt` | streamed by `edge1-bootwatch` (userdebug) for the whole boot, synced every 5s; a `thermal` line every 5s in dmesg (temperatures, fan, CPU/GPU clocks, core rail voltages); snapshots of state in `120s`, `completed` (30s after `sys.boot_completed`), `timeout` (300s, `persist.vendor.edge1.bootwatch.timeout`); the last ten boots are kept |
| `boot-NNNNN/pstore/` | that boot's ramoops, saved by the next boot: present when it ended in a reset |
| ramoops readable but every line has bit errors | a hardware reset without a power cut (card 19): the DRAM went unrefreshed for a while - watchdog, PMIC or brown-out, not a kernel panic |
| `edge1_stage=booti` in edge1-boot.log | U-Boot side fine; the kernel was started |
| `edge1_prev=found` | `edge1-pstore.bin` holds the previous attempt's logs |
| `edge1_prev=none`, file is `0xff` with flipped bits | power was cut — RAM decayed, no log |
| sys LED double-blink / even 2.5Hz blink / dark | kernel running / panicked / never started |

The ramoops region (3.25MiB at `0x30100000`: 1MiB console, 2MiB pmsg; added to the dtb
by `build-kernel.sh`; the decoder also reads the 1MiB layout of cards 6–10)
survives only a **warm** reset. Things that make one: a panic (`panic=20`), init's own
fatal reboots, and `edge1-bootwatch` (userdebug: writes `edge1-logs`, then reboots warm
if `sys.boot_completed` is not set 300s after `boot`). Tell the owner to let the board
reboot by itself once, then pull the card — never to cut power while it is stuck.

## The boot chain (settled — do not re-litigate)

RK3399 BootROM: SPI NOR → eMMC → SD. Armbian's U-Boot **2022.07** on the eMMC runs,
its distro boot scans the card first (`boot_targets=usb0 mmc1 mmc0 ...`), finds
`boot.scr` on partition 1 (`bootfs`, FAT, 512MiB: boot files plus `edge1-logs`), which `load`s `Image`,
`ramdisk.img`, `edge1.dtb` and `booti`s with `androidboot.boot_devices=fe320000.mmc`.
That U-Boot has **no setexpr** (and no read/gpio/nvme/abootimg/led): the script may
use only `echo test setenv run load env fatwrite itest booti`
(`build/check-uboot-script.py`, enforced at build and by `verify-tree.sh`). Our own
mainline U-Boot on the card has never run on this board (needs TST mode). `docs/BOOT.md`
has the full story.

## Offline verification (run before every push)

| Tool | Checks |
|---|---|
| `build/verify-tree.sh` | the whole tree's consistency checks; must end `errors: 0` |
| `build/dev/test-edge1-logcheck.py` | `build/edge1-logcheck.py` against two synthetic cards, and that the lines it reads (bootwatch, Edge1 Tools, ffmpeg_codec2) are still written that way; also run by verify-tree [13] |
| `build/dev/test-edge1-scripts.sh` | the installer onto a disk image, `edge1-ctl` requests, bootwatch's choice of EDGE1BOOT (mksh and gdisk from apt); also run by verify-tree [15] |
| `build/dev/check-kernel-fragment.sh <linux-6.12>` | the kernel patches apply, and every symbol in the kernel fragment takes, via the kernel's own defconfig + merge_config + olddefconfig and `scripts/dummy-tools` (seconds, no cross compiler). A miss stops the owner's Kernel stage. |
| `build/dev/check-edge1tools.sh <android-all-14.jar>` | Edge1 Tools' resources link (aapt2) and its Java compiles against the R that comes out - what the build does to the app; Robolectric's android-all 14 stands in for the framework (the script says where to get it) |
| `build/dev/check-kernel-build.sh <linux-6.12> <outdir> <targets>` | compiles patched kernel objects and dtbs for arm64 with clang (LLVM=1, W=1) and the device config, patches applied and taken off again; `CHECK_DTBS=y` validates a dtb against the bindings (pip install dtschema) |
| `build/dev/test-bootscr-uboot2022.sh <u-boot-v2022.07> <card.img>` | runs the card's boot.scr through distro boot on a v2022.07 sandbox with the board's command set and environment; `EDGE1_PRELOAD=edge1-pstore.bin@0x30100000` replays a capture |
| `build/dev/check-minigbm.sh <external/minigbm> <external/libdrm>` | builds minigbm's core for the host with the device's minigbm patches and asks for a video layer's buffer (NV12, CPU, texture, scanout) on the "rockchip" dumb driver - the combination card 27's allocator refused |
| `build/build-images.sh <fake-tree> sdcard` | builds a card from a synthetic `boot.img` (see the test script's notes) |

Reference sources used in this work: the Linux v6.12.111 tree; U-Boot v2022.07 and
v2026.07; `system/core` of Android 14 (`24Q2-release`, sparse); GloDroid's
`glodroid_device` (Android 14 on mainline RK3399 — the best reference for kernel config,
fstab, sepolicy, init). The sandbox's network proxy refuses `android.googlesource.com`,
and the `aosp-mirror` GitHub copies of `system/sepolicy` and `hardware/interfaces` are
not reachable from it.

## Progress, card by card

| Card | Got to | Fixed |
|---|---|---|
| 1–4 | Armbian booted | the BootROM prefers the eMMC; added `bootfs` + `boot.scr` |
| 5 | script ran, declined | `setexpr` not in 2022.07; files + `load` instead |
| 6 | `booti` | — (added ramoops capture, LED panic indicator) |
| 7 | kernel + HDMI console, `/init` | SELinux built but not in `CONFIG_LSM` |
| 8 | first stage, fstab | `avb=vbmeta` in fstab; found ahead: `ANDROID_BINDER_DEVICES=""`, Android base kernel config (netfilter, IPv6) |
| 9 | second stage: keystore2, apexd | no `mount_all` in init.edge1.rc; `CPUSETS_V1`; `printk.devkmsg=on` |
| 9b | `/data` mounted (FBE), apexd, netbpfload, zygote; restart loop | allocator had no SELinux exec label (init refuses even permissive); task_profiles_29 → schedtune (vendor task_profiles.json); audio HAL APEX; bootwatch |
| 10 | first capture of Android itself (bootwatch rebooted warm): zygote aborts, SurfaceFlinger cannot present | zygote: `MediaProfiles CHECK(cameraIds.size() > 0)` → camera-0 profiles; no ashmem in 6.12 → `sys.use_memfd=true` (product prop) fixes the HWC FMQ; effect HAL needs `audio_effects_config.xml`; configstore (API-29 package) overridden away; `CONFIG_FTRACE`; system props moved off vendor; vold off the boot card; bootwatch writes `edge1-logs` to bootfs; `log_buf_len=4M`, `ro.logd.size` 2MiB |
| 11 | system_server runs, but the watchdog kills it (67s, ×3) in `AudioService` | `sys.use_memfd` was reset to false by `init.rc` post-fs-data → `/product` rc sets it back; the AIDL audio HAL rejected `audio_policy_configuration.xml` (HIDL format, `halVersion="AIDL"`, unresolvable `xi:include`s) and registered no `IModule/default` → self-contained v7 file validated against the HAL's XSD (`build/schema/`); bootwatch streams the whole logcat/dmesg; bootfs 512MiB; ramoops 3.25MiB |
| 12 | memfd on (no ashmem errors), whole-boot logs on the card; audio HAL aborted 129× and system_server was killed 6×; display headless | the HAL forbids an external device (HDMI, `connection: hdmi`) in `<attachedDevices>` and ModulePrimary cannot connect external ones → the primary output is a built-in "Speaker" that plays to ALSA card 0 = `hdmi-sound`; the minigbm allocator opened card0 first and held DRM master, so drm_hwcomposer made a null display → composer started at `late-fs`; verify-tree checks both |
| 13 | audio HAL up; audioserver waited for `IModule/bluetooth` (declared by the APEX's VINTF, no module in our XML) → AudioService hung, watchdog ×6; composer still headless | bluetooth module added, usb removed (exactly the APEX's declared set; verify-tree checks); the composer opens card0 only when SurfaceFlinger registers (52.98s, after the allocator) → kernel patch: no implicit DRM master on open, `SET_MASTER` for whoever asks while none exists; kernel patch mechanism in build-kernel.sh; bootwatch timeout 300s |
| 14 | **boot completed** (`sys.boot_completed=1`); boot animation on HDMI at 1920x1080@60 (Samsung EDID) - the DRM-master patch worked; then black: FallbackHome, "no home" | no launcher/setup wizard/IME in AOSP's atv_base → TvSampleLeanbackLauncher, TvProvision, LeanbackIME, DocumentsUI (+ allowlists); SystemUI crash loop = minigbm mapper could not open card0 (0660) in app processes → card0/card1 0666 + gpu_device; Bluetooth crash loop (no HAL) → BT features off; cgroup v1 moves by system_server EACCES → kernel patch 0002 (CAP_SYS_NICE); /dev/rfkill for the BT HAL; images: SD card only |
| 15 | leanback launcher found ("real home found"), TvProvision ran; launcher and SystemUI still crash-looped: "Failed to initialize driver" only in app-uid processes | init.edge1.rc chmod'ed `/dev/dri/card0` back to 0660 at `boot`, after ueventd set 0666 → chmod removed (ueventd alone owns node modes; verify-tree guards it); F-Droid preinstalled via `build/fetch-fdroid.sh`; snapshots list `/dev` node modes; HDMI-CEC investigated and dropped by the owner |
| 16 | **in the launcher** on HDMI, SystemUI up, F-Droid installed (signature matched), TvSettings works; no network (Ethernet unplugged), no Wi-Fi, no Bluetooth; TvSettings died in "Add accessory" (`BluetoothAdapter` null) | Wi-Fi: brcmfmac (built in) asked for firmware at 1.4s, before /vendor → firmware also in the ramdisk's `/lib/firmware/brcm`; `wpa_supplicant`/`hostapd` were never built (`WPA_SUPPLICANT_VERSION` unset; the probe cannot see Make guards) → set, with the module's own rc and our `wpa_supplicant.conf`; `android.hardware.wifi-service` had no legacy HAL and blocked Wi-Fi → removed, framework runs HAL-less. Bluetooth: kernel `hci_bcm` (`BT_HCIUART=y`, `POWER_SEQUENCING=y`) + Armbian's `BCM4359C0.hcd` (ramdisk + vendor) → hci0; the AOSP HAL binds it as an HCI user channel; `/dev/rfkill` back to root-only (the HAL soft-blocks hci0 if it can, then cannot bind); BT features back; A2DP source off (no BT audio provider). UI sounds (`AudioTv.mk`); `has_HDR_display=false`; snapshots add `connectivity.txt`; verify-tree [11] |
| 17 | **Bluetooth works** (hci0 patched with BCM4359C0.hcd, HAL bound, adapter ON); Wi-Fi up (wlan0, supplicant, scans) but every association with the owner's WPA/WPA2 AP failed 4s in, `status_code=16`; developer options crash; userdata 1.6GiB | `brcmfmac.feature_disable=0x82000` (no firmware 4-way handshake/SAE; status 16 is brcmfmac's catch-all); bootwatch turns on Wi-Fi verbose logging; kernel patch 0003 (`/sys/class/android_usb` - UsbService needs it or `getCurrentFunctions()` throws in TvSettings); userdata 16GiB, image file ends 64MiB into it; USB Wi-Fi/BT adapter drivers + linux-firmware blobs (ramdisk + vendor), `persist.vendor.edge1.wifi.iface`; Edge1 Tools app (performance overlay + first-boot installer); bundled apps via `build/fetch-apps.sh` (the owner's `D:\android_khadas\apks` folder + VLC/Material Files/Aurora Store from F-Droid; Projectivy `com.spocky.projengmenu` made HOME) |
| 18 | **Wi-Fi connected** (the MikroTik, 5GHz 11ac), developer options open, the overlay works (40-45C), nine apps installed from Edge1 Tools; then a **reset loop**: hard resets (no shutdown logged, boot reason plain "reboot") about 10s after each boot completed, once the overlay was set to start at boot; a panfrost job fault (DATA_INVALID_FAULT) the moment the overlay started; system_server ran with a 16MB Java heap | Java heap: nothing set `dalvik.vm.heap*`, so every process had AndroidRuntime's 16MB default → `phone-xhdpi-4096-dalvik-heap.mk`. Overlay: its EGL probe (the GPU fault) replaced by the sysfs driver name; at boot it waits 30s, and two boots in a row that do not last 3 minutes after it turn its autostart off. No automatic HOME (Edge1 Tools has a "Default launcher" button). Preinstall runs 3 minutes after boot; Edge1 Tools is not "stopped" at first boot (sysconfig). Fan: `pwm-fan` was `=m`, the fan never ran → `=y`. dex2oat on the A53s. Bootwatch: temperatures, fan and clocks in the kernel log every 5s, sync every 5s (was 10). Video: hantro built in, `/dev/video*` `/dev/media*` wildcards, `edge1-v4l2-probe` → `video.txt`, `docs/HW_DECODE.md` |
| 19 | resets at different moments every boot: ~3s after the first boot completed, and on opening Edge1 Tools in the second; 40-57C; the ramoops region came back readable but with bit errors on every line - a hardware reset (unrefreshed DRAM), not a panic. Also: the PCIe controller stuck in deferred probe (its PHY was a module) and re-probed whenever any device bound | A log per boot (`boot-NNNNN`, ten kept, `boots.txt`, `alive.txt`, each boot's ramoops saved into its own folder by the next); `edge1-options.txt` on EDGE1BOOT with CPU/GPU clock limits, shipped at A72 1416MHz / GPU 600MHz as a power test; core rail voltages and GPU clock in the thermal line; PCIe PHY built in. Owner: no IR remote (driver not built). Toward a release build: SELinux rules for every non-bootwatch denial of cards 18-19 (bootwatch permissive + unaudited), checked offline with `build/dev/check-sepolicy.sh`; A2DP (the BT audio provider's VINTF fragment); exFAT + USB 3 disks; zram; standby without suspend; adb needs authorization; the builder's language/time zone; private signing keys (dev-keys) - docs/RELEASE.md |
| 20 | first build stopped at the module probe (a false sepolicy duplicate, fixed); the second came back with edge1-boot.log (`booti`, `edge1_prev=none`), a ramoops region cleared as by a power cut, the default edge1-options.txt, and **no edge1-logs** - Android apparently never got as far as its log recorder. The owner: **a black screen from the start, no "android" text** - so not even the kernel console came up, i.e. the kernel stopped before the display driver (~1.1s), where the PCIe probe runs. Power: a **Baseus 100W GaN power bank** (USB-C PD) | The PCIe controller out of the kernel: building its PHY in was the build's one change that runs early in the kernel and can hang it (mainline's RK3399 PCIe PHY is what Armbian patches; the slot is empty). The bootwatch itself was run under mksh, Android's shell, and works. Bundled apps: offered one by one in Edge1 Tools, installed only on request |
| 21 | **Android up again**: boot completed at 111s, ran 833s with the power-test clocks (A72 1416MHz, GPU 600MHz) and no reset - one boot in `boots.txt`; SmartTube played. `video.txt` exactly as planned: rkvdec `S264` up to 4096x2560 and `VP9F` 4096x2304, hantro `MG2S` 1920x1088 and `VP8F` 3840x2160, `/dev/media0` hantro, `/dev/media1` rkvdec. The owner could not tell whether there was sound, and an Xbox pad has no volume keys: the HAL opened ALSA card 0 36 times, so it played - at **media volume 2 of 15** (`volume_changed` in the logcat), about -40 dB | `ro.config.media_vol_default=15`, and the TV volume curve for "Speaker" (the HDMI output). **Settings > Sound & display**: Edge1 Tools' `SoundActivity` handles `com.android.tv.settings.SOUND`, so TvSettings lists it on its main screen - volume -/+, a left/right test tone, where the sound goes, and a button to TvSettings' Display & Sound (which Device Preferences hides once a Sound handler exists). Bootwatch: `audio.txt` (ALSA state, `dumpsys audio`, `dumpsys media.audio_flinger`) |
| 22 | Sound at 15 of 15 on the HDMI "speaker"; Settings' new **Sound & display** entry opened SoundActivity, and TvSettings' Display & Sound twice. 593s, no reset (the power-test clocks); the session ended in a restart chosen in Settings, after which no boot-00002 and an edge1-boot.log still from the cold start - either the card was pulled, or the warm reboot never reached boot.scr (ask). **com.android.bluetooth ran in the zygote domain**: `seapp_context_lookup: No match ... seinfo default`, as on card 21 - since the build signs with its own keys (card 18, test keys: `bluetooth` domain) | Bluetooth: no cause found in the sources (Soong signs Bluetooth.apk with `<keys>/bluetooth`, keys.conf's @BLUETOOTH is the same file); `packages.txt` now has each package's signature hash and local-config prints the keys' - AOSP's test bluetooth key is `d77294ce`. **logs=0** in edge1-options.txt stops every write to the card: boot.scr reads it with `env import -t -r ... logs` (tested on the 2022.07 sandbox), the bootwatch only applies the clocks and leaves the partition read-only. **edge1-ctl** (vendor, root, own domain): Edge1 Tools' modes and logs switch, through sys.edge1.ctl / persist.sys.edge1.perf and init.edge1.ctl.rc on /product; it writes the picked mode into the card's file. **Edge1 Tools in Material 3** (platform widgets, M3 dark scheme, focus ring), runs as the system user; the six modes, overlay, sound, launcher, logs switch, bundled apps |
| 23 | Two builds stopped first: aapt2 on Edge1 Tools' styles (implicit parents), then check_vintf on `IComponentStore/ffmpeg` (a device framework matrix now names it). Then **hardware decoding works**: SmartTube's 4K VP9 on `c2.ffmpeg.vp9.decoder` with rkvdec (`VP9F`), H.264 as `S264`; 920s, no reset, a mode picked in Edge1 Tools applied and written to edge1-options.txt (full speed at the end). The owner: modes and the overlay work, 4K at ~9 fps with the CPUs idle - the frame read back from the decoder's uncached (write-combined) buffer, twice. The restart from Settings on card 22 came back by itself. Bluetooth is signed with AOSP's test key (d77294ce), not this machine's (8a2a604b), while platform and networkstack carry ours | Cached decoded frames: kernel patch 0004 (rkvdec/hantro `allow_cache_hints`), FFmpeg 0011 (`V4L2_MEMORY_FLAG_NON_COHERENT`), ffmpeg_codec2 0002 (`av_hwframe_map`, one read instead of copy + read). Edge1 Tools: Power card - restart and shut down |
| 24 | Six boots: the first at the power-test clocks, then full speed; five ended in a reset within 1-3 minutes of Android starting - before any video - with nothing in ramoops (pmsg only, no panic, no oops). The board negotiates no USB PD on mainline (Khadas' 4.4 kernel drives two FUSB302s; mainline's DT has neither), so the supply stays at 5V: a brownout under load. Video got worse, 1080p too: every rkvdec CAPTURE allocation failed with ENOMEM - `dma_alloc_noncontiguous()` takes only DMA_ATTR_ALLOC_SINGLE_PAGES and rkvdec also sets DMA_ATTR_NO_KERNEL_MAPPING (a WARN, kernel/dma/mapping.c:770) - so FFmpeg dropped the hwaccel and VP9 went to the software decoder, single-threaded | Kernel 0004 masks the attributes in vb2-dma-contig's non-coherent allocation; FFmpeg 0011 retries coherent if the cached allocation fails. Kernel 0005 + TYPEC/TCPM/FUSB302=y: both USB-C ports ask for 5/9/12V; `pd=` in edge1-options.txt (0/5/9/12/15/20) rewrites the dtb in boot.scr (`fdt set`). Memory options: zram=, sd_readahead_kb=, sd_write_delay_s=; bootwatch's power.txt |
| 25 | No Android: edge1-boot.log at `booti` with `edge1_pd=12V`, the ramoops region all 0xff (a power loss - a panic would have left the kernel log), no edge1-logs. The supply hears nothing from the board for ~10s (the eMMC's U-Boot does no PD), stops advertising, and tcpm - VBUS present, no caps - goes Soft_Reset, then Hard Reset, and a Hard Reset makes the source cut VBUS: a power cut on every boot (tcpm warns "might result in machine power-loss") | Kernel 0006: on a sink-only, bus-powered port that had VBUS at start, Hard Reset is withheld - one Get_Source_Cap, then SNK_READY at 5V without a contract. Owner asked to try pd=0 on card 25 to confirm |
| 26 | **12V over USB PD** on the second port (fusb302 at i2c4): the supply offered 5/9/12/15/20V and PPS while the kernel started, tcpm asked for 12V 3A at 1.4s, no Hard Reset needed; 928s at the power-test clocks, no reset. Video on the hardware decoder with cached buffers (`capture buffers cached`), but 60 fps streams (VP9 and H.264, 720p and 1080p) played at 30 and 1440p VP9 at ~9. Every frame went out as YV12, which minigbm allocates without scanout, so the GPU composed every video frame (the display is 1080p60; composition of the UI was DEVICE); rkvdec's core and CABAC clocks are set by nothing | ffmpeg_codec2 0003: NV12 output for hardware frames (flexible YUV = NV12 with scanout in minigbm; plane copies, not swscale) and a per-frame `perf:` log line; kernel 0007: rkvdec core/CABAC at 400 MHz; bootwatch `playing-N.txt` while a video plays; full speed is the default mode again |
| 27 | 708s at **full speed** (A72 1800, GPU 800) on 12V PD, no reset. Video: 1080p60 at 60 fps, 1440p60 at 41-50, 4K60 at ~26 (`perf:` decode 17-24 + copy 14-17 ms per 4K frame, serial). NV12 never reached the screen: minigbm refused it (`Unsupported combination ... DRM_FOURCC_9999 ... HW_COMPOSER`; AOSP's generic gralloc has no DRV_ROCKCHIP, so rockchip-drm gets the dumb driver, NV12 without scanout) and the component fell back to YV12. And SurfaceFlinger had every layer CLIENT (composition efficiency 0.07): HDMI ran from the little VOP (CRTC 0, `ports = <&vopl_out>, <&vopb_out>`), one plane besides the cursor | Kernel 0008: little VOP off, HDMI on the big one (3 planes, NV12 + scaling on two); `vop=lit` undoes it in boot.scr. minigbm 0001: NV12 + SCANOUT for "rockchip" in the dumb driver (host-tested). ffmpeg_codec2 0004: 2 frame threads for the hwaccel - decode overlaps the copy. edge1-options: `vop`, `video_hw`, `video_nv12`, `video_threads`; `playing-N.txt` adds the DRM state |
| 28 | Owner: "4K plays fine at 30 fps". `edge1_vop=big`; 516s, no reset. 4K VP9 at a steady 30 (the clips' rate: `fetch` 10-13 ms is the player pacing), decode 4-5 ms (waiting on the worker, `2 frame thread(s)`), copy 13-20 ms; 1440p at 30, bursting to 54. The DRM state shows the 4K NV12 buffer on plane 0, scaled by the VOP to 1209x680, the GPU at 200 MHz. But with the video full screen everything went back to CLIENT (`Failed to test commit` 60% of frames, GPU at 800 MHz): the performance overlay has alpha 0.8 - the window manager's cap for an untrusted overlay that lets touches through - and the VOP's planes have no alpha property, so drm_hwcomposer had no plane for it and no plan at all | Edge1 Tools: the overlay is a trusted one (`setTrustedOverlay`, INTERNAL_SYSTEM_WINDOW; system uid, platform-signed), alpha 1. ffmpeg_codec2 0005: frames above 1080p copied in 64-row bands by 2 threads (`video_copy_threads`) - one core is over budget for 4K60 |
| 30 | Six boots (b8e833f + PR #4, built 2026-10-06 18:13 IDT), none reset: the two with a saved pstore were restarts from Android - the console ends in `reboot: Restarting system` (edge1-logcheck called them resets; it now reads the ending). Video, boot 3 (SmartTube, VP9 on rkvdec, `capture buffers cached`): **card 28's fix holds** - with the trusted overlay at alpha 1 and a 4K video full screen, three layers DEVICE, the NV12 buffer on win0 scaled to 1920x1080, 0 of 3043 frames failed a test commit, the GPU at 200 MHz. 1440p60 at a steady 60 (card 27: 41-50); a 3500x2150 24 fps clip at its own rate. **4K60 at 35-43 fps**: decode 5 ms, map 2, copy 16-17 ms per frame - the copy with 2 threads is no shorter than card 28's on one (13-20 ms), and 1440p copies at the same ~0.75 GB/s, so the copy is limited by memory, not a core: the destination is the dumb buffer rockchip-drm maps write-combined. The failed test commits in playing-1/2 (30%, 6%) were counted since the previous dump, menus and previews included; the cursor plane (win3) is the one drm_hwcomposer ignores, win2 cannot scale | edge1-logcheck: pstore with an orderly ending is a restart, failed test commits with the video on a plane and no CLIENT layer are a WARN |

## Lessons that cost a card each (check these first next time)

* **Device node modes belong to `ueventd.edge1.rc` only.** It is parsed (imported
  from `/system/etc/ueventd.rc`) and works; an rc `chmod` at `boot` silently overrode it.
* **Graphics on this board:** rockchip-drm has no render node, so minigbm opens
  `/dev/dri/card0` in *every* process (allocator, mapper in each app) - it must be 0666
  and `gpu_device`. drm_hwcomposer opens card0 only when SurfaceFlinger registers, so
  it cannot win the implicit-master race; kernel patch 0001 makes master explicit.
* **The AIDL audio HAL builds its modules from `audio_policy_configuration.xml`**: v7
  format, no xi:include, built-in devices only in `<attachedDevices>` (HDMI is a
  "Speaker" on ALSA card 0), and exactly the IModule set the APEX declares (default,
  r_submix, bluetooth). verify-tree validates against `build/schema/` and the HAL rules.
* **init.rc resets `sys.use_memfd` to false in post-fs-data**; the `/product` rc sets it
  back. There is no ashmem in 6.12.
* **AOSP's TV base has no launcher, setup wizard or keyboard** - device.mk adds the AOSP
  ones. Check the installed app list (logcat paths) against the tree's module list.
* **Mainline vs Android common kernel gaps** are fixed as patches in
  `device/khadas/edge/kernel/patches/` (applied by build-kernel.sh; check-kernel-fragment.sh
  checks they apply): 0001 DRM master, 0002 cgroup v1 CAP_SYS_NICE.
* **F-Droid** comes from `build/fetch-fdroid.sh` (run by place-device.sh): downloaded
  on the owner's machine (f-droid.org is not reachable from this sandbox), accepted only
  with F-Droid's signing certificate (SHA-256 43238d51...a9c9ccab; card 16's F-Droid
  was accepted, so the pinned value matches what f-droid.org serves),
  cached in `~/.cache/edge1`; on failure the image is built without it.
* **The module probe greps `LOCAL_MODULE`/`name:` text; it cannot see Make guards.**
  `wpa_supplicant` and `hostapd` passed it for 16 cards while
  `external/wpa_supplicant_8/Android.mk` skipped them (no `WPA_SUPPLICANT_VERSION`), and
  PRODUCT_PACKAGES drops unknown names silently. When a HAL "is not there", check the
  module's guard before anything else.
* **Built-in drivers load firmware before `/vendor` exists.** brcmfmac and hci_bcm ask
  within 2s of power-on; their firmware goes to the ramdisk's `/lib/firmware` as well
  (verify-tree [11] checks every `/vendor/firmware` file has a ramdisk twin).
* **No vendor Wi-Fi HAL on brcmfmac.** A declared IWifi that cannot start blocks Wi-Fi;
  undeclared, the framework runs HAL-less (wificond + wpa_supplicant), as GloDroid does.
* **Bluetooth = kernel hci_bcm + AOSP's default AIDL HAL over an HCI user channel**, and
  `/dev/rfkill` must stay root-only (the HAL soft-blocks hci0 when it can, and the kernel
  then refuses the bind with -ERFKILL).
* **Third-party APKs are not system prebuilts.** The build rewrites a PRESIGNED APK
  with compressed native libraries (breaking its v2 signature) or, with an SDK
  version set, refuses it; and Android extracts no libraries for an unupdated system
  app. They ship as files and Edge1 Tools installs them on first boot.
* **`cmd | grep -q` under `set -o pipefail` is a bug, every time.** grep exits on the
  first match, the writer dies of SIGPIPE (141), and the pipeline "fails". The first
  fetch-apps run refused every APK this way (`unzip -l | grep -q`); provision-wsl.sh
  hit the same class three times. Test with a real-sized input, or don't pipe.
* **brcmfmac reports every connect failure as status 16.** Card 17's associations
  failed inside the firmware's own WPA handshake; `brcmfmac.feature_disable=0x82000`
  moves it to wpa_supplicant, where a wrong key says so.
* **Nothing sets the Java heap unless the device does.** Without `dalvik.vm.heapsize`
  every Java process, system_server included, gets AndroidRuntime's built-in 16MB
  ("Clamp target GC heap from 40MB to 16MB" in logcat). Device trees inherit one of
  `frameworks/native/build/*-dalvik-heap.mk`; this one did not until card 18.
* **Android 14 installs system apps "stopped"** (`config_stopSystemPackagesByDefault`):
  no BOOT_COMPLETED until the app is opened once. A system app that must run at first
  boot needs `<initial-package-state package=".." stopped="false"/>` in a sysconfig
  file (Edge1 Tools: `edge1-tools.xml`).
* **defconfig's `=m` is "off" here** (no modules are shipped): the fan driver
  (`SENSORS_PWM_FAN`) sat at `=m` until card 18. check-kernel-fragment only proves
  what the fragment names; anything the board needs that it does not name, check.
* **A hard reset with nothing logged is not necessarily heat.** Card 18's overlay
  showed 40-45C; the resets came right as the overlay started (and with it a GPU job
  fault). Read the temperatures before blaming them - bootwatch now logs them.
* **A module in defconfig can leave a built-in driver probing forever.** The PCIe
  controller was `=y`, its PHY `=m`: the controller deferred and was re-probed every
  time any other device bound, for the whole boot. A "deferred probe pending" line in
  dmesg names the driver to look at.
* **Ramoops with bit errors is a hardware reset.** A software reboot (panic, watchdog
  in init, bootwatch) leaves it clean (card 16); a power cut leaves nothing (card 17);
  card 19's was all there and flipped throughout - the DRAM lost refresh without losing
  power. Look at power and voltages, not at the last log line.
* **Product rc files run as init; vendor ones as vendor_init.** /sys/power/wake_lock
  and swapon are init's (`init.edge1.standby.rc` is on /product for that), and
  `swapon_all`/`mount_all` run in init itself even from a vendor file.
* **AOSP's `development/tools/make_key` exits 1 whatever happens** (its EXIT trap ends
  in `exit 1`): judge it by the files it leaves, never by its status.
* **Warnings for the owner go to stdout.** The Windows transcript (the report) keeps a
  native command's stdout, not its stderr - local-config's key failure was invisible.
* **SELinux before a build:** `build/dev/check-sepolicy.sh <system/sepolicy>` compiles
  the vendor policy with AOSP's - every neverallow, and public types only for vendor.
* **Volume on a TV box.** AudioService starts a television's media volume at a quarter
  (`MAX/4`, 3 of 15) and keeps only real HDMI/ARC devices at full volume. This board's
  HDMI is the HAL's "Speaker", so Android's volume scales the signal: near silence
  that looks like no sound. `ro.config.media_vol_default` sets the start; the volume
  itself is in `dumpsys audio` (`audio.txt`).
* **Other people's projects are patched, not forked.** This repository is the only
  one the build can push to, so changes to synced projects live in
  `device/khadas/edge/patches/<path>/` and `build/apply-patches.sh` applies them
  (kernel: build-kernel.sh, same scheme). Export with `git format-patch`; a commit
  whose message swallowed a diff (an empty-bodied original) makes a patch that
  applies its hunks twice and fails - check `grep -c '^@@'` against the commit.
* **A seccomp policy is part of a codec's ABI.** Code new to a media service (here
  FFmpeg's request hwaccels: select() is pselect6) needs its syscalls in the
  service's policy, or the first use kills the process with SIGSYS.
* **A HAL from outside AOSP needs its instance name in a framework matrix.**
  check_vintf refuses a manifest entry no framework matrix names; AOSP's allow the
  Codec2 store only as default/software, and ffmpeg_codec2 registers "ffmpeg".
  `vintf/framework_compatibility_matrix.xml` names it; verify-tree [4c] keeps the
  list of such services. The build only finds out at 94%, while packaging.
* **A coherent V4L2 buffer is uncached for the CPU.** vb2-dma-contig maps it
  write-combined; reading a decoded frame back runs at a few hundred MB/s on the
  RK3399 - 4K at 9 fps with idle CPUs. A queue with `allow_cache_hints` plus
  `V4L2_MEMORY_FLAG_NON_COHERENT` from the client gives cached buffers and vb2 does
  the cache maintenance. Idle CPUs and a slow pipeline mean memory, not compute.
* **YV12 never reaches a display plane here.** minigbm's resolve helper takes
  BO_USE_SCANOUT off YVU420_ANDROID, so a YV12 video layer is always composed by the
  GPU; a flexible YUV buffer is NV12 with scanout. And swscale's NV12-to-NV12 copy
  drops the chroma of a semi-planar destination - copy planes by hand.
* **One layer drm_hwcomposer cannot place costs every plane.** No layer is
  rejected alone: a layer no plane is valid for (plane alpha without an "alpha"
  property, a coverage blend, a transform) makes the whole plan fail, and the frame
  goes to the GPU - counted as "Failed to test commit frames". The window
  manager sets alpha 0.8 on any untrusted overlay with FLAG_NOT_TOUCHABLE; the
  layer list's `color{< 0, 0, 0, 0.799805 >}` shows it.
* **Count the planes before blaming the GPU.** A dump with every layer CLIENT means
  the composer had nowhere to put them. Mainline's rk3399 display-subsystem lists
  the little VOP first, so it is CRTC 0 and takes HDMI - one plane. drm_hwcomposer
  logs only "Ignoring cursor plane"; `/sys/kernel/debug/dri/0/state` says which CRTC
  and what each plane shows. And a buffer the allocator refuses never gets that far:
  minigbm's combinations are per backend, and AOSP's generic build has no rockchip
  backend - check the backend that actually runs (drv.c's list, Android.bp cflags).
* **A resets-without-a-trace pattern on this board is power, and PD is software.**
  Nothing in ramoops, resets clustered at load peaks: brownout. The Edge's USB-C
  inputs only leave 5V when the kernel's FUSB302 driver asks for more; mainline's
  DT did not describe the chips. Kernel 0005 does; `pd=0` turns it off again.
* **PD from the kernel comes too late for a strict supply.** A source whose first
  Source_Capabilities go unanswered (the bootloader does no PD) stops advertising,
  and only a Hard Reset - VBUS off - restarts it. On a board without a battery
  that is a power cut, so the powering port never sends one (kernel 0006); PD then
  works with supplies that keep advertising or answer Soft_Reset/Get_Source_Cap.
* **Read the callee's argument checks, not only the patch's.** Patch 0004 v1
  applied and compiled, and failed every allocation at run time:
  `dma_alloc_noncontiguous()` refuses any attribute but ALLOC_SINGLE_PAGES. A
  fallback in the user-space half (FFmpeg retries coherent) keeps the next such
  mistake from costing the feature. `build/dev/check-kernel-build.sh` compiles
  patched kernel files and dtbs here; it cannot run them.
* **aapt2: a dotted style name is a child.** `<style name="Text.Body">` without
  `parent=` inherits `Text`, and a missing `Text` stops the link (the first build
  of the Material 3 screens, at 11%). A regex check of `@style/` references does
  not see it; `build/dev/check-edge1tools.sh` runs the real aapt2.
* **Images:** only the SD card is built during bring-up (`stage_images` in
  provision-wsl.sh, build-images.sh default); eMMC/NVMe are commented out.

## Open, in rough order

* Release polish (2026-12-23), first in card 33; what it holds is in docs/RELEASE.md. **Not
  yet run on a board.** Tested off it: the boot script in U-Boot's sandbox
  (`build/dev/test-bootscr-options.sh`), the board scripts
  (`build/dev/test-edge1-scripts.sh`), the SELinux policy against r75's
  (`build/dev/check-sepolicy.sh`, userdebug and user), the apps under Robolectric. To
  look at on the first card, in this order:
  - it boots at all with SELinux enforcing: `boots.txt`, and edge1-logcheck's "SELinux"
    line, which lists what was denied. Two failed boots make a safe one by themselves;
    `selinux=permissive` in edge1-options.txt is the switch.
  - Bluetooth: its app is signed with AOSP's own test certificate (it comes prebuilt in
    the btservices APEX) and got no SELinux domain of its own; mac_permissions.xml names
    that certificate now. No remote and "bluetooth" denied: look there first.
  - the logo on HDMI, then the animation, with no kernel text between.
  - the setup: pairing opens by itself with no remote connected, and closes once there is.
  - `edge1-reset` lines in dmesg after a reset from Settings.
  - U-Boot takes 16 words a command (CONFIG_SYS_MAXARGS): the card's edge1-boot.log was
    garbage up to card 32 because `env export` had 21. check-uboot-script.py counts now.
* Whole-tree review (2026-12-23), first in card 32. **Not yet run on a board**; the
  scripts are tested off it with `build/dev/test-edge1-scripts.sh`. To check there:
  - The installers (`install=`, adb, `flash-emmc.sh`) zero misc, metadata and the
    start of userdata. Before, a disk that had held another system (Armbian on this
    eMMC) or an earlier install kept its data under the new table, and Android
    formats only blank partitions. Do not install from cards 29-31 onto such a disk.
  - `system=nvme`: bootwatch and Edge1 Tools use the EDGE1BOOT that booted the board
    (the card), not the copy on the SSD: `by-name/bootfs` names the SSD's.
  - Edge1 Tools: a mode or the logs switch pressed while the previous request still
    runs is carried out (init ignores a start of a running service).
  - `logs=0` also switches off the Bluetooth HCI log and Wi-Fi verbose logging that
    an earlier boot with logs had switched on for good.
* Video, 4K60 (card 30: 35-43 fps; every layer DEVICE, the overlay at alpha 1 -
  confirmed). The frame copy into the output buffer takes 16-17 ms whether one
  thread or two do it (~0.75 GB/s, 1440p the same rate): not a core but memory -
  the DRAM, or the write-combined dumb buffer. Card 32 measures which: the
  bootwatch's `misc.txt` has the DDR clock (`pll_dpll`, as the bootloader left it:
  this kernel has no DMC devfreq) and a `memcpy: N MB/s` line, and `playing-N.txt`
  the DDR clocks while a video plays; edge1-logcheck prints both as "memory". A
  memcpy near 0.75-1.5 GB/s with the DDR at 400 MHz or less means the DRAM is the
  wall (then: DDR at its rated clock - the bootloader's DDR init or DMC devfreq,
  both untested here); a memcpy well above the copy's rate means the write-combined
  destination is (then: a cached destination - minigbm allocating video buffers from
  a cached dma-buf heap, imported into rockchip-drm for scanout). Either way the
  copy itself is the bigger prize: **zero copy, written for card 33 - not compiled
  or run yet** (ffmpeg_codec2 0006, HW_DECODE.md phase 4; written against r75's
  sources from the laptop): towards a surface, rkvdec's CAPTURE dmabuf goes out
  wrapped in a hand-made minigbm handle, and Codec2's client attaches it to the
  surface's queue. On the board: `zero copy: decoder buffers go to the display`
  once in logcat, then `perf:` lines with the format `drm_prime` and copy ~0;
  a `zero copy: ...; copying frames from now on` warning names why it fell back.
  Risks to watch: a new GraphicBuffer import per frame in SurfaceFlinger (attach
  rather than a fixed slot), an old frame flashing if the hold (4 frames,
  `persist.vendor.edge1.hwdec_zerocopy_hold`) is too short, and SELinux under
  enforcing (mediacodec.te lets the composer use mediacodec's fds and it and
  SurfaceFlinger map the metadata memfd; checked with check-sepolicy, not on a
  board). `video_zerocopy=0` in edge1-options.txt is the copy as before.
  On a 1080p TV, 1080p60 plays at 60.
* On a 4K TV the big VOP offers 3840x2160 modes, and Android picks the
  TV's preferred mode - the UI rendered at 4K by a Mali T860. Now capped: `ui=` in
  edge1-options.txt (default 1080) goes through boot.scr as androidboot.edge1.ui, and
  init.edge1.rc sets ro.surface_flinger.max_graphics_* to 1920x1080; `ui=native` drops
  the cap. **Built, not yet run on a board.** On a 1080p TV (the owner's Samsung) it
  must change nothing: boots.txt's `ui:` line shows 1920x1080, the DRM state the
  same 1920x1080 mode as card 28. On a 4K TV the client target is 1080p and the VOP
  scales it (the `plane` in the DRM state has src 1920x1080, crtc 3840x2160); if
  drm_hwcomposer cannot find a scaling plane for it, the screen stays black and
  `ui=native` is the way back.
* Launcher choice lost on reboot (card 30: another launcher installed and chosen,
  the stock one back after a reboot). Card 30's logs cover no switch, so the cause
  is not known. Edge1 Tools now keeps the launcher picked with its "Default
  launcher" button and, after boot, makes it HOME again and goes home to it if
  Android has another one; bootwatch's packages.txt shows the HOME role holder,
  what HOME resolves to, every launcher and the role in roles.xml, and the log
  checker's `launcher` line says whether the kept one came back. **Not yet run on a
  board.** To check: pick the launcher with the button, reboot, send the logs; the
  `Edge1Launcher` lines in logcat say what Android had at boot.
* PD stays to be watched (power.txt); full speed is the default mode now.
  Edge1 Tools' Power card and the logs switch, still untried.
* Power: card 23 ran 920s without a reset; card 24 reset five times at 5V (no PD).
  Card 25 negotiates PD; next a long session at full speed.
* Hardware video decode: docs/HW_DECODE.md. Phases 1-3 confirmed (cards 21, 23);
  3b on card 24; HEVC needs a newer kernel (rkvdec HEVC is not in 6.12).
* Wi-Fi lost for a whole boot, now and then (logs of 2026-10-11, boot-00005): the
  SDIO card turned up between the switch to /system and the /vendor mount, so
  brcmfmac found its firmware in neither the ramdisk nor /vendor (dmesg: "Direct
  firmware load for brcm/brcmfmac4359-sdio.bin failed with error -2", then "HT
  Avail timeout"; wificond: "Can't get wlan0 index"). init.edge1.rc now binds
  brcmfmac again on post-fs-data. **Not yet run on a board**; the log checker's
  Wi-Fi line says "a second probe loaded it" when it saves a boot. Not Bluetooth's
  doing: Wi-Fi runs on 5 GHz (5220 MHz), and Bluetooth was up in that boot.
* Bluetooth remote (a generic BLE one, "BLE_TEST_412", 11:22:33:01:0F:99) paired on
  the third try in that boot - the first two timed out waiting for the remote, 30s
  each, likely out of pairing mode by then - and worked over HID. After a reboot
  (boot-00006) the stack had it bonded and armed the background connection, but the
  remote never connected in 510s although the owner pressed its keys. The stack
  ran with LE privacy on (a new random address each boot), which cheap remotes
  that call back to the address they bonded with do not follow: device.mk now
  sets bluetooth.core.gap.le.privacy.enabled=false (expect "Local BLE Privacy
  enabled:false" in logcat; the remote must be paired again once). A guess until a
  board shows it - so the bootwatch now also turns on Bluetooth's HCI log and
  copies btsnoop_hci.log into the boot's folder every minute (open it in
  Wireshark: does the remote advertise after a key press, and to which address).
  **Not yet run on a board.** The TV (Samsung UA46F5000) has no HDMI-CEC at all:
  it acknowledges nothing, so its remote cannot drive Android; the owner declined
  the board's IR receiver.
* Pairing a remote with nothing else to steer with (owner, 2026-10-12): Edge1
  Tools' RemotePairing opens TvSettings' "Add accessory" screen 45s after each
  boot when no external remote, keyboard or gamepad is connected; TvSettings pairs
  a lone input device in pairing mode after its countdown. logcat tag Edge1Pair.
  **Not yet built or run** (no Java compile in the cloud).
* Bluetooth audio (A2DP source): the provider factory registers since the card 19 round
  (`android.hardware.bluetooth.audio-impl`); not tried with headphones yet.
* HDMI-CEC (card 30, **built, not yet run on a board**; the owner asked for it on
  2026-10-06). `CONFIG_DRM_DW_HDMI_CEC=y` (defconfig's `=m` left no `/dev/cec0`), and
  `device/khadas/edge/hdmi/`: one service, `android.hardware.tv.hdmi-service.edge1`,
  implementing IHdmiCec and IHdmiConnection over the Linux CEC API in place of AOSP's
  FIFO mocks - ported from r75's HIDL `tv/cec/1.0/default/HdmiCecDefault.cpp`
  (initiator + exclusive passthrough follower, the kernel claims the logical address;
  events on POLLPRI; no RC passthrough, the framework injects the keys). "Connected" =
  the physical address the bridge sets from the TV's EDID. Domain `hal_tv_hdmi_edge1`
  (server of both). `cec=0` in edge1-options.txt -> `androidboot.edge1.cec=0` -> the
  HAL opens no adapter. Written against the real r75 AIDL (copied off the owner's
  tree); `m android.hardware.tv.hdmi-service.edge1` builds on the owner's r75 tree
  (a70f061, lunch edge1_tv-trunk_staging-userdebug). Card 30 checks (edge1-logcheck "HDMI-CEC"): logcat
  `edge1-hdmi: /dev/cec0: ...` with a physical address (1.0.0.0 on a TV's first input)
  and `logical address 4`; the TV lists "Edge1"/the device name as a source; the TV's
  remote moves through the menus; turning the Edge1 on switches the TV's input; and the
  volume: with CEC the framework may send the volume keys to the TV and play HDMI at
  full volume (`dumpsys audio` full-volume devices) - that is CEC working, `cec=0` is
  the way back. The Edge dtsi muxes the CEC pin (`&hdmi pinctrl-0 = <&hdmi_cec>`);
  whether the line reaches the HDMI connector on this board is untested.
* init.rc's blkio.weight / cpuctl uclamp.latency_sensitive writes fail (ACK-only
  files); harmless.
* HDMI audio as HDMI (card 29, not yet run): patches/hardware/interfaces/0001 lets
  ModulePrimary connect an hdmi device port and play one stream to Speaker + HDMI Out;
  audio_policy_configuration.xml declares "HDMI Out" beside the attached "Speaker";
  Edge1 Tools' HdmiAudio connects it at LOCKED_BOOT_COMPLETED
  (setWiredDeviceConnectionState). `hdmi_audio=0` in edge1-options.txt is the way back.
  The patch was written against android-14.0.0_r55's files (no r75 source reachable
  from the cloud session); `git apply --check` passes on the owner's r75 tree
  (hardware/interfaces 5ecadeb), not yet compiled.
  Card 29 checks, in `completed/audio.txt`: `dumpsys audio` lists an HDMI output device
  connected and media routed to it (`Edge1HdmiAudio: connecting HDMI Out` in logcat,
  no `AHAL_` errors); SoundActivity's test tone plays; the volume still changes - if
  `dumpsys audio` shows HDMI with full volume behavior, AudioService took the mock CEC
  HAL for a TV that sets the loudness (playback device, `ro.hdmi.device_type=4`), and
  then the TV's remote is the volume. Card 30 confirmed all of this on the board.
* HDMI surround (card 32, **not run on a board**): 5.1/7.1 PCM and Dolby/DTS passthrough,
  by what the sink's EDID says. patches/hardware/interfaces/0002 (the audio HAL: profiles
  from the ELD, direct streams, one HDMI PCM shared between them and the mixer), kernel
  patch 0012 (dw-hdmi marks a stream as not PCM; hdmi-codec does not hold it to the PCM
  rates), the "hdmi direct" and "hdmi bitstream" mix ports in
  audio_policy_configuration.xml. `hdmi_surround=` in edge1-options.txt: 0 stereo only
  (the way back), 1 the default, 2 and 3 other sample layouts for Dolby/DTS - where the
  RK3399's controller wants the block start flag of the 21-bit sample is a guess (1: as
  in its AHB DMA mode), so a receiver that stays silent on 1 is worth trying on 2 and 3.
  Checks: edge1-logcheck's "HDMI audio" prints the sink line and the last surround
  playback; `audio.txt` has the raw EDID; stereo and the menus' sounds as before; a film
  with AC-3 lights the receiver's Dolby lamp; 5.1 PCM has voices in the centre speaker
  (FC/LFE are swapped for HDMI) and follows the volume keys; the menus sound again after
  a pause or the end of the film.
  Limits: while a surround stream plays nothing else is heard; the EDID is read once, at
  boot, so a changed TV or receiver needs a reboot (dw-hdmi has no extcon; a DRM hotplug
  watcher would do it); no TrueHD or DTS-HD MA (they need 8 channels at 192 kHz, HBR).
* system_server's `LowMemDetector` PSI trigger fails with EINVAL (unprivileged
  triggers need a 2s-multiple window on 6.x); `libprocessgroup` AddTidToCgroup EACCES
  on `foreground`; idmap2 fails one auto-generated RRO. None fatal so far.
* vold: the boot card is no longer voldmanaged (fstab). When the system moves to the
  eMMC, the installer has to put the `sdcard1` line back for that install.
* Hardware RNG (kernel patches 0009/0010, **built, not yet run on a board**): the
  TRNG in crypto1 as `/dev/hw_random`. Next card: dmesg has no rockchip-rng probe
  error, `/sys/class/misc/hw_random/rng_current` says rockchip-rng, `head -c 64
  /dev/hw_random | od -x` is not all zeros or one repeated word, and logcat has no
  prng_seeder failure. A poll timeout in the read means the TRNG never finished:
  the clocks or the reset. The bootwatch's `misc.txt` records `rng_current` and
  those 64 bytes from card 30 on (card 29 was built before); edge1-logcheck reads
  both. Until then:
* `prng_seeder` (no `/dev/hw_random` before patches 0009/0010);
  `flags_health_check` floods the console with permissive denials whenever an
  "updatable" process crash-loops; SELinux enforcing; the
  eMMC installer; our own U-Boot in TST mode.
