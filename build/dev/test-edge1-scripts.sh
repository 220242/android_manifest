#!/usr/bin/env bash
#
# Runs the board's shell scripts off the board, against a disk image and a folder in
# place of the hardware:
#
#   edge1-install-internal.sh   onto an "eMMC" full of another system's data: the
#                               partition table, the copies, and that misc, metadata
#                               and the start of userdata come out blank (Android
#                               formats only a blank partition)
#   edge1-ctl.sh                a request made while another one runs is not lost
#   edge1-bootwatch.sh          find_bootfs: with Android on the SSD, the EDGE1BOOT
#                               that booted it is used
#
#   usage: build/dev/test-edge1-scripts.sh
#
# With mksh, the shell Android has, if it is installed; else dash. The installer part
# needs sgdisk (apt install gdisk). Paths are replaced in a copy of each script;
# commands that need the board (getprop, mount) are stand-ins.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly HERE
readonly BIN="$HERE/device/khadas/edge/bin"
SHELL_UT="$(command -v mksh || command -v dash || command -v sh)"
W="$(mktemp -d)"
trap 'rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$W/bin"

# --- the installer -----------------------------------------------------------
if command -v sgdisk > /dev/null; then
    mkdir -p "$W/src" "$W/sys/mmcblk1/mmcblk1p7" "$W/sys/mmcblk2"
    # A small layout with the real one's shape: names, order, "-" and "rest".
    awk -F'\t' -v OFS='\t' '/^#/ || NF < 3 { next }
        { if ($1 == "bootfs") $2 = 8; if ($1 == "super") $2 = 12
          if ($1 == "boot" || $1 == "recovery") $2 = 6; print }' \
        "$HERE/device/khadas/edge/flash/partitions.tsv" > "$W/layout.tsv"
    while IFS=$'\t' read -r name size image; do
        [[ "$image" == - ]] || head -c "$((size * 1048576))" /dev/urandom > "$W/src/$name"
    done < "$W/layout.tsv"
    # The target: 700 MiB, 0x5a in every byte the installer has to deal with, with a
    # GPT whose header is damaged.
    head -c 160M /dev/zero | tr '\0' 'Z' > "$W/mmcblk2"
    truncate -s 700M "$W/mmcblk2"
    printf 'EFI PART' | dd of="$W/mmcblk2" bs=1 seek=512 conv=notrunc 2> /dev/null
    echo $((700 * 2048)) > "$W/sys/mmcblk2/size"
    # shellcheck disable=SC2016
    sed -e "s|^LAYOUT=.*|LAYOUT=$W/layout.tsv|" \
        -e "s|^    DEV=\"\$(find_emmc)\".*|    DEV=$W/mmcblk2; : \"|" \
        -e 's/\[ -b "\$DEV" \]/[ -f "$DEV" ]/' \
        -e 's/\[ "\$(id -u)" = "0" \]/true/' \
        -e "s|/dev/block/by-name/super 2|$W/src/super 2|" \
        -e "s|^SRC_DISK=.*|SRC_DISK=$W/src/bootfs|" \
        -e "s|src=\"/dev/block/by-name/|src=\"$W/src/|" \
        -e "s|/sys/class/block/|$W/sys/|g" \
        "$BIN/edge1-install-internal.sh" > "$W/install.sh"
    "$SHELL_UT" "$W/install.sh" emmc --yes > "$W/install.out" 2>&1 \
        || { cat "$W/install.out" >&2; fail "the installer exited non-zero"; }
    sgdisk --verify "$W/mmcblk2" | grep -q 'No problems found' || fail "the GPT does not verify"
    start=16
    n=0
    while IFS=$'\t' read -r name size image; do
        n=$((n + 1))
        got="$(sgdisk -i "$n" "$W/mmcblk2")"
        grep -q "Partition name: '$name'" <<< "$got" || fail "partition $n is not $name"
        grep -q "First sector: $((start * 2048)) " <<< "$got" || fail "$name is not at ${start}MiB"
        if [[ "$image" != - ]]; then
            cmp -s "$W/src/$name" <(dd if="$W/mmcblk2" bs=1M skip=$start count="$size" 2> /dev/null) \
                || fail "$name was not copied whole"
        else
            wipe=64; [[ "$size" == rest ]] || wipe=$size
            cmp -s <(head -c "${wipe}M" /dev/zero) \
                <(dd if="$W/mmcblk2" bs=1M skip=$start count="$wipe" 2> /dev/null) \
                || fail "$name still holds old data; Android would not format it"
        fi
        [[ "$size" == rest ]] || start=$((start + size))
    done < "$W/layout.tsv"
    # The bootloader in front was not this card's to replace.
    cmp -s <(head -c $((16 * 1048576 - 65536)) /dev/zero | tr '\0' 'Z') \
        <(tail -c +65537 "$W/mmcblk2" | head -c $((16 * 1048576 - 65536))) \
        || fail "the installer touched the bootloader area"
    echo "installer: table, copies and blank partitions right, bootloader untouched"

    # --- the installer's --update: a new system, the old data -------------------
    udata=$start
    for off in $((start - 1)) $((udata)) $((udata + 90)); do   # super's end is copied over
        printf 'MY DATA' | dd of="$W/mmcblk2" bs=1M seek="$off" conv=notrunc 2> /dev/null
    done
    misc=$((16 + $(awk -F'\t' '$1 == "bootfs" { print $2 }' "$W/layout.tsv")))
    printf 'MISC' | dd of="$W/mmcblk2" bs=1M seek=$misc conv=notrunc 2> /dev/null
    while IFS=$'\t' read -r name size image; do
        [[ "$image" == - ]] || head -c "$((size * 1048576))" /dev/urandom > "$W/src/$name"
    done < "$W/layout.tsv"
    before="$(sgdisk --print "$W/mmcblk2" | md5sum)"
    "$SHELL_UT" "$W/install.sh" emmc --yes --update > "$W/install.out" 2>&1 \
        || { cat "$W/install.out" >&2; fail "the update exited non-zero"; }
    [[ "$(sgdisk --print "$W/mmcblk2" | md5sum)" == "$before" ]] || fail "the update changed the table"
    start=16
    while IFS=$'\t' read -r name size image; do
        [[ "$image" == - ]] || cmp -s "$W/src/$name" \
            <(dd if="$W/mmcblk2" bs=1M skip=$start count="$size" 2> /dev/null) || fail "update: $name was not copied"
        [[ "$size" == rest ]] || start=$((start + size))
    done < "$W/layout.tsv"
    at() { dd if="$W/mmcblk2" bs=1M skip="$1" count=1 2> /dev/null | head -c "$2" | tr -d '\0'; }
    [[ "$(at "$udata" 7)$(at $((udata + 90)) 7)$(at "$misc" 4)" == "MY DATAMY DATAMISC" ]] \
        || fail "the update touched userdata or misc"
    # And refuses a disk with another layout, before writing anything.
    sgdisk --change-name=7:other "$W/mmcblk2" > /dev/null
    sum="$(md5sum < "$W/mmcblk2")"
    if "$SHELL_UT" "$W/install.sh" emmc --yes --update > "$W/install.out" 2>&1; then
        fail "the update went over a foreign layout"
    fi
    grep -q '^error: .*partition 7 is not super' "$W/install.out" || fail "no reason given: $(tail -1 "$W/install.out")"
    [[ "$(md5sum < "$W/mmcblk2")" == "$sum" ]] || fail "the refused update wrote to the disk"
    echo "installer --update: system replaced, userdata and misc kept; a foreign layout refused"
    rm -f "$W/mmcblk2"
else
    echo "installer: skipped, no sgdisk"
fi

# --- edge1-ctl: requests during a request --------------------------------------
mkdir -p "$W/mnt" "$W/cpu/policy0" "$W/cpu/policy4" "$W/gpu"
printf 'logs=1\r\n# === A\r\ncpu_big_max_mhz=1800\r\ncpu_little_max_mhz=1416\r\ngpu_max_mhz=800\r\n' \
    > "$W/mnt/edge1-options.txt"
cat > "$W/bin/getprop" <<STUB
#!/bin/sh
cat "$W/prop-\$1" 2> /dev/null
STUB
# mount stands in for the slow part: during the first request the app makes another.
cat > "$W/bin/mount" <<STUB
#!/bin/sh
[ -e "$W/prop-vendor.edge1.ctl.next" ] && mv "$W/prop-vendor.edge1.ctl.next" "$W/prop-vendor.edge1.ctl"
exit 0
STUB
chmod +x "$W/bin/"*
sed -e "s|^MNT=.*|MNT=$W/mnt|" -e "s|^CPU=.*|CPU=$W/cpu|" -e "s|^GPU=.*|GPU=$W/gpu|" \
    -e "s|> /dev/kmsg|>> $W/kmsg|" "$BIN/edge1-ctl.sh" > "$W/ctl.sh"
echo 1:perf:1416:1200:600 > "$W/prop-vendor.edge1.ctl"
echo 2:logs-off > "$W/prop-vendor.edge1.ctl.next"
PATH="$W/bin:$PATH" "$SHELL_UT" "$W/ctl.sh" request 1:perf:1416:1200:600 || fail "edge1-ctl failed"
[[ "$(cat "$W/cpu/policy4/scaling_max_freq")" == 1416000 ]] || fail "the first request was not applied"
grep -q '^logs=0' "$W/mnt/edge1-options.txt" || fail "the request made during the first one was lost"
grep -q '^cpu_big_max_mhz=1416' "$W/mnt/edge1-options.txt" || fail "the mode is not in the options file"
[[ "$(grep -c 'logs-off:' "$W/kmsg")" == 1 ]] || fail "the second request ran more than once"
echo "edge1-ctl: a request made during another one is carried out, once"

# --- edge1-ctl: the card installs itself at the next boot ----------------------
cat > "$W/bin/setprop" <<STUB
#!/bin/sh
printf '%s\n' "\$2" > "$W/prop-\$1"
STUB
chmod +x "$W/bin/setprop"
printf 'logs=1\r\ninstall=nvme\r\n#install=emmc-update\r\nlast=1' > "$W/mnt/edge1-options.txt"
echo 9:install-emmc-update > "$W/prop-vendor.edge1.ctl"
PATH="$W/bin:$PATH" "$SHELL_UT" "$W/ctl.sh" request 9:install-emmc-update || fail "install request failed"
[[ "$(cat "$W/prop-vendor.edge1.ctl_result")" == ok ]] || fail "install request: no ok"
[[ "$(tr -d '\r' < "$W/mnt/edge1-options.txt")" == $'logs=1\n#install=nvme\n#install=emmc-update\nlast=1\ninstall=emmc-update' ]] \
    || fail "install request: $(cat "$W/mnt/edge1-options.txt")"
mv "$W/mnt/edge1-options.txt" "$W/options.away"
PATH="$W/bin:$PATH" "$SHELL_UT" "$W/ctl.sh" request 10:install-emmc
[[ "$(cat "$W/prop-vendor.edge1.ctl_result")" == no-card ]] || fail "install request without a card said ok"
mv "$W/options.away" "$W/mnt/edge1-options.txt"
echo "edge1-ctl: install= is written once, and refused without a card"

# --- bootwatch: which EDGE1BOOT ------------------------------------------------
mkdir -p "$W/block" "$W/fat"
card="$W/plat/fe320000.mmc/mmc_host/mmc1/mmc1:0001/block/mmcblk1/mmcblk1p1"
emmc="$W/plat/fe330000.mmc/mmc_host/mmc0/mmc0:0001/block/mmcblk2/mmcblk2p1"
mkdir -p "$card" "$emmc" "$W/fat/mmcblk1p1" "$W/fat/mmcblk2p1"
echo PARTNAME=bootfs | tee "$card/uevent" > "$emmc/uevent"
touch "$W/block/nvme0n1p1" "$W/block/mmcblk1p7"
cat > "$W/bin/mount" <<STUB
#!/bin/sh
for a in "\$@"; do case "\$a" in $W/block/*) d=\${a##*/} ;; esac; done
cp "$W/fat/\$d/edge1-options.txt" "$W/mnt/edge1-options.txt"
STUB
printf '#!/bin/sh\nrm -f "%s"\n' "$W/mnt/edge1-options.txt" > "$W/bin/umount"
chmod +x "$W/bin/"*
{
    echo "MNT=$W/mnt; OPTS=\$MNT/edge1-options.txt; DEV=\$1; log() { :; }"
    sed -n '/^find_bootfs() {/,/^}/p' "$BIN/edge1-bootwatch.sh" \
        | sed -e "s|/sys/devices/platform|$W/plat|" -e "s|/dev/block/|$W/block/|"
    # shellcheck disable=SC2016
    echo 'find_bootfs; echo "${DEV##*/}"'
} > "$W/find.sh"
found() { PATH="$W/bin:$PATH" "$SHELL_UT" "$W/find.sh" "$W/block/$1"; }
echo 'system=nvme' > "$W/fat/mmcblk1p1/edge1-options.txt"
echo '#system=nvme' > "$W/fat/mmcblk2p1/edge1-options.txt"
[[ "$(found nvme0n1p1)" == mmcblk1p1 ]] || fail "Android on the SSD: the card's EDGE1BOOT was not used"
[[ "$(found mmcblk1p7)" == mmcblk1p7 ]] || fail "Android on the card: EDGE1BOOT was moved"
echo '#system=nvme' > "$W/fat/mmcblk1p1/edge1-options.txt"
echo 'system=nvme' > "$W/fat/mmcblk2p1/edge1-options.txt"
[[ "$(found nvme0n1p1)" == mmcblk2p1 ]] || fail "booted by the eMMC: its EDGE1BOOT was not used"
echo '#system=nvme' > "$W/fat/mmcblk2p1/edge1-options.txt"
[[ "$(found nvme0n1p1)" == nvme0n1p1 ]] || fail "no file asks for the SSD: its own EDGE1BOOT is the fallback"
echo "bootwatch: EDGE1BOOT is the one that booted the SSD's Android"

# --- the factory reset ---------------------------------------------------------
mkdir -p "$W/r/by-name" "$W/r/mnt" "$W/r/block" "$W/r/plat/fe320000.mmc/mmcblk1p1" "$W/r/plat/fe330000.mmc/mmcblk2p1"
for b in fe320000.mmc/mmcblk1p1 fe330000.mmc/mmcblk2p1; do
    echo PARTNAME=bootfs > "$W/r/plat/$b/uevent"
    ln -s "$W/r/plat/$b" "$W/r/block/${b##*/}"
    mkdir -p "$W/r/fat/${b##*/}"
done
# mount: the partition's folder is copied in, umount copies it back.
cat > "$W/bin/mount" <<STUB
#!/bin/sh
for a in "\$@"; do case "\$a" in /dev/block/*) d=\${a##*/} ;; esac; done
echo "\$d" > "$W/r/mounted"; cp "$W/r/fat/\$d/"* "$W/r/mnt/" 2> /dev/null; exit 0
STUB
cat > "$W/bin/umount" <<STUB
#!/bin/sh
cp "$W/r/mnt/"* "$W/r/fat/\$(cat "$W/r/mounted")/" 2> /dev/null; rm -f "$W/r/mnt/"*
STUB
chmod +x "$W/bin/"*
sed -e "s|^PATH=.*|PATH=$W/bin:$PATH|" -e "s|/dev/block/by-name|$W/r/by-name|" -e "s|^MNT=.*|MNT=$W/r/mnt|" \
    -e "s|^BLOCKS=.*|BLOCKS=$W/r/block|" -e "s|> /dev/kmsg|>> $W/r/kmsg|" "$BIN/edge1-reset.sh" > "$W/reset.sh"
fresh() {   # $1: the BCB's command, $2: recovery's options
    head -c 70M /dev/zero | tr '\0' 'D' > "$W/r/by-name/userdata"
    head -c 4M /dev/zero > "$W/r/by-name/misc"
    printf '%s' "$1" | dd of="$W/r/by-name/misc" conv=notrunc 2> /dev/null
    printf "$2" | dd of="$W/r/by-name/misc" bs=1 seek=64 conv=notrunc 2> /dev/null
}
wiped() { cmp -s <(head -c 64M /dev/zero) <(head -c 64M "$W/r/by-name/userdata") \
    && [[ "$(tail -c 6M "$W/r/by-name/userdata" | tr -d D | wc -c)" == 0 ]]; }
kept() { [[ "$(tr -d D < "$W/r/by-name/userdata" | wc -c)" == 0 ]]; }
nobcb() { [[ "$(tr -d '\0' < "$W/r/by-name/misc" | wc -c)" == 0 ]]; }
reset() { "$SHELL_UT" "$W/reset.sh" "$1" || fail "edge1-reset exited non-zero"; }
fresh "" ""; reset 0; kept || fail "reset: a normal boot lost its data"
fresh boot-recovery 'recovery\n--wipe_data\n--reason=MasterClear\n--locale=ru-RU\n'
reset 0; wiped || fail "reset: Settings' wipe did nothing"; nobcb || fail "reset: the request is still in misc"
fresh boot-recovery 'recovery\n--prompt_and_wipe_data\n--reason=x\n'
reset 0; kept || fail "reset: a prompt wiped the data"; nobcb || fail "reset: the prompt is still in misc"
fresh "" ""; printf 'logs=1\r\nreset=1\r\n' > "$W/r/fat/mmcblk2p1/edge1-options.txt"
printf '#reset=1\n' > "$W/r/fat/mmcblk1p1/edge1-options.txt"
reset 1; wiped || fail "reset=1 did nothing"
grep -q '^#reset=1' "$W/r/fat/mmcblk2p1/edge1-options.txt" || fail "reset=1 would repeat"
fresh "" ""; reset 1; kept || fail "reset=1 with no such line wiped the data"
echo "reset: Settings' request and reset=1 each wipe once, nothing else does"
