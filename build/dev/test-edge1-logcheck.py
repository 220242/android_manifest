#!/usr/bin/env python3
"""Tests for build/edge1-logcheck.py, offline, in a second.

    usage: test-edge1-logcheck.py

Two things:
  1. the lines the checker looks for are still what the tree writes - the
     bootwatch's ui:/thermal/rng lines, Edge1 Tools' HdmiAudio tag and messages,
     the overlay's title, ffmpeg_codec2's perf: line. A renamed log line would
     otherwise turn a check into a silent "--".
  2. a synthetic card that passes everything comes out with no FAIL, one that
     breaks every check comes out with each FAIL, and a .zip of the card reads the
     same as the folder.
SHOW=1 prints both synthetic cards' reports. The dumpsys samples follow AOSP 14 /
drm_hwcomposer's formats; they are not copies of a real card's logs.
"""
import contextlib
import io
import os
import re
import shutil
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DEV = os.path.join(ROOT, "device", "khadas", "edge")
sys.path.insert(0, os.path.join(ROOT, "build"))
import importlib.util  # noqa: E402

spec = importlib.util.spec_from_file_location("logcheck", os.path.join(ROOT, "build", "edge1-logcheck.py"))
logcheck = importlib.util.module_from_spec(spec)
spec.loader.exec_module(logcheck)

failures = []


def expect(cond, what):
    if not cond:
        failures.append(what)


def src(*parts):
    with open(os.path.join(DEV, *parts), encoding="utf-8") as f:
        return f.read()


# --- 1. the producers -----------------------------------------------------------

bootwatch = src("bin", "edge1-bootwatch.sh")
expect('log "ui: androidboot.edge1.ui=' in bootwatch and "menus drawn within" in bootwatch,
       "bootwatch no longer logs the 'ui: androidboot.edge1.ui=..., menus drawn within WxH' line")
expect('log "thermal$line"' in bootwatch, "bootwatch's thermal line moved")
expect('echo "rng_current: ' in bootwatch and 'echo "hw_random bytes:"' in bootwatch,
       "bootwatch's misc.txt has no rng_current / hw_random bytes")
expect('echo "memcpy: $best MB/s' in bootwatch and "grep -E 'dpll|ddr'" in bootwatch,
       "bootwatch's misc.txt has no memcpy line / DDR clock")
expect('decoder interrupts $(( (b - a) / 2 ))/s' in bootwatch, "playing-N.txt's decode rate line moved")
expect('"$s/packages.txt"' in bootwatch and "signatures=" in bootwatch, "packages.txt moved")
for snap in ("120s", "completed", "timeout"):
    expect(f"snapshot {snap}" in bootwatch, f"bootwatch takes no '{snap}' snapshot")
hdmi = src("apps", "Edge1Tools", "src", "org", "edge1", "tools", "HdmiAudio.java")
expect('TAG = "Edge1HdmiAudio"' in hdmi, "HdmiAudio's log tag changed")
expect('"connecting" : "disconnecting") + " HDMI Out' in hdmi, "HdmiAudio's connect message changed")
expect('"HDMI Out " + (have ? "connected" : "not connected")' in hdmi, "HdmiAudio's as-wanted message changed")
audio_patch = src("patches", "hardware", "interfaces", "0002-audio-HDMI-surround-PCM-and-bitstreams.patch")
expect('": HDMI sink \\"" <<' in audio_patch and '"missing"' in audio_patch, "the audio HAL's sink message changed")
expect('": HDMI plays "' in audio_patch, "the audio HAL's surround message changed")
hud = src("apps", "Edge1Tools", "src", "org", "edge1", "tools", "HudService.java")
expect(f'setTitle("{logcheck.OVERLAY_TITLE}")' in hud, "the overlay's window title changed")
perf_patch = [p for p in os.listdir(os.path.join(DEV, "patches", "external", "ffmpeg_codec2"))
              if "NV12-output" in p]
expect(bool(perf_patch) and
       '"perf: %dx%d %s, %.1f fps: decode %.1f, fetch %.1f, map %.1f, copy %.1f ms/frame'
       in src("patches", "external", "ffmpeg_codec2", perf_patch[0]),
       "ffmpeg_codec2's perf: line changed")
zc_patch = [p for p in os.listdir(os.path.join(DEV, "patches", "external", "ffmpeg_codec2"))
            if "without-co" in p]
zc_src = src("patches", "external", "ffmpeg_codec2", zc_patch[0]) if zc_patch else ""
expect('ALOGI("zero copy: decoder buffers go to the display' in zc_src and
       'ALOGW("zero copy: %s; copying frames from now on"' in zc_src,
       "ffmpeg_codec2's zero copy lines changed")
cec = "".join(src("hdmi", f) for f in ("CecAdapter.cpp", "service.cpp"))
expect('#define LOG_TAG "edge1-hdmi"' in cec, "the CEC HAL's log tag changed")
for line in ('ALOGI("%s: %s (%s), %u logical addresses, physical address %x.%x.%x.%x"',
             'ALOGI("physical address %x.%x.%x.%x, logical addresses 0x%04x"',
             'ALOGI("logical address %u%s"', '"cec=0 in edge1-options.txt: ',
             '"no CEC adapter: '):
    expect(line in cec, f"the CEC HAL no longer logs {line}")
# The Wi-Fi line's "second probe" is init.edge1.rc binding brcmfmac again.
initrc = src("init", "init.edge1.rc")
expect("write /sys/bus/sdio/drivers/brcmfmac/bind mmc0:0001:2" in initrc,
       "init.edge1.rc no longer binds brcmfmac a second time")
install = src("bin", "edge1-install-boot.sh")
expect('exited $rc"' in install and '"done; powering off"' in install and "; rebooting\"" in install,
       "edge1-install-boot.sh's ending lines changed")

# --- 2. synthetic cards --------------------------------------------------------


def lc(level, tag, msg, pid=1000):
    return f"10-06 06:12:01.123  {pid}  {pid + 5} {level} {tag:<8}: {msg}\n"


SF_GOOD = """Display 0 (active) HWC layers:
---------------------------------------------------------------------------------------------
 Layer name
           Z |  Window Type |  Comp Type |  Transform |   Disp Frame (LTRB) |
---------------------------------------------------------------------------------------------
 SurfaceView[com.liskovsoft.smarttubetv/MainActivity](BLAST)#120
  rel     -2 |            1 |     DEVICE |          0 |    0    0 1920 1080 |
 Edge1 performance overlay#133
  rel      0 |         2038 |     DEVICE |          0 |    0    0  400  120 |
---------------------------------------------------------------------------------------------
+ Layer (Edge1 performance overlay#133) uid=1000
  color{< 0, 0, 0, 1 >} alpha=1
- Display on: HDMI-A-1
  Flattening state: Disabled
Statistics since system boot:
 Total frames count: 9000
 Failed to test commit frames: 12
 Failed to commit frames: 0
 Flattened frames: 0
 Pixel operations (free units) : [TOTAL: 100 / GPU: 1]
 Composition efficiency: 0.99

Statistics since last dumpsys request:
 Total frames count: 600
 Failed to test commit frames: 0
 Failed to commit frames: 0
 Flattened frames: 0
 Pixel operations (free units) : [TOTAL: 100 / GPU: 0]
 Composition efficiency: 1

"""
SF_BAD = SF_GOOD.replace("DEVICE |          0 |    0    0 1920", "CLIENT |          0 |    0    0 1920") \
    .replace("color{< 0, 0, 0, 1 >}", "color{< 0, 0, 0, 0.799805 >}") \
    .replace(" Total frames count: 600\n Failed to test commit frames: 0",
             " Total frames count: 600\n Failed to test commit frames: 360")
DRM_NV12 = """plane[31]: plane-0
\tcrtc=crtc-1
\tfb=56
\t\tformat=NV12 little-endian (0x3231564e)
\t\tsize=3840x2160
"""
DRM_RGB = DRM_NV12.replace("NV12 little-endian (0x3231564e)", "XR24 little-endian (0x34325258)")
AUDIO_GOOD = """Audio routes:
  mConnectedDevices:
  [DeviceInfo: type:0x400 (hdmi) name:HDMI Out addr: codec: 0]
- STREAM_MUSIC:
   Muted: false
   Devices: hdmi, speaker
"""
AUDIO_BAD = "Audio routes:\n- STREAM_MUSIC:\n   Devices: speaker\n"
PKG_GOOD = """== com.android.bluetooth
    signatures=PackageSignatures{1 version:3, signatures:[5f2bb0a1], past signatures:[]}
== com.android.networkstack
    signatures=PackageSignatures{2 version:3, signatures:[0b3c7e11], past signatures:[]}
"""
PKG_BAD = PKG_GOOD.replace("5f2bb0a1", logcheck.AOSP_TESTKEY)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def read_text(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def card(base, good):
    logs = os.path.join(base, "EDGE1BOOT", "edge1-logs")
    b1, b2 = os.path.join(logs, "boot-00041"), os.path.join(logs, "boot-00042")
    write(os.path.join(logs, "boots.txt"),
          "boot-00041: started, clock 2026-10-06 06:00:00, boot reason reboot, options: ui=1080\n"
          + ("boot-00041: up 400s, boot completed at 100s\n" if good else
             "boot-00041: up 250s, boot completed at 100s, pstore saved\n")
          + "boot-00042: started, clock 2026-10-06 06:10:00, boot reason reboot, options: ui=1080 hdmi_audio=1\n")
    write(os.path.join(b1, "alive.txt"), "up 400s, boot completed at 100s\n")
    write(os.path.join(b2, "alive.txt"), "up 700s, boot completed at 98s\n")
    dmesg = ("[   20.1] edge1-bootwatch: ui: androidboot.edge1.ui=1080, menus drawn within "
             + ("1920x1080" if good else "x") + " (empty: the TV's mode)\n"
             "[   30.0] edge1-bootwatch: thermal cpu=51C gpu=48C fan=1/4 policy0=1416MHz "
             "policy4=1800MHz gpu=200MHz vdd_cpu_b=1125mV vdd_gpu=975mV\n"
             + ("[   35.0] edge1-bootwatch: thermal cpu=88C gpu=80C policy4=1800MHz\n" if not good else "")
             + ("" if good else "[    2.5] rockchip-rng ff8b8000.crypto: probe failed: -110\n")
             + ("" if good else "[  300.0] Unable to handle kernel NULL pointer dereference at 0x0\n")
             + ("[    1.9] brcmfmac: brcmf_c_preinit_dcmds: Firmware: BCM4359/9 wl0: Feb 22 2022\n" if good else
                "[    1.8] brcmfmac mmc0:0001:1: Direct firmware load for brcm/brcmfmac4359-sdio.bin "
                "failed with error -2\n[    2.8] brcmfmac: brcmf_sdio_htclk: HT Avail timeout (1000000)\n"))
    write(os.path.join(b2, "dmesg.txt"), dmesg)
    logcat = (lc("I", "Edge1HdmiAudio", "connecting HDMI Out (persist.sys.edge1.hdmi_audio=1)")
              + lc("I", "C2FFMPEGVideoDecodeComponent",
                   "perf: 3840x2160 vp9, 30.0 fps: decode 4.5, fetch 12.0, map 0.3, copy 9.1 ms/frame (max 13.0 ms)")
              + lc("I", "C2FFMPEGVideoDecodeComponent",
                   "perf: 3840x2160 vp9, 59.0 fps: decode 5.0, fetch 2.0, map 0.3, copy 8.0 ms/frame (max 12.0 ms)"))
    logcat += (lc("I", "C2FFMPEGVideoDecodeComponent", "zero copy: decoder buffers go to the display "
                  "(3840x2160, pitch 3840, chroma at 8294400, held 4 frames)") if good else
               lc("W", "C2FFMPEGVideoDecodeComponent",
                  "zero copy: gralloc refused the handle; copying frames from now on"))
    logcat += lc("I", "AHAL_ModulePrimary", 'populateConnectedDevicePort: HDMI sink "SAMSUNG", ELD '
                 + ("read: PCM 2 channels; AC3 1, E-AC3 0, Atmos 0, DTS 0" if good else
                    "missing: PCM 2 channels; AC3 0, E-AC3 0, Atmos 0, DTS 0"))
    if good:
        logcat += lc("I", "AHAL_StreamPrimary",
                     "openDirect: HDMI plays a bitstream, 2 channels, 48000 Hz, format 7")
    logcat += (lc("I", "edge1-hdmi", "/dev/cec0: dw_hdmi (dw_hdmi), 4 logical addresses, physical address 1.0.0.0")
               + lc("I", "edge1-hdmi", "logical address 4") if good else
               lc("E", "edge1-hdmi", "/dev/cec0: No such file or directory")
               + lc("E", "edge1-hdmi", "no CEC adapter: CEC is off, HDMI reads as unplugged"))
    logcat += (lc("I", "AdapterState", "ON : entered ")
               + lc("W", "bt_btif_hh", "btif_hh_add_added_dev: Added device xx:xx:xx:xx:0f:99[public][BT_TRANSPORT_AUTO]"))
    logcat += (lc("I", "wpa_supplicant", "wlan0: CTRL-EVENT-CONNECTED - Connection to 90:9a:4a:0c:59:13 completed")
               + lc("D", "wpa_supplicant", "wlan0: Event ASSOC freq=5220")
               + lc("D", "CachedBluetoothDevice",
                    "onProfileStateChanged: profile HID, device XX:XX:XX:XX:0F:99, newProfileState 2")
               if good else lc("E", "wificond", "Can't get wlan0 index: No such device"))
    if not good:
        logcat += (lc("E", "AHAL_StreamPrimary", "transfer: error -5")
                   + lc("E", "prng_seeder", "Could not open /dev/hw_random")
                   + lc("F", "libc", "Fatal signal 6 (SIGABRT), code -1 (SI_QUEUE) in tid 900 (binder:900_2), "
                                     "pid 900 (audioserver)"))
    write(os.path.join(b2, "logcat.txt"), logcat)
    snap = os.path.join(b2, "completed")
    write(os.path.join(snap, "misc.txt"), "Permissive\n\nrng_current: "
          + ("rockchip-rng\nhw_random bytes:\n0000000 1a2b 3c4d 9f00 77e1 0c3d aa51 6b20 e3d4\n0000100\n\n"
              "    pll_dpll                         1       1        0        800000000   0     0  50000  Y  deviceless\n"
              "memcpy: 1830 MB/s (64MiB tmpfs to a 4MiB buffer, best of 3)\n" if good
             else "none\nhw_random bytes:\n0000000 0000 0000 0000 0000 0000 0000 0000 0000\n0000100\n"))
    write(os.path.join(snap, "audio.txt"), AUDIO_GOOD if good else AUDIO_BAD)
    write(os.path.join(snap, "packages.txt"), PKG_GOOD if good else PKG_BAD)
    write(os.path.join(snap, "surfaceflinger.txt"), SF_GOOD if good else SF_BAD)
    write(os.path.join(b2, "playing-1.txt"),
          "uptime 300s, decoder interrupts 30/s (one per frame)\n"
          + (DRM_NV12 if good else DRM_RGB) + (SF_GOOD if good else SF_BAD))
    write(os.path.join(base, "EDGE1BOOT", "edge1-install.log"),
          "2026-10-06 06:00:01 install to emmc requested\n"
          + ("2026-10-06 06:03:00 edge1-install-internal.sh emmc exited 0\n2026-10-06 06:03:01 done; powering off\n"
             if good else "2026-10-06 06:03:00 edge1-install-internal.sh emmc exited 3\n"))
    return os.path.join(base, "EDGE1BOOT")


def run(path, *extra):
    logcheck.results.clear()
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = logcheck.main([*extra, path])
    return rc, out.getvalue()


def statuses(out):
    return {m.group(2): m.group(1) for m in re.finditer(r"^(OK|FAIL|WARN|--)\s+(.+?)(?::|$)", out, re.M)}


tmp = tempfile.mkdtemp(prefix="test-edge1-logcheck-")
if os.environ.get("SHOW"):
    print(run(card(os.path.join(tmp, "g"), True))[1]); print(run(card(os.path.join(tmp, "b"), False))[1])
try:
    rc, out = run(card(os.path.join(tmp, "good"), True))
    st = statuses(out)
    expect(rc == 0, f"a good card exits {rc}:\n{out}")
    for name in ("boots", "ui (menus)", "hardware RNG", "HDMI audio", "HDMI-CEC", "Wi-Fi",
                 "Bluetooth remotes", "video playing-1.txt", "overlay alpha", "thermal", "crashes",
                 "signatures", "install", "zero copy"):
        expect(st.get(name) == "OK", f"good card: {name} is {st.get(name)}, want OK\n{out}")
    expect(st.get("memory") == "OK" and "pll_dpll 800 MHz; memcpy 1830 MB/s" in out,
           f"good card: memory line\n{out}")
    expect("perf 3840x2160 vp9: 2 lines, fps 30-59" in out, f"good card: perf summary missing\n{out}")

    bad = card(os.path.join(tmp, "bad"), False)
    rc, out = run(bad)
    st = statuses(out)
    expect(rc == 1, f"a bad card exits {rc}")
    for name in ("boots", "ui (menus)", "hardware RNG", "HDMI audio", "HDMI-CEC", "Wi-Fi",
                 "video playing-1.txt", "overlay alpha", "crashes", "install"):
        expect(st.get(name) == "FAIL", f"bad card: {name} is {st.get(name)}, want FAIL\n{out}")
    for name in ("thermal", "signatures", "Bluetooth remotes", "zero copy"):
        expect(st.get(name) == "WARN", f"bad card: {name} is {st.get(name)}, want WARN\n{out}")

    # SELinux: the mode the bootwatch notes, what enforcing denied, and a safe boot.
    def selinux(tail):
        c = card(os.path.join(tmp, "selinux"), True)
        with open(os.path.join(c, "edge1-logs", "boot-00042", "dmesg.txt"), "a") as f:
            f.write(tail)
        o = run(c)[1]
        return statuses(o).get("SELinux"), o
    done = "[   60.1] edge1-bootwatch: boot completed, SELinux Enforcing\n"
    denial = ("[   61.0] type=1400 audit(1.2:3): avc:  denied  { read } for  pid=7 comm=\"x\" name=\"type\" "
              "scontext=u:r:hal_health_default:s0 tcontext=u:object_r:sysfs:s0 tclass=file permissive=%d\n")
    expect(selinux("")[0] == "--", "SELinux: a card from before the line")
    expect(selinux(done + denial % 1)[0] == "OK", "SELinux: enforcing, a permissive domain's denial")
    st1, o1 = selinux(done + denial % 0)
    expect(st1 == "WARN" and "hal_health_default -> sysfs:file {read} x1" in o1, f"SELinux: a denial\n{o1}")
    expect(selinux("[   60.1] edge1-bootwatch: safe boot (two boots in a row did not complete): "
                   "SELinux Permissive, until\n")[0] == "FAIL", "SELinux: a safe boot")

    # hdmi_audio=0 is a choice, not a failure.
    lpath = os.path.join(bad, "edge1-logs", "boot-00042", "logcat.txt")
    write(lpath, lc("I", "Edge1HdmiAudio", "HDMI Out not connected, as wanted"))
    rc, out = run(bad)
    expect(statuses(out).get("HDMI audio") == "OK", f"hdmi_audio=0 should be OK\n{out}")

    # A zip of the EDGE1BOOT folder, as the owner sends it.
    z = os.path.join(tmp, "edge1-logs.zip")
    good = os.path.join(tmp, "good", "EDGE1BOOT")
    with zipfile.ZipFile(z, "w") as zf:
        for dirpath, _, files in os.walk(good):
            for f in files:
                p = os.path.join(dirpath, f)
                zf.write(p, os.path.relpath(p, os.path.dirname(good)))
    rc, out = run(z)
    expect(rc == 0 and statuses(out).get("video playing-1.txt") == "OK", f"zip: rc {rc}\n{out}")

    # A warm restart keeps the ramoops: "pstore saved" is a reset only when the
    # console stops without the kernel's reboot line (card 30's menu restarts).
    logs = os.path.join(good, "edge1-logs")
    boots_txt = read_text(os.path.join(logs, "boots.txt"))
    write(os.path.join(logs, "boots.txt"), boots_txt.replace(
        "boot-00041: up 400s, boot completed at 100s\n",
        "boot-00041: up 400s, boot completed at 100s, pstore saved\n"))
    console = os.path.join(logs, "boot-00041", "pstore", "console-ramoops-0")
    for ending, want in (("[  400.1] reboot: Restarting system with command ''\n", "OK"),
                         ("[  400.1] reboot: Power down\n", "OK"),
                         ("[  399.0] Kernel panic - not syncing: Oops: Fatal exception\n", "FAIL"),
                         ("[  399.0] edge1-bootwatch: thermal cpu=60C\n", "FAIL")):
        write(console, "[    0.0] Kernel command line: panic=20 androidboot.init_fatal_panic=true\n"
              "[  398.0] init: Reboot ending, jumping to kernel\n" * (want == "OK") + ending)
        rc, out = run(good)
        expect(statuses(out).get("boots") == want, f"pstore ending {ending.strip()!r}: want {want}\n{out}")
    shutil.rmtree(os.path.join(logs, "boot-00041", "pstore"))
    write(os.path.join(logs, "boots.txt"), boots_txt)

    # Failed test commits with the video on a plane and every layer DEVICE: the
    # counter covers the menus since the last dump too, so a WARN, not a FAIL.
    ppath = os.path.join(logs, "boot-00042", "playing-1.txt")
    playing = read_text(ppath)
    write(ppath, playing.replace(" Total frames count: 600\n Failed to test commit frames: 0",
                                 " Total frames count: 600\n Failed to test commit frames: 360"))
    rc, out = run(good)
    expect(statuses(out).get("video playing-1.txt") == "WARN", f"failures before the frame: want WARN\n{out}")
    write(ppath, playing)

    # A single boot folder, and --boot.
    rc, out = run(os.path.join(good, "edge1-logs", "boot-00042"))
    expect(rc == 0 and "boots" not in statuses(out), f"boot folder: rc {rc}\n{out}")
    rc, out = run(good, "--boot", "41")
    expect("== boot-00041" in out and statuses(out).get("ui (menus)") == "--", f"--boot 41\n{out}")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

if failures:
    print("\n\n".join(f"FAIL {f}" for f in failures))
    sys.exit(1)
print("edge1-logcheck: producers match, synthetic cards read as expected")
