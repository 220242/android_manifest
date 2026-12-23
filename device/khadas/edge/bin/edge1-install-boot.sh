#!/vendor/bin/sh
#
# Khadas Edge1 - the installer card: copy the system this card has just booted onto
# the eMMC or the M.2 NVMe, without a PC and without adb.
#
#   edge1-install-boot.sh <emmc|nvme|emmc-update|nvme-update>
#
# Started by init.edge1.rc once the boot has completed, when boot.scr saw
# "install=emmc" or "install=nvme" in the card's edge1-options.txt and passed it as
# androidboot.edge1.install. build-images.sh makes cards with the line already in
# (edge1-install-emmc.img, edge1-install-nvme.img); on any other card it can be
# typed into the file on a PC. The copy itself is edge1-install-internal.sh's - the
# same as "adb shell sh /vendor/bin/edge1-install-internal.sh emmc" - this script
# is what runs it unattended:
#
# "-update" puts this card's system over the one already on that disk and keeps its
# apps and settings (edge1-install-internal.sh --update).
#
#   1. a minute's warning on the screen: everything on the target disk goes;
#   2. the line in the card's edge1-options.txt is commented out BEFORE anything is
#      written, so a failed or interrupted install is not repeated on every boot;
#   3. the installer runs, its output into edge1-install.log on the card;
#   4. eMMC: the board powers off - take the card out and switch it on, and the
#      eMMC's U-Boot boots the copy. NVMe: "system=nvme" goes into the card's file
#      and the board reboots: no U-Boot on this board can read an NVMe, so the
#      kernel keeps coming from the card and boot.scr points Android at the SSD.
#
# A failure leaves the system running from the card, says so on the screen and in
# edge1-install.log. Nothing on the card is touched apart from that file and the log.

REQ="${1:-none}"
T="${REQ%-update}"
UPDATE=
[ "$REQ" = "$T" ] || UPDATE=--update
MNT=/mnt/vendor/edge1-bootfs
DEV=/dev/block/by-name/bootfs
OPTS=$MNT/edge1-options.txt
LOG=$MNT/edge1-install.log
OUT=/data/local/tmp/edge1-install.out
WAIT_S=60

case "$T" in
    emmc) NAME="eMMC" ;;
    nvme) NAME="NVMe SSD" ;;
    *) exit 0 ;;
esac

WHAT="установка на"
WARN="всё содержимое $NAME будет стёрто, и на него установится эта система с карты"
if [ -n "$UPDATE" ]; then
    WHAT="обновление"
    WARN="система на $NAME обновится до версии с этой карты. Приложения и настройки останутся"
fi

kmsg() { echo "edge1-install: $*" > /dev/kmsg; }
log() {
    kmsg "$*"
    [ -w "$MNT" ] && echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}
# The screen. Android TV has no status bar, but the notification is in the
# launcher's notification panel and stays there; best effort either way.
notify() {
    cmd notification post -S bigtext -t "Edge1: $WHAT $NAME" edge1_install "$1" \
        > /dev/null 2>&1
}

# Edge1 Tools' screen (InstallActivity), which shows this property and has the button
# that calls it off. Best effort too: without it the installer works as before.
state() { setprop sys.edge1.install "$1:$REQ"; }
cancelled() { [ "$(getprop sys.edge1.install_cancel)" = 1 ]; }
setprop sys.edge1.install_cancel 0
state "wait:$WAIT_S"
am start -n org.edge1.tools/.InstallActivity > /dev/null 2>&1

# The card's FAT: edge1-bootwatch mounts it on a userdebug build, and is stopped
# first - it streams logcat into it, and the partition is about to be copied byte
# for byte. A FAT copied in the middle of a write is a FAT with a broken file.
setprop ctl.stop edge1_bootwatch
sleep 2
if ! grep -q " $MNT " /proc/mounts; then
    mkdir -p "$MNT"
    mount -t vfat -o rw,noatime "$DEV" "$MNT" || kmsg "cannot mount $DEV"
fi
mount -o remount,rw "$MNT" 2> /dev/null
# The bootwatch may have been stopped before it could note that this boot completed
# (edge1-try.txt, flash/boot.cmd), and the file is about to be copied.
[ "$(getprop ro.boot.edge1.safe)" = 1 ] || [ ! -f "$MNT/edge1-try.txt" ] \
    || echo edge1_try=0 > "$MNT/edge1-try.txt"

log "install to $T requested (androidboot.edge1.install=$REQ)"

# 1. The warning.
i=$WAIT_S
while [ "$i" -gt 0 ] && ! cancelled; do
    [ $((i % 10)) != 0 ] || notify "Через $i с $WARN. Отменить: кнопка на экране, или выключите питание и на ПК закомментируйте строку install= в edge1-options.txt на карте."
    state "wait:$i"
    sleep 1
    i=$((i - 1))
done

# 2. Not again on the next boot, whatever happens below.
if [ -f "$OPTS" ]; then
    sed -i 's/^install=/#install=/' "$OPTS" && log "install= commented out in edge1-options.txt"
fi
sync
if cancelled; then
    log "called off on the screen; nothing written"
    setprop sys.edge1.install cancelled
    setprop ctl.start edge1_bootwatch
    exit 0
fi
state "copy:"
mount -o remount,ro "$MNT" 2> /dev/null || log "could not remount $MNT read-only; copying anyway"

# 3. The copy. Its output goes to /data first: the card's FAT is read-only now,
# and is itself one of the partitions being copied.
notify "Идёт $WHAT $NAME. Не выключайте плату: копирование занимает несколько минут."
kmsg "running edge1-install-internal.sh $T --yes $UPDATE"
# shellcheck disable=SC2086  # empty or one word
sh /vendor/bin/edge1-install-internal.sh "$T" --yes $UPDATE > "$OUT" 2>&1
rc=$?

mount -o remount,rw "$MNT" 2> /dev/null
cat "$OUT" >> "$LOG" 2> /dev/null
log "edge1-install-internal.sh $T exited $rc"

if [ "$rc" != 0 ]; then
    setprop sys.edge1.install "failed:$rc"
    why="$(grep '^error:' "$OUT" | tail -1)"
    notify "Не удалось ($WHAT $NAME): ${why:-код $rc}. Система работает с карты; подробности в edge1-install.log на карте."
    sync
    exit 1
fi

# 4.
state "done:"
if [ "$T" = nvme ]; then
    # The line keeps the file's CRLF if Notepad gave it one.
    cr=""
    grep -q "$(printf '\r')\$" "$OPTS" && cr="$(printf '\r')"
    sed -i 's/^system=/#system=/' "$OPTS"
    printf '\n# Android на NVMe (установлено с этой карты). Закомментируйте, чтобы снова%s\n# грузить систему с карты.%s\nsystem=nvme%s\n' \
        "$cr" "$cr" "$cr" >> "$OPTS"
    log "system=nvme added to edge1-options.txt; rebooting"
    sync
    notify "Готово: $WHAT $NAME. Перезагрузка: ядро грузится с этой карты, система - с SSD. Карту не вынимайте."
    sleep 15
    setprop sys.powerctl reboot
else
    log "done; powering off"
    sync
    notify "Готово: $WHAT eMMC. Плата сейчас выключится: выньте карту и включите её снова."
    sleep 15
    setprop sys.powerctl shutdown
fi
