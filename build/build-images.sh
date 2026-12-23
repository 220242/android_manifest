#!/usr/bin/env bash
#
# Khadas Edge1 - assemble the whole-disk images.
#
#   usage: build-images.sh [tree-dir] [target...]
#
# Targets (default: sdcard only during bring-up; name emmc or nvme to build them):
#   sdcard   edge1-sdcard.img   bootable card, written from a desktop with Etcher
#   emmc     edge1-emmc.img     bootable eMMC image
#   nvme     edge1-nvme.img     Android partitions for the M.2 SSD, no bootloader
#   install-emmc  edge1-install-emmc.img  the SD card, with install=emmc in
#   install-nvme  edge1-install-nvme.img  edge1-options.txt (or nvme): booted, it
#                                         installs itself (bin/edge1-install-boot.sh)
#
# Environment:
#   EDGE1_USERDATA_MIB    size of userdata, the last partition (default 16384, 16GiB);
#                         the image is the fixed partitions plus this. A card or eMMC
#                         needs about 5.3GiB more than this, so 16GiB wants a 32GB card.
#   EDGE1_SD_SIZE_MIB     total size of the card image, overriding the above
#   EDGE1_EMMC_SIZE_MIB   total size of the eMMC image, overriding the above
#   EDGE1_NVME_SIZE_MIB   total size of the NVMe image, overriding the above
#   EDGE1_FULL_IMAGE=1    write userdata's zeros into the image file in full. By
#                         default the file stops 64MiB into userdata - see
#                         "userdata: only its head is in the file" below.
#   EDGE1_NO_GZIP=1       skip the compressed copies
#   EDGE1_UBOOT_IDB=path  write this idbloader.img at sector 64 and this u-boot.itb
#   EDGE1_UBOOT_ITB=path  at sector 16384, instead of u-boot-rockchip.bin. Both or
#                         neither. For A/B-ing against a bootloader known to boot this
#                         board - see build/reference/openwrt-u-boot-2025.10/README.md.
#                         It is the same two sectors: u-boot-rockchip.bin is just those
#                         two pieces already glued together with the pad between them.
#   EDGE1_IMAGE_TAG=x     name the outputs edge1-sdcard-x.img and so on, so two
#                         variants can sit side by side. Set it when A/B-ing
#                         bootloaders: EDGE1_UBOOT_REV=v2025.07 build-uboot.sh, then
#                         EDGE1_IMAGE_TAG=v2025.07 build-images.sh ... sdcard.
#                         The pipeline never sets it, so the stage's own outputs keep
#                         their plain names.
#
# ---------------------------------------------------------------------------
# Why three images, and what is actually different between them
#
# One layout - device/khadas/edge/flash/partitions.tsv - and three media. Only
# three things differ, and only one of them is interesting:
#
#   size         all three default to a 16GiB userdata; each can be overridden.
#   file name    so all three can sit in out/ at once.
#   bootloader   the card and the eMMC get u-boot-rockchip.bin at sector 64.
#                The NVMe does not, and cannot.
#
# That last one is a property of the silicon. The RK3399 BootROM's boot sources are
# the enum in U-Boot's arch/arm/include/asm/arch-rockchip/bootrom.h:47-59 - NAND,
# EMMC, SPINOR, SPINAND, SD, UFS, I2C, SPI, USB. PCIe is not among them, so nothing
# written to an NVMe can ever be the first thing that runs. An NVMe install keeps
# U-Boot on the eMMC or on the card and puts only Android's partitions on the SSD;
# build-uboot.sh builds a U-Boot that tries card, then eMMC, then NVMe for exactly
# this reason.
#
# How each one is meant to be written:
#
#   sdcard  Balena Etcher, from the desktop. Needs nothing on the board.
#   emmc    either the on-device installer (see install-to-internal.sh, which does
#           not use this file - it copies the running card partition by partition
#           and sizes the target to the real device), or Etcher onto the eMMC while
#           U-Boot exposes it over USB with "ums 0 mmc 0". CONFIG_CMD_USB_MASS_STORAGE
#           is already in the Edge-V defconfig, so that costs nothing.
#   nvme    the same two ways, "ums 0 nvme 0" for the second.
#
# The installer is the path that does not need a serial console, and it is the one
# to prefer: a fixed-size image leaves the rest of a 128GB SSD unused, while the
# installer gives userdata everything that is there.
# ---------------------------------------------------------------------------
set -euo pipefail

# shellcheck source=build/lib-tree.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-tree.sh"
# The tree argument may be left out entirely when a target follows, so
# "build-images.sh sdcard" works. That matters on Windows: typing "" for an empty
# argument through PowerShell 5.1 into wsl.exe does not survive the trip, so the
# only command that needs no quoting is one that has no empty argument in it.
case "${1:-}" in
    sdcard|emmc|nvme|install-emmc|install-nvme) TREE_ARG= ;;
    *)                TREE_ARG="${1:-}"; shift || true ;;
esac
readonly TREE="${TREE_ARG:-$(edge1_default_tree)}"
readonly OUT="$TREE/out/target/product/edge"
readonly LAYOUT="$TREE/device/khadas/edge/flash/partitions.tsv"
readonly UBOOT="$TREE/bootloader/u-boot/u-boot-rockchip.bin"

# Sector 64 for the bootloader and 16MiB for the first partition are not arbitrary:
# the BootROM reads the Rockchip ID block from sector 64, and partitions.tsv leaves
# everything below 16MiB free for it. doc/board/rockchip/rockchip.rst:346 is where
# seek=64 comes from.
readonly UBOOT_SEEK_SECTORS=64
# Where SPL reads u-boot.itb from: CONFIG_SYS_MMCSD_RAW_MODE_U_BOOT_SECTOR, 0x4000.
# u-boot-rockchip.bin already has the FIT at this sector once written at 64, because
# binman pads to CONFIG_SPL_PAD_TO - build-uboot.sh checks that arithmetic. The number
# is needed here too for the two-file form below, which is how Armbian and OpenWrt both
# write this board (rockchip64_common.inc, write_uboot_platform).
readonly UBOOT_ITB_SECTOR=16384
readonly FIRST_PART_MIB=16
# 1MiB at the end for the secondary GPT, which sgdisk writes at the very last
# sectors of the image.
readonly GPT_TAIL_MIB=1

# ---------------------------------------------------------------------------
# An externally supplied bootloader, for A/B against one that is known to work.
#
# Three cards built from this tree have failed the same way - the board boots the
# Armbian on its eMMC - and from the outside two very different faults look identical:
# the BootROM never running the card's first stage, or SPL running and then loading
# u-boot.itb off the eMMC. Writing someone else's known-good bootloader to the same
# two sectors separates them in one card write, which no amount of reading our own
# config can do.
#
# Both variables or neither: a valid ID block without a FIT at sector 16384 is the one
# combination that produces a board which stops with no console and no clue.
# ---------------------------------------------------------------------------
#
# EDGE1_UBOOT_REFERENCE=<name> is the same thing by name: it takes the pair from
# build/reference/<name>/ and ungzips it, so a hand-run command needs no paths and
# no shell variables - PowerShell hands "$VAR" to a shell that expands it before the
# one the command was meant for ever sees it.
EDGE1_UBOOT_IDB="${EDGE1_UBOOT_IDB:-}"
EDGE1_UBOOT_ITB="${EDGE1_UBOOT_ITB:-}"
if [[ -n "${EDGE1_UBOOT_REFERENCE:-}" ]]; then
    ref="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/reference/$EDGE1_UBOOT_REFERENCE"
    [[ -f "$ref/idbloader.img.gz" && -f "$ref/u-boot.itb.gz" ]] || {
        echo "no reference bootloader '$EDGE1_UBOOT_REFERENCE' (looked in $ref)" >&2
        echo "available:" >&2; ls "$(dirname "$ref")" >&2; exit 1; }
    refdir="$(mktemp -d)"
    gunzip -c "$ref/idbloader.img.gz" > "$refdir/idbloader.img"
    gunzip -c "$ref/u-boot.itb.gz" > "$refdir/u-boot.itb"
    EDGE1_UBOOT_IDB="$refdir/idbloader.img"
    EDGE1_UBOOT_ITB="$refdir/u-boot.itb"
    echo "==> reference bootloader: $EDGE1_UBOOT_REFERENCE"
fi
readonly EXT_IDB="$EDGE1_UBOOT_IDB"
readonly EXT_ITB="$EDGE1_UBOOT_ITB"
if [[ -n "$EXT_IDB$EXT_ITB" ]]; then
    [[ -n "$EXT_IDB" && -n "$EXT_ITB" ]] || {
        echo "EDGE1_UBOOT_IDB and EDGE1_UBOOT_ITB go together; only one was set." >&2
        echo "  idbloader: ${EXT_IDB:-<unset>}" >&2
        echo "  u-boot.itb: ${EXT_ITB:-<unset>}" >&2
        exit 1; }
    for f in "$EXT_IDB" "$EXT_ITB"; do
        [[ -f "$f" ]] || { echo "no such file: $f" >&2; exit 1; }
    done
fi

TARGETS=("$@")
# The card only, by default, while the port is brought up from it; "emmc" and
# "nvme" still build when named on the command line.
(( ${#TARGETS[@]} )) || TARGETS=(sdcard)   # emmc nvme

for t in sgdisk dd od mtype mcopy; do
    command -v "$t" >/dev/null 2>&1 || { echo "$t not found (apt-get install gdisk)" >&2; exit 1; }
done
[[ -f "$LAYOUT" ]] || { echo "no layout at $LAYOUT" >&2; exit 1; }
[[ -d "$OUT" ]]    || { echo "no product output at $OUT; run build.sh first" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Per-target parameters. Kept in one place so a fourth medium is three lines.
# ---------------------------------------------------------------------------
# A tag, if given, goes before the extension rather than after the stem, so the
# files still sort together and still end in .img.
readonly TAG="${EDGE1_IMAGE_TAG:+-$EDGE1_IMAGE_TAG}"
target_file() {
    case "$1" in
        sdcard) echo "$OUT/edge1-sdcard${TAG}.img" ;;
        emmc)   echo "$OUT/edge1-emmc${TAG}.img" ;;
        nvme)   echo "$OUT/edge1-nvme${TAG}.img" ;;
        install-emmc) echo "$OUT/edge1-install-emmc${TAG}.img" ;;
        install-nvme) echo "$OUT/edge1-install-nvme${TAG}.img" ;;
        *) return 1 ;;
    esac
}
# The default size is the fixed partitions plus a 16GiB userdata (it was a fixed
# 7000MiB card, which left userdata 1.6GiB). Called after the layout is read.
target_size() {
    local dflt=$(( FIRST_PART_MIB + fixed_mib + ${EDGE1_USERDATA_MIB:-16384} + GPT_TAIL_MIB ))
    case "$1" in
        sdcard|install-*) echo "${EDGE1_SD_SIZE_MIB:-$dflt}" ;;
        emmc)   echo "${EDGE1_EMMC_SIZE_MIB:-$dflt}" ;;
        nvme)   echo "${EDGE1_NVME_SIZE_MIB:-$dflt}" ;;
        *) return 1 ;;
    esac
}
# The one real difference. See the header.
target_wants_bootloader() {
    case "$1" in
        sdcard|emmc|install-*) return 0 ;;
        nvme)        return 1 ;;
        *)           return 1 ;;
    esac
}

for t in "${TARGETS[@]}"; do
    target_file "$t" >/dev/null || {
        echo "unknown target '$t'; known: sdcard emmc nvme install-emmc install-nvme" >&2; exit 1; }
done

# The installer cards: an SD card image like "sdcard" in every byte but one file -
# bootfs's edge1-options.txt carries install=emmc or install=nvme, switched on. Booted,
# it copies itself onto that disk (bin/edge1-install-boot.sh). The bootfs is a copy,
# so the plain card's is untouched; mtools edits it without mounting anything.
installer_bootfs() {
    local target="$1" src="$2" dst="$TMP/bootfs-$1.img" what="${1#install-}" shown=eMMC
    [[ "$what" == nvme ]] && shown="NVMe SSD"
    mkdir -p "$TMP"
    cp -f "$src" "$dst"
    mtype -i "$dst" ::edge1-options.txt > "$TMP/options-$target.txt"
    cat >> "$TMP/options-$target.txt" <<EOF

# --- Установка с этой карты ------------------------------------------
# Это карта-установщик. Через минуту после загрузки Android копирует себя
# с неё на ${shown} - всё, что там было, стирается (на экране предупреждение,
# отменить - выключить питание). Потом строка ниже сама закомментируется.
# eMMC: плата выключится; выньте карту и включите - система на eMMC.
# NVMe: плата перезагрузится; карта остаётся (с неё грузится ядро, U-Boot
# платы NVMe не читает), система работает с SSD - строка system=nvme.
# Ход установки - в edge1-install.log на этой карте.
install=${what}
EOF
    mcopy -o -i "$dst" "$TMP/options-$target.txt" ::edge1-options.txt
    echo "$dst"
}

# A bootloader is needed if any requested target wants one. The external pair
# satisfies that requirement on its own - that is the whole point of it.
need_uboot=1
for t in "${TARGETS[@]}"; do target_wants_bootloader "$t" && need_uboot=0; done
if (( need_uboot == 0 )) && [[ -z "$EXT_IDB" ]] && [[ ! -f "$UBOOT" ]]; then
    echo "no bootloader at $UBOOT" >&2
    echo >&2
    echo "Run build/build-uboot.sh first. Without it these images would be written" >&2
    echo "to media the board cannot boot from - the BootROM would find no ID block" >&2
    echo "and fall through to whatever is already installed." >&2
    echo >&2
    echo "Only the nvme target can be built without it, because an NVMe never holds" >&2
    echo "the bootloader anyway:  build-images.sh $TREE nvme" >&2
    exit 1
fi

# bootfs.img is regenerated every time rather than trusted from the Build stage: it
# carries copies of the kernel, ramdisk and dtb out of boot.img, and a stale one would
# boot an older build than the boot partition next to it holds. build-bootfs.sh has
# the reason partition 1 exists at all.
"$(dirname "${BASH_SOURCE[0]}")/build-bootfs.sh" "$TREE"

# ---------------------------------------------------------------------------
# Read the layout and check every image exists before touching anything. A
# half-written image is worse than no image: it looks like a product.
# ---------------------------------------------------------------------------
declare -a NAMES=() FIXED=() IMAGES=()
fixed_mib=0
rest_index=-1
while IFS=$'\t' read -r name size image; do
    case "$name" in ''|\#*) continue ;; esac
    NAMES+=("$name"); FIXED+=("$size"); IMAGES+=("$image")
    if [[ "$size" == "rest" ]]; then
        rest_index=$(( ${#NAMES[@]} - 1 ))
    else
        fixed_mib=$(( fixed_mib + size ))
    fi
done < "$LAYOUT"

(( ${#NAMES[@]} )) || { echo "$LAYOUT has no partitions" >&2; exit 1; }

missing=0
for i in "${!NAMES[@]}"; do
    [[ "${IMAGES[$i]}" == "-" ]] && continue
    [[ -f "$OUT/${IMAGES[$i]}" ]] || { echo "  missing ${IMAGES[$i]}" >&2; missing=$((missing+1)); }
done
(( missing == 0 )) || { echo "$missing image(s) missing; run build.sh first" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Nothing Android-sparse may be dd'd.
#
# An Android sparse image is a container, not a filesystem: a 28-byte header
# (magic 0xed26ff3a) followed by chunks that each say which output blocks they
# hold. Written verbatim into a partition it is 4GiB of the wrong bytes - no ext4
# superblock, no super metadata - and the board fails to mount /system with
# nothing in any log to say why. It is the one failure here that cannot be seen by
# looking at the card.
#
# BoardConfig.mk sets TARGET_USERIMAGES_SPARSE_EXT_DISABLED so super.img comes out
# raw, which is the real fix. This is the check that the real fix is in force,
# because it went wrong once in the other direction: the build reported success,
# every image was present and the right size, and super.img was a sparse container.
# So the format is read from the file rather than assumed from the config, and if
# it is sparse it gets converted rather than written.
# ---------------------------------------------------------------------------
readonly SPARSE_MAGIC=3aff26ed   # 0xed26ff3a, little-endian, as the first 4 bytes
is_sparse() {
    [[ "$(od -An -tx1 -N4 -- "$1" | tr -d ' \n')" == "$SPARSE_MAGIC" ]]
}

readonly TMP="$OUT/image-tmp"
rm -rf "$TMP"
cleanup() { rm -rf "$TMP" ${refdir:+"$refdir"}; }
trap cleanup EXIT

find_simg2img() {
    # The build produces it only as part of otatools (core/Makefile:5561), and
    # build.sh asks for it by name for this reason.
    local candidates=(
        "$TREE/out/host/linux-x86/bin/simg2img"
        "$TREE/out/soong/host/linux-x86/bin/simg2img"
    )
    local c
    for c in "${candidates[@]}"; do
        [[ -x "$c" ]] && { printf '%s' "$c"; return 0; }
    done
    command -v simg2img 2>/dev/null && return 0
    return 1
}

declare -a RAW=()
for i in "${!NAMES[@]}"; do
    img="${IMAGES[$i]}"
    if [[ "$img" == "-" ]]; then RAW+=("-"); continue; fi
    if ! is_sparse "$OUT/$img"; then RAW+=("$OUT/$img"); continue; fi

    echo "==> $img is Android-sparse and has to be expanded before it can be written"
    simg2img="$(find_simg2img)" || {
        echo "  no simg2img to expand it with." >&2
        echo >&2
        echo "  This should not happen: device/khadas/edge/BoardConfig.mk sets" >&2
        echo "  TARGET_USERIMAGES_SPARSE_EXT_DISABLED := true so the build writes raw" >&2
        echo "  images. If $img is sparse, that setting is not reaching the build -" >&2
        echo "  check that place-device.sh has copied the current BoardConfig.mk into" >&2
        echo "  the tree, then rebuild." >&2
        echo >&2
        echo "  To expand it instead, build the tool and re-run this script:" >&2
        echo "    cd $TREE && source build/envsetup.sh && lunch edge1_tv-trunk_staging-userdebug && m simg2img" >&2
        exit 1; }
    mkdir -p "$TMP"
    echo "    $simg2img -> $TMP/$img"
    "$simg2img" "$OUT/$img" "$TMP/$img"
    RAW+=("$TMP/$img")
done

# Sizes are checked against the raw image, which is the one that gets written. The
# sparse file is a fraction of the size of what it expands to, so checking the
# file in $OUT would have passed an image that does not fit. Checked once: every
# partition with an image has a fixed size, the same on all three media.
for i in "${!NAMES[@]}"; do
    [[ "${RAW[$i]}" == "-" ]] && continue
    bytes=$(stat -c %s "${RAW[$i]}")
    if (( bytes > FIXED[i] * 1024 * 1024 )); then
        echo "${IMAGES[$i]} is $bytes bytes and does not fit ${NAMES[$i]} (${FIXED[$i]}MiB)" >&2
        exit 1
    fi
done

# ---------------------------------------------------------------------------
# Check the bootloader before writing it, in whichever form it came.
#
# ub_bytes is what has to fit between sector 64 and the first partition. For the
# single blob that is its whole length, pad included. For the pair it is the second
# piece's end, because the pad between them is not a file - the ID block sits at 64
# and the FIT at 16384, so the last byte written is at 16384*512 + size(itb).
# ---------------------------------------------------------------------------
ub_bytes=0
idb_valid() {
    # The ID block is RC4-scrambled, so a correct one is indistinguishable from
    # garbage in a hexdump - which is how a first hardware attempt got misread.
    # rk-idb-check.py decrypts it and checks the magic.
    local blob="$1" check
    check="$(dirname "${BASH_SOURCE[0]}")/rk-idb-check.py"
    [[ -x "$check" ]] && command -v python3 >/dev/null 2>&1 || return 0
    "$check" "$blob" 0 | sed 's/^/    /'
}
if [[ -n "$EXT_IDB" ]]; then
    echo "==> external bootloader, written as two pieces at sectors $UBOOT_SEEK_SECTORS and $UBOOT_ITB_SECTOR"
    echo "    idbloader: $EXT_IDB"
    echo "    u-boot.itb: $EXT_ITB"
    idb_valid "$EXT_IDB" || {
        echo "$EXT_IDB does not begin with a valid Rockchip ID block; the BootROM" >&2
        echo "would not recognise it." >&2
        exit 1; }
    itb_magic="$(od -An -tx1 -N4 -- "$EXT_ITB" 2>/dev/null | tr -d ' \n')"
    [[ "$itb_magic" == "d00dfeed" ]] || {
        echo "$EXT_ITB is not a FIT (first 4 bytes '${itb_magic:-nothing}', expected" >&2
        echo "d00dfeed). SPL reads u-boot.itb from sector $UBOOT_ITB_SECTOR and would find" >&2
        echo "nothing usable there." >&2
        exit 1; }
    idb_bytes=$(stat -c %s "$EXT_IDB")
    itb_bytes=$(stat -c %s "$EXT_ITB")
    printf '    u-boot.itb: FIT magic at offset 0, %s bytes at sector %d\n' \
           "$itb_bytes" "$UBOOT_ITB_SECTOR"
    # The idbloader must not run into the FIT, and the FIT must not run into the
    # first partition. Both are silent failures on the board.
    if (( UBOOT_SEEK_SECTORS * 512 + idb_bytes > UBOOT_ITB_SECTOR * 512 )); then
        echo "the idbloader is $idb_bytes bytes and would overlap u-boot.itb at sector" >&2
        echo "$UBOOT_ITB_SECTOR." >&2
        exit 1
    fi
    ub_bytes=$(( UBOOT_ITB_SECTOR * 512 + itb_bytes - UBOOT_SEEK_SECTORS * 512 ))
elif [[ -f "$UBOOT" ]]; then
    ub_bytes=$(stat -c %s "$UBOOT")
    idb_valid "$UBOOT" || {
        echo "u-boot-rockchip.bin does not begin with a valid Rockchip ID block." >&2
        echo "The BootROM would not recognise it. Rebuild with build-uboot.sh." >&2
        exit 1; }

    # And the second stage, which until now was only ever arithmetic.
    #
    # SPL reads u-boot.itb from a fixed raw sector - CONFIG_SYS_MMCSD_RAW_MODE_U_BOOT_SECTOR,
    # 0x4000 = 16384 on Rockchip. binman places the FIT at CONFIG_SPL_PAD_TO
    # (0x7f8000 = 16320 sectors) inside the blob, and the blob goes to sector 64, so
    # 64 + 16320 = 16384 and the two meet. build-uboot.sh checks that those numbers
    # agree; this checks that the FIT is actually THERE, by looking for the
    # 0xd00dfeed magic at that offset.
    #
    # Worth doing separately because the two can disagree in a way no arithmetic
    # catches: a blob whose FIT is missing or at a different offset still has a valid
    # ID block, still has the right size, and still passes every other check here -
    # and SPL then finds nothing at sector 16384. On a board whose eMMC carries
    # another u-boot.itb at that same sector, the search simply moves on to that one.
    FIT_OFF=$(( 0x7f8000 ))
    fit_magic="$(od -An -tx1 -N4 -j "$FIT_OFF" -- "$UBOOT" 2>/dev/null | tr -d ' \n')"
    if [[ "$fit_magic" == "d00dfeed" ]]; then
        printf '    u-boot.itb: FIT magic at 0x%x, so sector %d once written at %d\n' \
               "$FIT_OFF" "$(( UBOOT_SEEK_SECTORS + FIT_OFF / 512 ))" "$UBOOT_SEEK_SECTORS"
    else
        echo "no FIT at offset $FIT_OFF of u-boot-rockchip.bin (found '${fit_magic:-nothing}'," >&2
        echo "expected d00dfeed). SPL reads u-boot.itb from sector 16384 and would find" >&2
        echo "nothing there - and on this board the eMMC has another one at that sector," >&2
        echo "so the search would silently move on to it. Rebuild with build-uboot.sh." >&2
        exit 1
    fi
    # The bootloader has to fit between sector 64 and the first partition, or writing
    # the partitions would overwrite it.
    if (( UBOOT_SEEK_SECTORS * 512 + ub_bytes > FIRST_PART_MIB * 1024 * 1024 )); then
        echo "u-boot-rockchip.bin is ${ub_bytes} bytes and would run past the first" >&2
        echo "partition at ${FIRST_PART_MIB}MiB. Move the first partition later in" >&2
        echo "flash/partitions.tsv." >&2
        exit 1
    fi
fi

# ---------------------------------------------------------------------------
# Build one image.
# ---------------------------------------------------------------------------
build_target() {
    local target="$1"
    local img size_mib
    img="$(target_file "$target")"
    size_mib="$(target_size "$target")"

    local used_mib=$(( FIRST_PART_MIB + fixed_mib + GPT_TAIL_MIB ))
    if (( used_mib > size_mib )); then
        echo "$target: the layout needs ${used_mib}MiB but the requested size is ${size_mib}MiB" >&2
        echo "  raise it, or shrink super in flash/partitions.tsv" >&2
        return 1
    fi
    local rest_mib=$(( size_mib - used_mib ))
    if (( rest_index >= 0 )) && (( rest_mib < 512 )); then
        echo "$target: ${NAMES[$rest_index]} would be only ${rest_mib}MiB, which is too" >&2
        echo "  small for Android to format and use. Raise the size for this target." >&2
        return 1
    fi

    echo
    echo "=========================================================================="
    echo "  $target -> $(basename "$img")"
    echo "=========================================================================="
    echo "==> total:      ${size_mib}MiB"
    if target_wants_bootloader "$target"; then
        if [[ -n "$EXT_IDB" ]]; then
            echo "==> bootloader: EXTERNAL - $(basename "$EXT_IDB") + $(basename "$EXT_ITB")"
            echo "                this is not the U-Boot this tree builds"
        else
            echo "==> bootloader: ${ub_bytes} bytes at sector ${UBOOT_SEEK_SECTORS}"
        fi
    else
        echo "==> bootloader: none - the RK3399 BootROM cannot boot from PCIe, so"
        echo "                U-Boot stays on the eMMC or the card"
    fi

    rm -f "$img" "$img.gz"
    # Sparse: the file reads as size_mib but only the written extents take disk, so
    # userdata's gigabytes of zeros cost nothing here.
    truncate -s "${size_mib}M" "$img"

    echo "==> partition table"
    sgdisk --zap-all "$img" >/dev/null
    local start=$FIRST_PART_MIB n=1 i name size rest_start=-1
    for i in "${!NAMES[@]}"; do
        name="${NAMES[$i]}"; size="${FIXED[$i]}"
        if (( i == rest_index )); then
            size=$rest_mib
            rest_start=$start
            sgdisk --new="$n:${start}M:0" --change-name="$n:$name" "$img" >/dev/null
        else
            sgdisk --new="$n:${start}M:+${size}M" --change-name="$n:$name" "$img" >/dev/null
            start=$(( start + size ))
        fi
        printf '    %-12s %6sMiB  part %d\n' "$name" "$size" "$n"
        n=$(( n + 1 ))
    done
    # bootfs as "Microsoft basic data" (0700), not the default "Linux filesystem"
    # (8300): Windows gives a drive letter only to the former, and edge1-boot.log on
    # it is how a boot attempt is read back without a serial console. The legacy
    # BIOS-bootable attribute (bit 2) is what distro boot's "part list -bootable"
    # looks for; it falls back to partition 1 without it, but this way partition 1
    # is chosen, not defaulted to.
    sgdisk --typecode=1:0700 --attributes=1:set:2 "$img" >/dev/null

    if target_wants_bootloader "$target"; then
        if [[ -n "$EXT_IDB" ]]; then
            echo "==> bootloader at sectors $UBOOT_SEEK_SECTORS and $UBOOT_ITB_SECTOR (external pair)"
            dd if="$EXT_IDB" of="$img" bs=512 seek="$UBOOT_SEEK_SECTORS" \
               conv=notrunc,fsync status=none
            dd if="$EXT_ITB" of="$img" bs=512 seek="$UBOOT_ITB_SECTOR" \
               conv=notrunc,fsync status=none
        else
            echo "==> bootloader at sector $UBOOT_SEEK_SECTORS"
            dd if="$UBOOT" of="$img" bs=512 seek="$UBOOT_SEEK_SECTORS" \
               conv=notrunc,fsync status=none
        fi
    fi

    echo "==> partition contents"
    start=$FIRST_PART_MIB
    for i in "${!NAMES[@]}"; do
        name="${NAMES[$i]}"; size="${FIXED[$i]}"
        if [[ "${RAW[$i]}" != "-" ]]; then
            # seek in MiB blocks so the arithmetic matches the table exactly; notrunc
            # so each write lands inside the file rather than truncating it; sparse so
            # a raw 4.6GiB super.img whose free blocks are zeros does not turn a 7GiB
            # sparse file into 7GiB on disk. sparse is only safe because the file was
            # just created by truncate and every byte of it is already zero.
            local src="${RAW[$i]}"
            if [[ "$target" == install-* && "$name" == bootfs ]]; then
                src="$(installer_bootfs "$target" "$src")" || return 1
            fi
            local bytes; bytes=$(stat -c %s "$src")
            dd if="$src" of="$img" bs=1M seek="$start" \
               conv=notrunc,sparse,fsync status=none
            printf '    %-12s <- %-16s %s\n' "$name" "${IMAGES[$i]}" \
                   "$(numfmt --to=iec --suffix=B "$bytes" 2>/dev/null || echo "${bytes}B")"
        fi
        (( i == rest_index )) || start=$(( start + size ))
    done

    echo "==> verifying the table reads back"
    sgdisk --print "$img" | sed -n '/Number/,$p' | sed 's/^/    /'

    # userdata: only its head is in the file. The table gives it its full size,
    # but nothing is written into it - Android formats it on first boot - so the
    # file ends 64MiB into it instead of carrying 16GiB of zeros that Etcher would
    # spend a quarter of an hour writing. The 64MiB that remain are zeros on purpose:
    # they overwrite the superblocks of whatever f2fs the card held before (the
    # previous build's userdata starts at the same offset), which Android would
    # otherwise try to mount, with keys that no longer exist. What is cut off is
    # zeros and the secondary GPT; the kernel and U-Boot read the primary one, and
    # already did with a card bigger than the image. EDGE1_FULL_IMAGE=1 keeps it all.
    if (( rest_index >= 0 && rest_start >= 0 )) && [[ "${IMAGES[$rest_index]}" == "-" ]] \
       && [[ "${EDGE1_FULL_IMAGE:-0}" != "1" ]]; then
        truncate -s "$(( rest_start + 64 ))M" "$img"
        echo "==> ${NAMES[$rest_index]}: ${rest_mib}MiB in the table, the first 64MiB (zeros) in the file"
    fi

    if [[ "${EDGE1_NO_GZIP:-0}" != "1" ]]; then
        echo "==> compressing"
        if command -v pigz >/dev/null 2>&1; then
            pigz -1 -k -f "$img"
        else
            gzip -1 -k -f "$img"
        fi
    fi
    printf '    %s  (%s apparent, %s on disk)\n' "$(basename "$img")" \
        "$(du -h --apparent-size "$img" | cut -f1)" "$(du -h "$img" | cut -f1)"
    [[ -f "$img.gz" ]] && printf '    %s  (%s)\n' "$(basename "$img.gz")" \
        "$(du -h "$img.gz" | cut -f1)"
    return 0
}

for t in "${TARGETS[@]}"; do
    build_target "$t"
done

echo
echo "=========================================================================="
echo "  How to write each of these"
echo "=========================================================================="
cat <<'EOF'
  edge1-sdcard.img   Balena Etcher, straight onto the card, from the desktop.
                     Nothing has to be running on the board. The eMMC is not
                     touched, so pulling the card out puts the board back.

  edge1-install-emmc.img   The same card, set to install itself: boot it, wait,
  edge1-install-nvme.img   and it copies itself onto the eMMC (then powers off) or
                     the NVMe SSD (then reboots, the card staying in for the kernel).
                     No PC and no adb. edge1-install.log on the card says how it went.

  edge1-emmc.img     Not writable from a desktop on its own - the eMMC is not
  edge1-nvme.img     removable. Two ways in:

                     1. Boot the card, then from Android:
                          adb root
                          adb shell sh /vendor/bin/edge1-install-internal.sh emmc
                          adb shell sh /vendor/bin/edge1-install-internal.sh nvme
                        This does not use the image files at all. It copies the
                        running card partition by partition and sizes the target
                        to the real device, so userdata gets the whole SSD.

                     2. With a serial console, from the U-Boot prompt:
                          ums 0 mmc 0     the eMMC as a USB disk
                          ums 0 nvme 0    the SSD as a USB disk
                        then write the matching image with Etcher from the desktop.
EOF
