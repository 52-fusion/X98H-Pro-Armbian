# X98H Pro — Armbian

[Русская версия](README.ru.md)

A small, hardware-specific project documenting a working Armbian installation on an X98H Pro TV box (Allwinner H618), including a recovery script for the onboard Ethernet controller.

## Status

| Component | Result |
| --- | --- |
| Debian 12 (Bookworm) / Armbian | Booted from microSD; later migrated to eMMC |
| Kernel | `6.12.11-edge-sunxi64` (ARM64) |
| Tested hardware | X98H Pro, 4 GB RAM / 64 GB eMMC; Maxio MAE0621A Ethernet PHY |
| Wired network | Working as `end0`, 100 Mbit/s; tested after reboot and cold boot |
| Docker | Working after switching to legacy iptables; hello-world passed |
| Built-in Wi-Fi | Not confirmed working; experimental overlay only |

These results are from one hardware configuration. Other board revisions, kernel builds, or firmware images may differ. The exact stock module hash must match; never bypass the script's compatibility checks.

## Repository contents

- [lan.sh](lan.sh) — tested Ethernet recovery installer, with a reversible systemd service.
- [experimental/x98h-wifi-fix.sh](experimental/x98h-wifi-fix.sh) — unverified Wi-Fi overlay; not needed for Ethernet.
- [.gitignore](.gitignore) — excludes disk images, dumps, logs, local configuration and secrets from Git.

The tested full disk image is not distributed here. This repository contains the recovery scripts and documentation, not a downloadable Armbian OS image. The exact original base-image build has not been recovered in these notes.

## 1. Boot Armbian from microSD

Use an Armbian image intended for the X98H board. The verified environment was Debian Bookworm, arm64, kernel `6.12.11-edge-sunxi64`; using another build may fail even when the kernel release is the same.

Write the compressed image to a microSD card using a suitable image writer (for example, Raspberry Pi Imager's **Use custom** option). Writing to a card erases its contents. Select the card carefully, connect a local screen and keyboard, and boot from the card.

Before making changes, confirm the board and root filesystem:

```sh
uname -m
uname -r
grep '^BOARD=' /etc/armbian-release
findmnt /
lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS
```

The installer must initially run on an SD-card installation; it deliberately refuses to install directly on eMMC.

## 2. Recover onboard Ethernet

The observed failure involved an EMAC reset timeout during driver initialization. This script applies a narrowly targeted binary backport to a matching local `dwmac-sun8i.ko` and creates the `x98h-lan.service` systemd service. The stock kernel module on disk is not overwritten. The service first checks whether an interface already exists, then attempts recovery only when needed.

Run from the local console (not over the Ethernet connection being repaired):

```sh
sudo sh lan.sh install
sudo reboot
```

After boot, inspect the service and interface:

```sh
systemctl status x98h-lan.service --no-pager
ip -br link
ip -br addr
journalctl -u x98h-lan.service -b --no-pager
```

On the tested device, the interface was named `end0`. Verify connectivity and repeat the check after a cold boot.

To remove the recovery service and its patched module:

```sh
sudo sh lan.sh undo
sudo reboot
```

The script verifies the input and output module SHA-256 values as well as the board, architecture and kernel release. A failure is a signal to stop and investigate, rather than disable verification. A kernel update can invalidate this version-specific workaround; do not assume future releases need the same fix.

## 3. Migrate to eMMC (optional)

Only proceed after stable operation from microSD. **Installing to eMMC destroys the Android installation and existing data on the target disk.** Make your own recovery plan and backup important data before proceeding.

On the tested device, eMMC was `/dev/mmcblk0` (~58.2 GiB) and microSD was `/dev/mmcblk1`. Device numbers may change. Always identify disks on your own device with `lsblk` and their device types before choosing a target.

```sh
lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS
sudo armbian-install
```

In the tested installer, the choices were **Boot from eMMC - system on eMMC** and **ext4** (menu positions 2 and 1 respectively). Check labels and disk identity, not only menu numbers. Once finished, shut down, disconnect the microSD and boot from eMMC. Check Ethernet again and keep the original microSD as recovery media.

## 4. Docker on Debian 12 ARM64

Install Docker Engine using the official [Debian installation guide](https://docs.docker.com/engine/install/debian/), selecting the Bookworm repository and ARM64 packages. The historical installation used Docker's official APT repository.

The tested kernel returned `failed to create NAT chain DOCKER` / `TABLE_ADD failed (Operation not supported)` with the nftables-backed iptables frontend. On this setup, switching to the legacy alternatives resolved it:

```sh
sudo update-alternatives --set iptables /usr/sbin/iptables-legacy
sudo update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
sudo systemctl restart docker
systemctl is-active docker
sudo docker run --rm hello-world
```

Only apply this targeted workaround if the same failure is present and the legacy alternatives exist. Changing firewall backends can affect existing firewall rules; inspect them and work from a local console. Do not use this workaround blindly on other kernels.

## 5. Experimental Wi-Fi

The [Wi-Fi script](experimental/x98h-wifi-fix.sh) uses an experimental DT overlay based on the board's observed Android device-tree configuration. Its operation has not been verified on hardware. Do not use it as a production fix, and do not install it on eMMC. It expects the specific microSD layout and kernel described in the script.

To test on a recoverable microSD only, review the script first:

```sh
sudo bash experimental/x98h-wifi-fix.sh install
```

The script backs up `/boot/armbianEnv.txt` and adds an overlay, without replacing the base DTB. It provides the following rollback:

```sh
sudo bash experimental/x98h-wifi-fix.sh rollback
sudo reboot
```

## Attribution and scope

The Ethernet approach is based on James Hilliard's upstream [MAC reset-after-PHY initialization proposal](https://lkml.iu.edu/2609.2/05382.html). This repository's script adapts that idea for one exact local Armbian module; it is not an official Armbian or Linux kernel release. No stock or patched kernel module binary, Android dump, or private device configuration is distributed here.

A project-wide reuse license has not yet been selected. Third-party components retain their respective licenses.
