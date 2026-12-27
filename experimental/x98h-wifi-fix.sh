#!/bin/bash
# Offline Wi-Fi DT overlay for the X98H Pro dump and Armbian 6.12.11 provided.
# PG18 WLAN enable: active-low MMC reset; PG10: 32 kHz clock.
# VMMC 3.3 V (DLDO1), VQMMC and PG bank 1.8 V (ALDO1), from Android DT.
# The original DTB, kernel, and Android partitions are never written.
set -euo pipefail

boot=/boot
envfile="$boot/armbianEnv.txt"
backup="$boot/armbianEnv.txt.x98h-original"
name=x98hpro-wifi
overlay="$boot/overlay-user/$name.dtbo"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ "$EUID" -eq 0 ] || die 'Run with sudo bash.'
[ -f "$envfile" ] || die 'Cannot find /boot/armbianEnv.txt.'
[ "$(findmnt -n -o SOURCE /)" = /dev/mmcblk1p1 ] || die 'Expected the supplied microSD root /dev/mmcblk1p1.'
[ "$(findmnt -n -o SOURCE -T "$boot")" = /dev/mmcblk1p1 ] || die 'Expected /boot on the microSD.'

tmp=$(mktemp -d "$boot/.x98h-wifi.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Replace just the user_overlays entry, retaining other settings and their overlays.
set_activation() {
    local action=$1
    awk -v name="$name" -v action="$action" '
        /^user_overlays=/ {
            if (seen++) exit 2
            count=split(substr($0,index($0,"=")+1), items, /[[:space:]]+/)
            out=""
            for(i=1;i<=count;i++) if(items[i]!="" && items[i]!=name)
                out=out (out=="" ? "" : " ") items[i]
            if(action=="add") out=out (out=="" ? "" : " ") name
            if(out!="") print "user_overlays=" out
            next
        }
        {print}
        END{if(!seen && action=="add") print "user_overlays=" name}
    ' "$envfile" > "$tmp/env"
    chmod --reference="$envfile" "$tmp/env"
    chown --reference="$envfile" "$tmp/env"
    mv "$tmp/env" "$envfile"
}

case "${1:-install}" in
    rollback)
        set_activation remove
        sync
        echo 'Overlay disabled. Reboot to restore the original Wi-Fi setup.'
        exit 0
        ;;
    install) ;;
    *) die 'Usage: sudo bash x98h-wifi-fix.sh [install|rollback]' ;;
esac

[ "$(uname -r)" = 6.12.11-edge-sunxi64 ] || die 'Unexpected kernel; this patch was prepared for 6.12.11-edge-sunxi64.'
[ "$(tr -d '\000' < /proc/device-tree/model)" = X98H ] || die 'Unexpected board model.'
grep -aFq user_overlays "$boot/boot.scr" || die 'This boot script does not advertise user_overlays.'
base_name=$(sed -n 's/^fdtfile=//p' "$envfile" | tail -n 1)
base_name=${base_name:-allwinner/sun50i-h618-x98h.dtb}
base="$boot/dtb/$base_name"
[ -r "$base" ] || die "Cannot read original DTB: $base"

# Prebuilt standard flat device tree overlay, generated from the supplied trees.
base64 -d > "$tmp/$name.dtbo" <<'B64'
0A3+7QAABUsAAAA4AAAESAAAACgAAAARAAAAEAAAAAAAAAEDAAAEEAAAAAAAAAAAAAAAAAAAAAAA
AAABAAAAAAAAAAMAAAAiAAAAAHZvbnRhcix4OThoAGFsbHdpbm5lcixzdW41MGktaDYxOAAAAAAA
AAFmcmFnbWVudEAwAAAAAAADAAAAAgAAAAsvAAAAAAAAAV9fb3ZlcmxheV9fAAAAAAF4OThocHJv
LXdpZmktcHdyc2VxAAAAAAMAAAASAAAAAG1tYy1wd3JzZXEtc2ltcGxlAAAAAAAAAwAAAAQAAAAX
AAAAAQAAAAMAAAAKAAAAH2V4dF9jbG9jawAAAAAAAAMAAAAIAAAAK2RlZmF1bHQAAAAAAwAAAAQA
AAA5AAAAyAAAAAMAAAAEAAAAUAAAJxAAAAADAAAACAAAAGP/////AAAAAQAAAAMAAAAEAAAAav//
//8AAAADAAAAEAAAAHT/////AAAABgAAABIAAAABAAAAAgAAAAIAAAACAAAAAWZyYWdtZW50QDEA
AAAAAAMAAAAVAAAACy9zb2MvcGluY3RybEAzMDBiMDAwAAAAAAAAAAFfX292ZXJsYXlfXwAAAAAD
AAAABAAAAID/////AAAAAgAAAAIAAAABZnJhZ21lbnRAMgAAAAAAAwAAABEAAAALL3NvYy9tbWNA
NDAyMTAwMAAAAAAAAAABX19vdmVybGF5X18AAAAAAwAAAAQAAACOAAAAAQAAAAMAAAAAAAAAmQAA
AAMAAAAAAAAAnwAAAAMAAAAAAAAApgAAAAMAAAAEAAAAvP////8AAAADAAAABAAAAMj/////AAAA
AgAAAAIAAAABX19maXh1cHNfXwAAAAAAAwAAADUAAADVL2ZyYWdtZW50QDAvX19vdmVybGF5X18v
eDk4aHByby13aWZpLXB3cnNlcTpjbG9ja3M6MAAAAAAAAAADAAAAOAAAANkvZnJhZ21lbnRAMC9f
X292ZXJsYXlfXy94OThocHJvLXdpZmktcHdyc2VxOnBpbmN0cmwtMDowAAAAAAMAAAA6AAAA6y9m
cmFnbWVudEAwL19fb3ZlcmxheV9fL3g5OGhwcm8td2lmaS1wd3JzZXE6cmVzZXQtZ3Bpb3M6MAAA
AAAAAAMAAABPAAAA7y9mcmFnbWVudEAxL19fb3ZlcmxheV9fOnZjYy1wZy1zdXBwbHk6MAAvZnJh
Z21lbnRAMi9fX292ZXJsYXlfXzp2cW1tYy1zdXBwbHk6MAAAAAAAAwAAACYAAAD5L2ZyYWdtZW50
QDIvX19vdmVybGF5X186dm1tYy1zdXBwbHk6MAAAAAAAAAIAAAABX19sb2NhbF9maXh1cHNfXwAA
AAAAAAABZnJhZ21lbnRAMgAAAAAAAV9fb3ZlcmxheV9fAAAAAAMAAAAEAAAAjgAAAAAAAAACAAAA
AgAAAAIAAAACAAAACWNvbXBhdGlibGUAdGFyZ2V0LXBhdGgAcGhhbmRsZQBjbG9jay1uYW1lcwBw
aW5jdHJsLW5hbWVzAHBvc3QtcG93ZXItb24tZGVsYXktbXMAcG93ZXItb2ZmLWRlbGF5LXVzAGNs
b2NrcwBwaW5jdHJsLTAAcmVzZXQtZ3Bpb3MAdmNjLXBnLXN1cHBseQBtbWMtcHdyc2VxAG5vLXNk
AG5vLW1tYwBrZWVwLXBvd2VyLWluLXN1c3BlbmQAdm1tYy1zdXBwbHkAdnFtbWMtc3VwcGx5AHJ0
YwB4MzJjbGtfZmFub3V0X3BpbgBwaW8AcmVnX2FsZG8xAHJlZ19kbGRvMQA=
B64

# Independently verify with the standard overlay tool when provided by the image.
if command -v fdtoverlay >/dev/null 2>&1; then
    fdtoverlay -i "$base" -o "$tmp/test.dtb" "$tmp/$name.dtbo" || die 'Overlay validation failed; boot settings were not changed.'
    echo 'fdtoverlay validation passed.'
else
    for symbol in pio rtc x32clk_fanout_pin reg_aldo1 reg_dldo1; do
        [ -r "/proc/device-tree/__symbols__/$symbol" ] || die "Missing required DT symbol: $symbol"
    done
    echo 'Required DT symbols found (fdtoverlay not installed).'
fi

if [ ! -f "$backup" ]; then
    cp -p "$envfile" "$backup"
fi
mkdir -p "$boot/overlay-user"
install -m 0644 "$tmp/$name.dtbo" "$overlay"
set_activation add
sync
printf '\nWi-Fi overlay installed on the microSD.\nBackup: %s\n' "$backup"
echo 'Now run: sudo systemctl poweroff'
echo 'Disconnect power for 15-20 seconds, then start the box.'
