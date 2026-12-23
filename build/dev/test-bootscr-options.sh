#!/usr/bin/env bash
#
# Runs flash/boot.cmd in a U-Boot sandbox, boot after boot, and checks what it
# decides from edge1-options.txt and edge1-try.txt: the clean screen, SELinux's mode,
# the safe boot after two that did not complete, the installer's and the reset's
# requests.
#
#   usage: build/dev/test-bootscr-options.sh <sandbox-build-dir>
#
# The sandbox is the one test-bootscr-uboot2022.sh builds (<workdir>/sb): the board's
# hush, without the commands its config lacks. This test needs no card image - the
# kernel, ramdisk and dtb are stand-ins, and the script is stopped by the missing
# booti, which is ARM's. "host 1" stands in for "mmc 1". Needs mtools, dosfstools,
# device-tree-compiler (or the sandbox's own dtc).
set -euo pipefail
SB="$(cd "${1:?usage: $0 <sandbox-build-dir>}" && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$W/out" >&2; exit 1; }
DTC="$(command -v dtc || echo "$SB/scripts/dtc/dtc")"

script() {  # $1: @GUARD@
    sed -e 's/@CMDLINE@/console=ttyS2/' -e "s/@GUARD@/$1/g" -e 's/@PSTORE_[A-Z]*@//g' \
        -e 's/"${devtype}" = "mmc"/"${devtype}" = "host"/' \
        "$HERE/device/khadas/edge/flash/boot.cmd" > "$W/boot.cmd"
    "$SB/tools/mkimage" -A sandbox -O linux -T script -C none -d "$W/boot.cmd" "$W/boot.scr" > /dev/null
}
echo '/dts-v1/; / { pcie@f8000000 { status = "disabled"; }; syscon@ff770000 { pcie-phy { status = "disabled"; }; }; };' \
    | "$DTC" -q -O dtb -p 4096 -o "$W/edge1.dtb" -
echo kernel > "$W/Image"; echo ramdisk > "$W/ramdisk.img"
mkfs.vfat -C "$W/fat" 8192 > /dev/null
mcopy -i "$W/fat" "$W/Image" "$W/ramdisk.img" "$W/edge1.dtb" ::
printf 'edge1_try=0\n' > "$W/try"
printf 'setenv devtype host; setenv devnum 1; setenv distro_bootpart 0; load hostfs - 0x1000000 %s; source 0x1000000\n' \
    "$W/boot.scr" > "$W/driver"

options() { printf "$1" > "$W/opts"; mcopy -o -i "$W/fat" "$W/opts" ::edge1-options.txt; }
try() { [ -z "${1:-}" ] || { echo "edge1_try=$1" > "$W/try"; mcopy -o -i "$W/fat" "$W/try" ::edge1-try.txt; }
        mtype -i "$W/fat" ::edge1-try.txt | tr -d '\0\n'; }
boot() {
    ( cd "$SB" && timeout 60 ./u-boot -c "host bind 1 $W/fat; $(cat "$W/driver"); printenv" ) \
        2>&1 | tr -d '\r' > "$W/out"
}
has() { grep -a '^bootargs=' "$W/out" | grep -qF -- "$1" || fail "$2: bootargs lack $1"; }
hasnt() { ! grep -a '^bootargs=' "$W/out" | grep -qF -- "$1" || fail "$2: bootargs have $1"; }
quiet() { has 'fbcon=logo-pos:center,logo-count:1 vt.global_cursor_default=0' "$1"; hasnt console=tty0 "$1"; }

script 1
options 'logs=1\r\n#reset=1\r\n'; try 0 > /dev/null
boot; quiet "first boot"; hasnt selinux=permissive "first boot"
has androidboot.edge1.reset=0 "first boot"; has androidboot.edge1.install=none "first boot"
[[ "$(try)" == edge1_try=1 ]] || fail "first boot: count is $(try)"
boot; hasnt selinux=permissive "second boot"; [[ "$(try)" == edge1_try=2 ]] || fail "second boot: $(try)"
boot; has androidboot.selinux=permissive "third boot"; has console=tty0 "third boot"
has androidboot.edge1.safe=1 "third boot"; [[ "$(try)" == edge1_try=2 ]] || fail "third boot: $(try)"
boot; has androidboot.edge1.safe=1 "fourth boot"
mdel -i "$W/fat" ::edge1-try.txt
boot; quiet "file deleted"; has androidboot.edge1.safe=0 "file deleted"
echo "two unfinished boots, then safe ones until the count is deleted"

try 0 > /dev/null; options 'selinux=permissive\nbootlog=1\nreset=1\ninstall=emmc-update\n'
boot; has androidboot.selinux=permissive "options"; has console=tty0 "options"
has androidboot.edge1.reset=1 "options"; has androidboot.edge1.install=emmc-update "options"
try 2 > /dev/null; options 'selinux=enforcing\nbootlog=0\ninstall=nvme-update\n'
boot; quiet "forced"; hasnt selinux=permissive "forced"; has androidboot.edge1.install=nvme-update "forced"
grep -aq '^edge1_pcie=on' "$W/out" || fail "nvme-update: the M.2 slot is off"
mtype -i "$W/fat" ::edge1-boot.log > "$W/log"
grep -aq '^edge1_set=.* pcie=on .*install=nvme-update .*selinux=enforcing' "$W/log" \
    && [[ "$(stat -c %s "$W/log")" -lt 2000 ]] || fail "edge1-boot.log is not the record it should be"
echo "selinux=, bootlog=, reset= and install=*-update are passed on"

try 0 > /dev/null; options 'logs=0\n'
boot; boot; boot; quiet "logs=0"; hasnt selinux=permissive "logs=0"
[[ "$(try)" == edge1_try=0 ]] || fail "logs=0 wrote the count"
script 0; options 'logs=1\n'
boot; boot; boot; quiet "user build"; [[ "$(try)" == edge1_try=0 ]] || fail "a user build counts"
echo "logs=0 and a user build: no count, nothing written"
