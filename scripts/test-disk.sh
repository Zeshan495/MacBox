#!/bin/bash
# Boots a freshly baked MacBox disk in QEMU and checks it from the inside, in three modes:
# normal internet, VPN (kill switch), and locked. Fails if any check fails.
#   sudo bash scripts/test-disk.sh amd64|arm64 ./out
set -euo pipefail
ARCH="$1"
OUT="$(cd "${2:-out}" && pwd)"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gunzip -c "$OUT/linux-$ARCH.img.gz" > "$WORK/disk.img"
truncate -s 10G "$WORK/disk.img"

case "$ARCH" in
  amd64) QEMU=(qemu-system-x86_64 -M q35) ;;
  arm64) QEMU=(qemu-system-aarch64 -M virt -bios /usr/share/qemu-efi-aarch64/QEMU_EFI.fd) ;;
  *) echo "unknown arch $ARCH"; exit 2 ;;
esac
if [ -w /dev/kvm ]; then ACCEL=(-accel kvm -cpu host); TIMEOUT=600
else ACCEL=(-accel tcg -cpu max); TIMEOUT=1800; echo "No KVM: using slow emulation"; fi

seed_iso() {   # $1 = scenario name
  local d="$WORK/seed-$1"; mkdir -p "$d"
  printf 'instance-id: macbox-test-%s\nlocal-hostname: macbox\n' "$1" > "$d/meta-data"
  {
    echo "#cloud-config"
    echo "write_files:"
    echo "  - path: /root/checks.sh"
    echo "    permissions: '0755'"
    echo "    content: |"
    sed 's/^/      /' "$HERE/image/test/guest-checks.sh"
    echo "runcmd:"
    echo "  - [ sh, -c, \"sh /root/checks.sh >/dev/null 2>&1; sync; poweroff\" ]"
  } > "$d/user-data"
  genisoimage -quiet -V cidata -J -r -o "$WORK/seed-$1.iso" "$d"
}

cfg_iso() {    # $1 = scenario, $2 = mode
  local d="$WORK/cfg-$1"; mkdir -p "$d"
  echo "$2" > "$d/mode"
  echo 2 > "$d/scale"
  cp "$HERE/image/policy/policy.sh" "$d/policy.sh"
  case "$1" in
    normal) echo 1 > "$d/admin" ;;          # also tests "Allow admin rights"
    openvpn)
      echo openvpn > "$d/vpn-type"
      printf 'client\ndev tun0\nremote 192.0.2.10 1194 udp\nnobind\n' > "$d/vpn.ovpn"
      echo "192.0.2.10 1194 udp" > "$d/vpn-endpoints" ;;
    wireguard)
      echo wireguard > "$d/vpn-type"
      # Throwaway keys: the tunnel comes up, it just never reaches a real server.
      printf '[Interface]\nPrivateKey = %s\nAddress = 10.66.0.2/32\n[Peer]\nPublicKey = %s\nAllowedIPs = 0.0.0.0/0\nEndpoint = 192.0.2.20:51820\n' \
        "$(head -c 32 /dev/urandom | base64)" "$(head -c 32 /dev/urandom | base64)" > "$d/wg0.conf"
      echo "9.9.9.9" > "$d/vpn-dns"
      echo "192.0.2.20 51820 udp" > "$d/vpn-endpoints" ;;
  esac
  genisoimage -quiet -V MACBOXCFG -J -r -o "$WORK/cfg-$1.iso" "$d"
}

run() {        # $1 = scenario, $2 = mode
  echo "=== Scenario: $1 (mode=$2) ==="
  seed_iso "$1"; cfg_iso "$1" "$2"
  local log="$OUT/test-$ARCH-$1.log"
  timeout "$TIMEOUT" "${QEMU[@]}" "${ACCEL[@]}" -m 2048 -smp 2 -display none -no-reboot \
    -drive file="$WORK/disk.img",if=virtio,format=raw \
    -drive file="$WORK/seed-$1.iso",if=virtio,format=raw,readonly=on \
    -drive file="$WORK/cfg-$1.iso",if=virtio,format=raw,readonly=on \
    -nic user,model=virtio-net-pci \
    -serial file:"$log" || echo "(QEMU exited with $?)"
  # The results file on the disk is the reliable record; the serial log is a fallback.
  local res="$OUT/test-$ARCH-$1.results"
  read_results "$1" > "$res" 2>/dev/null || true
  [ -s "$res" ] || grep -a "MACBOX_TEST" "$log" > "$res" || true
  cat "$res"
  if ! grep -aq "MACBOX_TEST_DONE fail=0" "$res"; then
    echo "Scenario $1 FAILED (see $log)"; return 1
  fi
}

read_results() {   # $1 = scenario: read /root/macbox-test-<instance-id>.txt from the test disk
  local mnt="$WORK/mnt" loop
  mkdir -p "$mnt"
  loop="$(losetup -fP --show "$WORK/disk.img")" || return 1
  if mount -o ro "${loop}p1" "$mnt"; then
    cat "$mnt/root/macbox-test-macbox-test-$1.txt"
    umount "$mnt"
  fi
  losetup -d "$loop"
}

status=0
run normal direct || status=1
run openvpn vpn || status=1
run wireguard vpn || status=1
run locked off || status=1
exit $status
