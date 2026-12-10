#!/bin/bash
# Runs INSIDE the Debian image (chroot) while it is being built on GitHub.
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive

PACKAGES=(
  # desktop
  xserver-xorg-core xserver-xorg-input-libinput xfce4 xfce4-terminal mousepad
  lightdm lightdm-gtk-greeter dbus-x11 dbus-user-session libpam-systemd fonts-dejavu
  # apps
  firefox-esr
  # copy and paste with the Mac (only active when the user allows it for a box)
  spice-vdagent
  # network + privacy
  ca-certificates openvpn wireguard-tools iptables systemd-resolved
  # tools for AI coding agents
  sudo git curl python3 python3-pip python3-venv nodejs npm
)

apt-get update
# Download everything first: installing systemd-resolved replaces resolv.conf, which would
# break DNS for any later downloads inside this build.
apt-get -y --no-install-recommends --download-only install "${PACKAGES[@]}"
apt-get -y --no-install-recommends install "${PACKAGES[@]}"

# Smaller attack surface: no SSH server in a sandbox.
apt-get -y purge openssh-server openssh-sftp-server || true
apt-get -y autoremove --purge
apt-get clean
rm -rf /var/lib/apt/lists/*

# Desktop user (auto-login, no password prompt).
groupadd -rf autologin
# systemd-journal: lets the user read system logs (e.g. Tor status) without admin rights.
useradd -m -s /bin/bash -G sudo,autologin,systemd-journal agent
echo 'agent:macbox' | chpasswd
install -d -o agent -g agent /home/agent/Shared
echo 'workspace /home/agent/Shared virtiofs defaults,nofail 0 0' >> /etc/fstab

chown root:root /etc/sudoers.d/90-macbox-agent
chmod 0440 /etc/sudoers.d/90-macbox-agent
chmod 0750 /etc/sudoers.d
visudo -cf /etc/sudoers.d/90-macbox-agent
chmod 0755 /usr/local/sbin/macbox-net

# Networking: systemd-networkd + resolved, instead of the cloud defaults.
rm -f /etc/network/interfaces.d/50-cloud-init /etc/netplan/*.yaml 2>/dev/null || true
systemctl disable networking.service 2>/dev/null || true
systemctl enable systemd-networkd systemd-resolved lightdm macbox-net
systemctl disable openvpn 2>/dev/null || true
systemctl set-default graphical.target

echo macbox > /etc/hostname
sed -i 's/^127\.0\.1\.1.*/127.0.1.1 macbox/' /etc/hosts || true
grep -q '127.0.1.1' /etc/hosts || echo '127.0.1.1 macbox' >> /etc/hosts

# Every box gets its own identity on first boot.
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id && ln -s /etc/machine-id /var/lib/dbus/machine-id
cloud-init clean --logs || true
ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
