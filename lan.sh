#!/bin/sh
# X98H Pro, only the tested Armbian microSD and kernel.
# sh lan.sh [install|undo]. No edits to /boot, stock modules, or network profiles.
# Based on the dwmac-sun8i reset-order change by James Hilliard.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 022
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail 'Use the root console.'
base=/usr/local/lib/x98h-lan
unit=/etc/systemd/system/x98h-lan.service
module=$base/dwmac-sun8i.ko
controller=/sys/bus/platform/devices/5020000.ethernet
kver=6.12.11-edge-sunxi64
check_hash() {
    sum=$(sha256sum "$1")
    [ "${sum%% *}" = "$2" ] || fail "Unexpected file: $1"
}
check_driver() {
    check_hash "$1" d457ebcf25d9430fe2a22c05a9bdc4088ae0aa237faea942580270e5924b1d39
}
has_port() {
    for net in "$controller"/net/*; do
        if [ -e "$net" ]; then return 0; fi
    done
    return 1
}
action=${1:-install}
case "$action" in
    undo)
        [ -f "$base/lan.sh" ] && [ -f "$unit" ] &&
            grep -Fxq 'ExecStart=/bin/sh /usr/local/lib/x98h-lan/lan.sh start' "$unit" ||
            fail 'No matching installation.'
        systemctl disable x98h-lan.service
        rm -f -- "$unit" "$module" "$base/lan.sh"
        rmdir "$base" || :
        systemctl daemon-reload
        echo 'OK: autostart removed. Reboot for stock driver.'
        exit 0 ;;
    start|install) ;;
    *) fail 'Use install or undo.' ;;
esac
[ "$(uname -m)" = aarch64 ] && [ "$(uname -r)" = "$kver" ] || fail "Requires ARM64 Linux $kver."
grep -Fxq 'BOARD=x98h' /etc/armbian-release || fail 'Requires X98H Armbian.'
[ -d "$controller" ] || fail 'No onboard controller.'
if [ "$action" = start ]; then
    udevadm settle --timeout=6 || :
    if has_port; then echo 'Ethernet already present, leaving it alone.'; exit 0; fi
fi
stock_module=$(modinfo -n dwmac_sun8i)
check_hash "$stock_module" 3a8fa17b92598c20876f79f2642d69f6b4300c28a9fb8479afc391fb294a1503
if [ "$action" = start ]; then
    check_driver "$module"
    modprobe maxio
    if has_port; then exit 0; fi
    if [ -d /sys/module/dwmac_sun8i ]; then rmmod dwmac_sun8i; fi
    if ! insmod "$module"; then
        modprobe dwmac_sun8i || :
        fail 'Could not load the Ethernet fix.'
    fi
    # NetworkManager will bring the device up and apply its existing profile.
    udevadm settle --timeout=6 || :
    has_port || fail 'No port was registered. Check dmesg.'
    echo 'Onboard Ethernet registered.'
    exit 0
fi
rootdev=$(findmnt -nro MAJ:MIN /)
rootpath=$(readlink -f "/sys/dev/block/$rootdev")
case "$rootpath" in
    */mmcblk[0-9]/mmcblk[0-9]p1) ;;
    *) fail 'Expected Armbian on the first partition of a microSD.' ;;
esac
[ "$(cat "${rootpath%/*}/device/type")" = SD ] || fail 'The root disk is not an SD card.'
[ -d /run/systemd/system ] || fail 'Requires systemd.'
modinfo -n maxio >/dev/null || fail 'No Maxio module.'
if [ -e "$unit" ] || [ -L "$unit" ] || [ -e "$base" ] || [ -L "$base" ]; then
    if cmp -s "$0" "$base/lan.sh" && grep -Fxq 'ExecStart=/bin/sh /usr/local/lib/x98h-lan/lan.sh start' "$unit"; then
        check_driver "$module"
        systemctl daemon-reload
        systemctl enable x98h-lan.service
        echo 'OK: x98h-lan enabled'
        exit 0
    fi
    fail 'Existing files found. Nothing overwritten.'
fi
tmp=$(mktemp -d /tmp/x98h-install.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
python3 -I - "$stock_module" "$tmp/dwmac-sun8i.ko" <<'DRIVER_PATCH_PYTHON'
"""Diagnostic backport of the upstream reset ordering for this exact module.

Use the stock reset polling and DMA cleanup. Defer the EMAC reset from the
probe path to the DMA callback, after stmmac has attached the PHY.
"""
import hashlib
import struct
import sys
from pathlib import Path


STOCK_SHA256 = "3a8fa17b92598c20876f79f2642d69f6b4300c28a9fb8479afc391fb294a1503"
NOP = 0xd503201f


def word(value):
    return struct.pack("<I", value)


def branch(pc, destination, link=False):
    offset = destination - pc
    assert offset % 4 == 0 and -(1 << 27) <= offset < 1 << 27
    return word((0x94000000 if link else 0x14000000) | ((offset // 4) & 0x03ffffff))


def main():
    source = Path(sys.argv[1]).read_bytes()
    assert hashlib.sha256(source).hexdigest() == STOCK_SHA256
    assert source[:6] == b"\x7fELF\x02\x01"
    assert struct.unpack_from("<HH", source, 16) == (1, 183)
    table, = struct.unpack_from("<Q", source, 40)
    assert struct.unpack_from("<H", source, 58)[0] == 64
    text_header = table + 3 * 64
    rela_header = table + 4 * 64
    offset, size = struct.unpack_from("<QQ", source, text_header + 24)
    reloc_offset, reloc_size = struct.unpack_from("<QQ", source, rela_header + 24)
    code = bytearray(source[offset:offset+size])
    relocs = bytearray(source[reloc_offset:reloc_offset+reloc_size])

    # The stock probe jumps to this call only for the path without an MDIO mux.
    # Bypass the premature reset and continue through the existing success path.
    assert code[0x160c:0x1614] == branch(0x160c, 0xf40, link=True) + word(0x34fff920)
    code[0x160c:0x1610] = branch(0x160c, 0x1534)

    # Reuse the stock poll loop with the mapped register base as its argument.
    # Preserve the original routine and its H3 MDIO-mux caller.
    reset_start, reset_end = 0xf40, 0x1024
    reset = bytearray(code[reset_start:reset_end])
    for address, original, replacement in (
        (0xf58, 0xf9405000, NOP),
        (0xf74, 0xf9405261, 0xaa1303e1),  # mov x1, x19
        (0xf98, 0xf9405261, 0xaa1303e1),  # mov x1, x19
        (0xfdc, 0xf9405260, 0xaa1303e0),  # mov x0, x19
    ):
        pos = address - reset_start
        assert reset[pos:pos+4] == word(original)
        reset[pos:pos+4] = word(replacement)
    # The reused polling function has no struct device pointer. stmmac logs
    # the returned error from the DMA callback.
    reset[0x100c-reset_start:0x101c-reset_start] = branch(0x100c, 0x101c) + word(NOP)*3
    reset_copy = len(code)
    code.extend(reset)
    new_relocations = []
    for address, info, addend in struct.iter_unpack("<QQq", relocs):
        if address in (0xf88, 0xfb8, 0xfd0):
            assert info & 0xffffffff == 283 and addend == 0
            new_relocations.append((reset_copy + address - reset_start, info, addend))
    assert len(new_relocations) == 3
    for relocation in new_relocations:
        relocs.extend(struct.pack("<QQq", *relocation))

    # Wrap the existing DMA cleanup in a proper AArch64 call frame, masking
    # MAC interrupts before resetting. Always run cleanup and return the
    # reset result to stmmac even when the receive clock is still missing.
    wrapper = len(code)
    code.extend(b"".join(map(word, (
        0xa9be7bfd,  # stp x29, x30, [sp, #-32]!
        0x910003fd,  # mov x29, sp
        0xa90153f3,  # stp x19, x20, [sp, #16]
        0xaa0003f3,  # mov x19, x0
        0xd50332bf,  # dmb oshst
        0xb900281f,  # str wzr, [x0, #40] (EMAC_INT_EN)
    ))))
    code.extend(branch(len(code), reset_copy, link=True))
    code.extend(b"".join(map(word, (
        0x2a0003f4,  # mov w20, w0
        0xaa1303e0,  # mov x0, x19
        0x9100a001,  # add x1, x0, #40 (original instruction at 0x88)
    ))))
    code.extend(branch(len(code), 0x8c, link=True))
    code.extend(b"".join(map(word, (
        0x2a1403e0,  # mov w0, w20
        0xa94153f3,  # ldp x19, x20, [sp, #16]
        0xa8c27bfd,  # ldp x29, x30, [sp], #32
        0xd65f03c0,  # ret
    ))))
    assert code[0x88:0x8c] == word(0x9100a001)
    code[0x88:0x8c] = branch(0x88, wrapper)

    # Keep section indices, symbol addresses, and unrelated sections intact.
    result = bytearray(source)
    for header, contents in ((text_header, code), (rela_header, relocs)):
        result.extend(bytes(-len(result) % 8))
        struct.pack_into("<QQ", result, header + 24, len(result), len(contents))
        result.extend(contents)
    Path(sys.argv[2]).write_bytes(result)


if __name__ == "__main__":
    main()
DRIVER_PATCH_PYTHON
check_driver "$tmp/dwmac-sun8i.ko"
cat > "$tmp/x98h-lan.service" <<'UNIT'
[Unit]
Description=X98H Pro onboard Ethernet recovery
ConditionKernelVersion=6.12.11-edge-sunxi64
After=systemd-udev-trigger.service systemd-modules-load.service
Before=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/bin/sh /usr/local/lib/x98h-lan/lan.sh start
RemainAfterExit=yes
TimeoutStartSec=30s

[Install]
WantedBy=multi-user.target
UNIT
mkdir -p /usr/local/lib
mkdir -m 755 "$base"
rollback() {
    systemctl disable x98h-lan.service >/dev/null 2>&1 || :
    rm -f -- "$unit" "$module" "$base/lan.sh"
    rmdir "$base" || :
    systemctl daemon-reload || :
}
trap 'rollback; rm -rf -- "$tmp"' EXIT
install -m 0644 "$tmp/dwmac-sun8i.ko" "$module"
install -m 0755 "$0" "$base/lan.sh"
cmp "$base/lan.sh" "$0"
check_driver "$module"
install -m 0644 "$tmp/x98h-lan.service" "$unit"
systemctl daemon-reload
systemctl enable x98h-lan.service
systemctl is-enabled --quiet x98h-lan.service
sync
trap 'rm -rf -- "$tmp"' EXIT
echo 'OK: x98h-lan enabled'
