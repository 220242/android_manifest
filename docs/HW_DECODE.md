# Hardware video decoding

Where hardware video decoding stands on the mainline kernel, and how it gets
into Android. Today every video plays in software: 1080p H.264 and VP9 are fine
on the A72s, 4K is not.

## What the kernel has (6.12)

The RK3399 has two decoders. On mainline both are **V4L2 stateless** ("request
API") devices: userspace parses the bitstream and hands the decoder one frame or
slice at a time, with its parameters as V4L2 controls.

| Device | Driver | Coded formats, largest frame |
|---|---|---|
| `ff660000.video-codec` (VDEC) | `rkvdec` (staging) | H.264 (`S264`) 4096x2560, VP9 (`VP9F`) 4096x2304 |
| `ff650000.video-codec` (VPU) | `hantro-vpu` | MPEG-2 (`MG2S`) 1080p, VP8 (`VP8F`) 4K; JPEG encode |

Both give NV12. No HEVC: rkvdec's HEVC support is not in 6.12, so HEVC stays in
software until a newer kernel. No AV1 on this SoC at all.

`CONFIG_VIDEO_ROCKCHIP_VDEC` has been built in since the move to mainline;
`CONFIG_VIDEO_HANTRO` since card 19. `init/ueventd.edge1.rc` gives every
`/dev/video*` and `/dev/media*` to `media:media` 0660, and they are labelled
`video_device` (`sepolicy/vendor/file_contexts`).

## Why no existing Android piece drives them

* **Rockchip MPP** (`libcodec2_rk`, the Android 10 BSP's): talks to the BSP
  kernel's `/dev/mpp_service`, which mainline does not have.
* **AOSP's `v4l2_codec2`**: stateful decoders only (a decoder that parses the
  bitstream itself, like the Raspberry Pi's or Amlogic's). Stateless is a
  different protocol.
* **The framework's software codecs** (`c2.android.*`): what plays today.

## The plan: FFmpeg with v4l2-request, as a Codec2 service

FFmpeg can drive stateless decoders through its **v4l2-request hwaccel**: FFmpeg's
own parsers produce the controls, the kernel decodes, the frame comes back as a
DRM PRIME buffer. The hwaccel is not in upstream FFmpeg yet; Jonas Karlman (Kwiboo)
keeps it, rebased per release, in the `v4l2-request-n7.0`, `-n7.1.3`, `-n8.0.1`
and `-n8.1` branches of github.com/Kwiboo/FFmpeg, and LibreELEC ships it on the
same SoCs.

For Android there is already a Codec2 service built on FFmpeg:
**raspberry-vanilla's `android_external_ffmpeg_codec2`** (KonstaKANG, after
Michael Goffioul's Android-x86 work), branch `android-14.0.0_r34`, with
`android_external_ffmpeg` (FFmpeg 7.0.2, branch `android-14.0`). It registers
`c2.ffmpeg.*` decoders, and `ffmpeg_utils/ffmpeg_hwaccel.c` already asks FFmpeg for
a hardware device and copies decoded frames out to NV12 - but only for HEVC, and
the Raspberry Pi FFmpeg's request code (`v4l2_req_*`) only does HEVC. The decoder
side of this board is the opposite: H.264 and VP9.

### Phase 1 - the decoders, seen from the board (card 19)

* hantro built in; node permissions; this document.
* `edge1-v4l2-probe` (`device/khadas/edge/tools/v4l2-probe`): for each
  `/dev/video*` the driver and every format with its largest size, for each
  `/dev/media*` its driver. The bootwatch writes it into every snapshot as
  `video.txt`. Expected: rkvdec with `S264` and `VP9F`, hantro-vpu with `MG2S`
  and `VP8F`, rockchip-rga.
* **Confirmed on card 21:** `/dev/video3` rkvdec, `S264` 1x1..4096x2560 and `VP9F`
  1x1..4096x2304; `/dev/video2` hantro-vpu decoder, `MG2S` 48x48..1920x1088 and
  `VP8F` 48x48..3840x2160; `/dev/video1` the hantro JPEG encoder; `/dev/video0` RGA.
  Media controllers: `/dev/media0` hantro-vpu, `/dev/media1` rkvdec. Every capture
  format is NV12.

### Phases 2 and 3 - the FFmpeg Codec2 service, with the request hwaccels (card 23)

Built, not yet run on the board.

* **Manifest:** raspberry-vanilla's `external/ffmpeg` (FFmpeg 7.0, Android.mk and
  a pre-generated config), `external/ffmpeg_codec2` and `external/libudev-zero`,
  pinned to the commits the patches were made against. AOSP's libdrm, Mesa and
  libdav1d stay.
* **FFmpeg** (`device/khadas/edge/patches/external/ffmpeg/`): Kwiboo's
  `v4l2-request-n7.0` commits for the common request code and the H.264, MPEG-2,
  VP8 and VP9 hwaccels, ported onto raspberry-vanilla's tree with their authors.
  Left out: `configure` (the Android build reads `android/config.mak`), Kwiboo's
  HEVC (this tree has the Raspberry Pi's, and rkvdec has no HEVC on 6.12) and the
  `hwcontext_drm` "no DRM device" hack (already there). The last patch is ours: the
  four hwaccels on in the Android config, libdav1d off (AOSP's is a static library
  for its own AV1 decoder), and two things the Android headers lack -
  `v4l2_timeval_to_ns()` (an inline function bionic's uapi copy drops) and
  `fourcc_mod_is_vendor()` (libdrm >= 2.4.111). Every changed file compiles with
  clang for `aarch64-linux-android34` against bionic's android-14.0.0_r75 headers.
* **ffmpeg_codec2** (`patches/external/ffmpeg_codec2/`): `ffmpeg_hwaccel_init()`
  tries the hardware for H.264, VP9, MPEG-2 and VP8 too, unless
  `persist.vendor.edge1.hwdec=0`; E-AC-3, DTS, DTS-HD (its core) and TrueHD
  components. A stream the hardware refuses falls back to FFmpeg's software decoder
  in the same component.
* **build/apply-patches.sh** puts the patches on after sync (place-device.sh), with
  the kernel patches' bookkeeping: `<project>/.edge1-patches/` holds the applied
  set; a changed set is reverted and reapplied.
* **Device:** the service package; `media/media_codecs.xml` lists the four video
  decoders at rank 64, ahead of `c2.android.*` (0x200) and reported as hardware,
  and the audio decoders AOSP lacks; a seccomp extension, because the request code
  waits with `select()` - `pselect6`, which the service's own policy does not allow
  and which would kill it on the first hardware frame; SELinux: the service is
  `mediacodec` (AOSP already gives it `video_device`), plus sysfs reads for
  libudev-zero's device scan.
  VINTF: the store registers as `IComponentStore/ffmpeg`, a name AOSP's framework
  matrices do not allow (`software`, `default[0-9]*`, `vendor[0-9]*_software`), so
  `vintf/framework_compatibility_matrix.xml` adds it - check_vintf stopped the
  first build at 94% without it.

**Card 23:** working. SmartTube's 4K VP9 went to `c2.ffmpeg.vp9.decoder`,
`hw device = drm`, `Using V4L2 media device /dev/media1 (rkvdec) for VP9F`; H.264
to rkvdec as `S264`. But 4K played at about 9 frames per second with the CPUs
mostly idle: each frame was copied out of the decoder's buffer
(`av_hwframe_transfer_data`) and then read again by the component's conversion to
YV12 (`nv12 => yuv420p`), and the decoder's buffers are coherent, so the CPU's
mapping of them is write-combined - uncached for reads, a few hundred MB/s on the
RK3399. A 4K NV12 frame is 12.4 MB: ~50 ms just to read it.

### Phase 3b - cached frames, read once (card 24)

* **Kernel** (`kernel/patches/0004`): rkvdec and hantro set `allow_cache_hints` on
  their CAPTURE queues. vb2 then honours `V4L2_MEMORY_FLAG_NON_COHERENT`:
  `dma_alloc_noncontiguous` through the decoders' IOMMUs, a cached mapping, and
  the cache maintenance itself - clean at QBUF, invalidate at DQBUF.
* **FFmpeg** (`patches/external/ffmpeg/0011`): CAPTURE buffers are created with
  that flag; the first one logs `capture buffers cached (non-coherent)` or
  `uncached` - the check that the kernel patch is in.
* **ffmpeg_codec2** (`patches/external/ffmpeg_codec2/0002`): `av_hwframe_map`
  instead of `av_hwframe_transfer_data` - the conversion reads the decoder's
  buffer directly, one pass instead of two.

**Card 24:** the first version failed every CAPTURE allocation (ENOMEM):
`dma_alloc_noncontiguous()` accepts DMA_ATTR_ALLOC_SINGLE_PAGES only, and both
decoders also set DMA_ATTR_NO_KERNEL_MAPPING - a WARN at kernel/dma/mapping.c:770
and NULL. FFmpeg dropped the hwaccel, so VP9 went to the software decoder, with one
thread: 1080p stuttered too. Patch 0004 now masks the attributes in
vb2-dma-contig's non-coherent path, and FFmpeg 0011 retries with coherent buffers
when a cached allocation fails, so a kernel without the fix costs speed, not the
decoder.

Expected (card 25): the frame read at cached-memory speed (a few ms for 4K) and one
copy into the YV12 output buffer; 4K30 should keep up. Still copied, and still
composed by the GPU (SurfaceFlinger's layers were all CLIENT on card 23).

### Phase 3c - NV12 to the display, the decoder's clocks (card 27)

**Card 26:** cached buffers in place (`capture buffers cached (non-coherent)`),
yet 60 fps streams played at 30 - 720p as much as 1080p, H.264 as much as VP9 - and
1440p VP9 at about 9. The frames went out as YV12, and minigbm takes scanout off
YV12 (`drv_resolve_format_and_use_flags_helper`), so the display controller could
never show the video itself: the GPU composed every frame. And rkvdec's core and
CABAC clocks were whatever the bootloader left - nothing in mainline assigns them.

* **ffmpeg_codec2** (`patches/external/ffmpeg_codec2/0003`): hardware (NV12) frames
  go out in a flexible YUV buffer - NV12 in minigbm, scanout allowed - copied plane
  by plane (`av_image_copy_plane`; swscale's NV12-to-NV12 path drops the chroma of
  a semi-planar destination). Software frames stay YV12; a pool that refuses NV12
  gets YV12; `persist.vendor.edge1.hwdec_nv12=0` turns it off. Every two seconds a
  `perf:` line: fps, and per frame decode / fetch / map / copy in ms.
* **Kernel** (`kernel/patches/0007`): SCLK_VDU_CORE and SCLK_VDU_CA at 400 MHz
  (Rockchip's kernel: 297, and 396 for heavy streams).
* **Bootwatch:** `playing-N.txt` once a video plays - decoder interrupts per second,
  clocks, threads, SurfaceFlinger's composition of the video layer.

### Phase 3d - the video on a display plane, decode beside the copy (card 28)

**Card 27:** the clocks and full speed got 1080p60 to 60 fps, 1440p60 to 41-50 and
4K60 to about 26 (decode 17-24 ms, copy 14-17 ms per frame, one after the other).
NV12 never reached the screen: minigbm refused the buffer outright -
`Unsupported combination: pixel format:YCBCR_420_888, drm format:DRM_FOURCC_9999,
usage: ... HW_COMPOSER` - and the component fell back to YV12. And the display could
not have shown it anyway: SurfaceFlinger's dump had every layer CLIENT (composition
efficiency 0.07 since boot), because HDMI ran from the little VOP, which has a
single plane.

* **Kernel** (`kernel/patches/0008`): the little VOP disabled, so HDMI runs from the
  big one - win0 and win1 with NV12 and scaling, win2 RGB: three planes for
  drm_hwcomposer instead of one. `vop=lit` in edge1-options.txt (boot.scr) undoes it.
* **minigbm** (`patches/external/minigbm/0001`): AOSP builds the generic gralloc
  without DRV_ROCKCHIP, so "rockchip" gets the dumb driver, whose NV12 has no
  scanout. It gets BO_USE_SCANOUT for rockchip only. Checked on the host with the
  core files: the card-27 combination is unsupported before, supported after.
* **ffmpeg_codec2** (`patches/external/ffmpeg_codec2/0004`): two frame threads for
  the hardware decoders. FFmpeg runs a hwaccel that is not thread-safe one frame
  at a time, but the next frame decodes in a worker while the component copies the
  last one: max(decode, copy) per frame instead of the sum - 4K about 40-55 fps by
  card 27's numbers. `persist.vendor.edge1.hwdec_threads` (1-4).
* **Options:** `video_hw`, `video_nv12`, `video_threads` in edge1-options.txt set
  the three `persist.vendor.edge1.hwdec*` properties at boot (the bootwatch), to
  the default when the line is not there.
* **Bootwatch:** `playing-N.txt` adds `/sys/kernel/debug/dri/0/state`: the CRTC on
  HDMI and each plane's framebuffer format - NV12 on a plane is the video shown
  without the GPU.

### Phase 3e - nothing but the video on the GPU's side (card 29)

**Card 28:** 4K VP9 at a steady 30 fps (the clips' own rate), the NV12 buffer on
the big VOP's plane 0, scaled there, the GPU idle at 200 MHz. Two things left:

* Full screen, everything went back to the GPU whenever the performance overlay
  was on: the window manager gives an untrusted overlay that lets touches through
  alpha 0.8, the VOP's planes have no alpha property, and a layer no plane can
  take fails drm_hwcomposer's whole plan. Edge1 Tools makes its overlay a trusted
  one (it runs as the system uid), alpha 1.
* The copy: 13-20 ms per 4K frame on one core - over the 16.7 ms of 4K60 by
  itself. **ffmpeg_codec2 0005** copies frames above 1080p in 64-row bands that two
  threads take in turn (`persist.vendor.edge1.hwdec_copy_threads`, 1-4;
  `video_copy_threads` in edge1-options.txt).

### Phase 4 - zero copy (card 33, not compiled or run yet)

**Card 30:** 4K60 at 35-43 fps - the copy into the output buffer 16-17 ms per frame
with one thread or two, ~0.75 GB/s: memory-bound. So the copy goes.

* **ffmpeg_codec2** (`patches/external/ffmpeg_codec2/0006`): a hardware frame stays
  a DRM PRIME frame (no map) until outputFrame. When the block pool is a
  BufferQueue one (output to a surface), the frame's one dmabuf - NV12, both planes
  at the decoder's pitch, sized to the coded size - is wrapped in a
  `cros_gralloc_handle` built by hand (minigbm's layout: the dmabuf twice for the
  two planes, a 4 KiB memfd for the mapper's metadata region, an id from the
  dmabuf's inode with the top bit set), then `WrapNativeCodec2GrallocHandle`,
  `priorGraphicAllocation`, `_C2BlockFactory::CreateGraphicBlock`. A block from no
  pool is attached to the surface's queue by Codec2's client
  (`OutputBufferQueue::outputBuffer`). The last 4 frames are held
  (`persist.vendor.edge1.hwdec_zerocopy_hold`, 0-16) so FFmpeg doesn't decode into
  a buffer still on screen. Anything else - no surface (the CPU can't map a dmabuf
  imported into rockchip-drm), a layout that isn't linear NV12 in one buffer, a
  refused handle - maps and copies as in phase 3e, and says why once in logcat.
  `persist.vendor.edge1.hwdec_zerocopy=false` (`video_zerocopy=0`) turns it off.

## Checking it

* `video.txt` in a bootwatch snapshot: the nodes and formats, the decoders'
  interrupt counts (above zero only after a hardware decode), and
  `persist.vendor.edge1.hwdec`.
* logcat: `ffmpeg_hwaccel_init: ... hw device = drm` when a stream goes to the
  hardware; FFmpeg's `v4l2_request` lines name the device it picked.
* logcat: `capture buffers cached (non-coherent)` (tag FFMPEG) once per stream;
  `uncached` means the kernel lacks patch 0004.
* The performance overlay's `HW decode:` line: the decoders MediaCodecList marks
  hardware-accelerated - the four c2.ffmpeg ones once the service runs.
* `setprop persist.vendor.edge1.hwdec 0` (root) and replaying the same video tells
  hardware from software.
