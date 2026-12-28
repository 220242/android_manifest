#!/vendor/bin/sh
#
# edge1-reset: the factory reset, done where recovery would do it.
#
#   edge1-reset.sh <0|1>      1: "reset=1" in edge1-options.txt (androidboot.edge1.reset)
#
# Settings > Reset writes "boot-recovery" and "--wipe_data" into the misc partition
# and reboots for recovery to act on it. No bootloader on this board's boot path
# reads misc - boot.scr starts Android whatever it says - so a reset used to be a
# plain reboot. init runs this on "fs", with /vendor there and /data not yet mounted
# (init.edge1.rc): it reads the request, clears it, and blanks the start of userdata.
# fs_mgr formats a "formattable" partition that starts out blank, moments later, the
# way it does on a card's first boot, and Android comes up as new.
#
# The second way in is for a box whose Android no longer gets to Settings: "reset=1"
# in the card's edge1-options.txt, on a PC. That line is commented out BEFORE
# anything is wiped, and nothing is wiped if it could not be: it would come back at
# every boot.
#
# "--prompt_and_wipe_data" (init's and RescueParty's, after a crash loop) asks a
# question recovery would put on the screen. There is nobody to ask here, so it is
# cleared and the data stays.
PATH=/vendor/bin:/system/bin
MISC=/dev/block/by-name/misc
DATA=/dev/block/by-name/userdata
MNT=/mnt/vendor/edge1-bootfs
OPTS=$MNT/edge1-options.txt
BLOCKS=/sys/class/block
WIPE_MIB=64     # as the images and the installer: past every f2fs superblock and checkpoint

log() { echo "edge1-reset: $*" > /dev/kmsg; }

# struct bootloader_message: command[32], status[32], recovery[768], ...
bcb() { dd if="$MISC" bs=1 skip="$1" count="$2" 2> /dev/null | tr '\000' '\n'; }

wipe=
case "$(bcb 0 32 | head -n 1)" in
    boot-recovery)
        # One option per line; whole lines, so "--prompt_and_wipe_data" is not one.
        if bcb 64 768 | grep -qx -e '--wipe_data'; then
            wipe="Settings"
        else
            log "misc asked for recovery, not for a wipe; there is none on this board. Cleared"
        fi
        # Before the wipe, so a power cut in the middle leaves a blank /data that
        # gets formatted, not a request that repeats.
        dd if=/dev/zero of="$MISC" bs=2048 count=1 conv=notrunc 2> /dev/null \
            || log "could not clear misc"
        sync
        ;;
esac

# The EDGE1BOOT with the line in it: the card's, then the eMMC's - the order U-Boot
# looks for them in - then whatever Android runs from.
if [ "$1" = 1 ]; then
    mkdir -p "$MNT"
    found=
    for c in fe320000 fe330000 any; do
        for b in "$BLOCKS"/*; do
            [ -z "$found" ] || break
            grep -q '^PARTNAME=bootfs$' "$b/uevent" 2> /dev/null || continue
            case "$c:$(readlink -f "$b")" in any:*|*:*/"$c".*) ;; *) continue ;; esac
            mount -t vfat -o rw,noatime "/dev/block/${b##*/}" "$MNT" 2> /dev/null || continue
            if grep -q '^reset=1' "$OPTS" 2> /dev/null; then
                sed -i 's/^reset=/#reset=/' "$OPTS"
                sync
                if grep -q '^reset=1' "$OPTS"; then
                    log "could not comment reset=1 out on ${b##*/}; nothing wiped"
                else
                    wipe="edge1-options.txt"
                fi
                found=1
            fi
            umount "$MNT"
        done
    done
    [ -n "$found" ] || log "reset=1 was asked for, but no EDGE1BOOT has the line; nothing wiped"
fi

[ -n "$wipe" ] || exit 0
log "factory reset ($wipe): blanking userdata, Android formats it next"
dd if=/dev/zero of="$DATA" bs=1048576 count=$WIPE_MIB conv=notrunc 2> /dev/null \
    || { log "could not write userdata"; exit 1; }
sync
log "userdata blanked"
