#!/bin/bash
# Builds a ready-to-boot MacBox disk: Debian 12 + XFCE desktop + Firefox + Tor + dev tools.
# Must run as root on Linux of the SAME CPU type as the target (GitHub: ubuntu-24.04 for amd64,
# ubuntu-24.04-arm for arm64), so no slow emulation is needed.
#   sudo bash scripts/bake-image.sh arm64 ./out
set -euxo pipefail
ARCH="$1"
OUT="$(mkdir -p "${2:-out}" && cd "${2:-out}" && pwd)"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
MNT="$WORK/root"
LOOP=""

unmount_all() {
  for d in run sys proc dev/pts dev boot/efi; do
    mountpoint -q "$MNT/$d" && umount -l "$MNT/$d"
  done
  mountpoint -q "$MNT" && umount -l "$MNT"
  return 0
}
cleanup() {
  set +e
  unmount_all
  [ -n "$LOOP" ] && losetup -d "$LOOP"
  rm -rf "$WORK"
}
trap cleanup EXIT

curl -fL --retry 3 -o "$WORK/base.qcow2" \
  "https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-generic-$ARCH.qcow2"
qemu-img convert -f qcow2 -O raw "$WORK/base.qcow2" "$WORK/disk.img"
rm "$WORK/base.qcow2"

# Room for the desktop. MacBox grows it again to the box's size on first boot.
truncate -s 6G "$WORK/disk.img"
sgdisk -e "$WORK/disk.img"
LOOP="$(losetup -fP --show "$WORK/disk.img")"
growpart "$LOOP" 1
e2fsck -fy "${LOOP}p1" || [ $? -le 1 ]
resize2fs "${LOOP}p1"

mkdir -p "$MNT"
mount "${LOOP}p1" "$MNT"
mount "${LOOP}p15" "$MNT/boot/efi"
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"
mount -t proc proc "$MNT/proc"
mount -t sysfs sysfs "$MNT/sys"
mount -t tmpfs tmpfs "$MNT/run"

# DNS for the build, and stop packages from starting services inside the build.
rm -f "$MNT/etc/resolv.conf"
cp -L /etc/resolv.conf "$MNT/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$MNT/usr/sbin/policy-rc.d"
chmod +x "$MNT/usr/sbin/policy-rc.d"

# Copy as root-owned files (sudo refuses config files not owned by root).
cp -r --preserve=mode --no-preserve=ownership "$HERE/image/rootfs/." "$MNT/"
cp "$HERE/image/bake-inside.sh" "$MNT/tmp/bake-inside.sh"
chroot "$MNT" /bin/bash /tmp/bake-inside.sh
rm -f "$MNT/tmp/bake-inside.sh" "$MNT/usr/sbin/policy-rc.d"

unmount_all
# Zero unused space so the download compresses well.
zerofree "${LOOP}p1"
losetup -d "$LOOP"; LOOP=""

pigz -9 -c "$WORK/disk.img" > "$OUT/linux-$ARCH.img.gz"
( cd "$OUT" && sha256sum "linux-$ARCH.img.gz" > "linux-$ARCH.img.gz.sha256" )
ls -lh "$OUT"
