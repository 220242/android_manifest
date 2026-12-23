# Toward a release build

What separates this userdebug bring-up image from something to give someone as
their TV box, what is done, and the order the rest goes in.

## What a release build is here

| | bring-up (now) | release |
|---|---|---|
| Variant | `userdebug` | `user`: no root, adb off until enabled in Developer options |
| SELinux | enforcing from card 33, permissive after two boots that did not complete | enforcing - `user` builds ignore the switch |
| Signing | the builder's own keys (dev-keys) | the same, kept |
| adb | needs authorization (pairing) | off by default, authorization |
| Logs on the card | `edge1-bootwatch` (debuggable builds only) | none |
| Verified boot | orange (unlocked, no bootloader verification) | orange: no bootloader on this path verifies AVB |

## Done

* **Signing keys.** `build/local-config.sh` makes a key set of the build machine's own
  (`~/android_khadas/keys` in the WSL distro, once) and the product signs with it:
  `ro.build.tags=dev-keys`. AOSP's test keys are public, so with them anyone could sign
  an app as "platform". Back up that directory; a fresh flash works with any set.
* **adb authorization** on every variant (`ro.adb.secure=1`). Pairing: Settings >
  Device Preferences > Developer options > Wireless debugging > "Pair device with
  pairing code", then `adb pair <ip>:<port>`; afterwards `adb connect <ip>:5555`.
* **SELinux policy** for everything the board logged as denied in normal use (cards
  18-19): graphics clients (the IMapper 5 service name, `/dev/dri`, the display and GPU
  sysfs nodes), memfd sharing between audio, media and system_server, the composer,
  storage, the console, zram, Edge1 Tools, Wi-Fi without a vendor HAL.
  `build/dev/check-sepolicy.sh` compiles it with AOSP's policy before a build.
* **TV-box basics:** standby that the remote can wake (screen off, no suspend),
  A2DP Bluetooth audio, exFAT and USB 3 drives, zram, the builder's language and time
  zone as the defaults.
* **Sound settings:** Settings > Sound & display (Edge1 Tools): media volume, a test
  sound, the output in use. The volume starts at the top, so the TV's remote sets the
  loudness - it started at 2-3 of 15 before, which was near silence over HDMI.
* **Edge1 Tools** in Material 3: performance modes (the six of edge1-options.txt,
  applied at once by the root helper edge1-ctl), the overlay, sound, launcher, the
  bundled apps, the logs switch, and restart / shut down (the board's POWER
  button or the power supply turns it on again).
* **Hardware video decoding:** H.264 and VP9 on rkvdec, MPEG-2 and VP8 on hantro,
  through FFmpeg's V4L2 request hwaccels in a Codec2 service (docs/HW_DECODE.md);
  decoded frames cached for the CPU (card 25), the next frame decoded while the last
  is copied, and the video shown on a display plane in NV12 (card 28: HDMI on the
  big VOP, minigbm NV12 scanout), copied by two cores above 1080p; from card 33
  (not run yet) not copied at all on the way to the screen. `video_hw`,
  `video_nv12`, `video_threads`, `video_copy_threads`, `video_zerocopy` and `vop` in
  edge1-options.txt switch each part back.
* **Menus at 1080p on a 4K TV:** SurfaceFlinger draws the interface within
  1920x1080 and the VOP scales it to the TV's mode, video keeping its own plane at
  full size; `ui=native` in edge1-options.txt draws at the TV's mode. Not yet run
  on a 4K TV.
* **USB-C power delivery:** the board asks its supply for 12V (9V, 5V) over USB PD
  on either USB-C port, as Khadas' own firmware does; `pd=` in edge1-options.txt
  chooses 0 (none), 5, 9, 12, 15 or 20V.
* **Memory and card writes:** zram size, the card's read-ahead and how long
  changed data may wait in RAM, each optional in edge1-options.txt.
* **Logs off:** logs=0 in edge1-options.txt (or the switch in Edge1 Tools) and
  nothing is written to the card at all - the userdebug build stops being a
  bring-up recorder without a rebuild.

### Card 33: what an ordinary TV box has (written and tested off the board only)

* **Factory reset** that resets: Settings' and Edge1 Tools' request is read from misc by
  `bin/edge1-reset.sh` before `/data` is mounted. `reset=1` in edge1-options.txt too.
* **Updating the system on the eMMC** without losing apps and settings: from the card,
  Edge1 Tools > This box, or `install=emmc-update`. The installer has a screen of its
  own, with a button that calls it off.
* **Quiet boot:** a logo from the kernel's start, the same one as the boot animation.
* **SELinux enforcing**, with a way back that needs nobody (BOOT.md).
* **NTFS** drives, read and write (kernel ntfs3 and a vold patch). One that was pulled out
  while in use, or that Windows left in its fast-startup state, is read-only until Windows
  has checked it.
* **First-run setup:** remote, language, network, time zone, the apps on the image.
* **A launcher of its own** (Edge1 Home): banners, order, hiding, uninstalling. Others are
  chosen in Edge1 Tools as before.
* **Screensaver and sleep:** a clock that moves after 10 minutes, HDMI off two hours later.
  Holding the power key asks before it shuts down.
* **A version**, in Edge1 Tools > This box: `version` in
  `apps/Edge1Tools/res/values/strings.xml`, to be raised with each release.
* **A `user` build:** `.\Start-EdgeBuild.ps1 -Variant user`. It has no bootwatch, so no
  logs, no fallback, no installer card and no clock limits read from the card.

## Left, in order

1. **Card 33 on the board:** a first boot, a reset, an eMMC update, an NTFS disk, a day of
   use with SELinux enforcing and no denial that matters.
2. **Stability** at full clocks over days, not hours.
3. **A `user` build** given a run once 1 and 2 are done.
4. **Updates over the network.** There is a way to replace the system, and nowhere to get
   it from: it needs a server, or releases on GitHub, and a signed list of versions.
5. **Verified boot** is off for good on this path: Armbian's U-Boot checks nothing.

Not reachable on this hardware and AOSP: Widevine (vendor code, and L1 needs a TEE),
Google apps and Play certification, hardware-backed keys (no TEE).
