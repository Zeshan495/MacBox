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
  # sound (PipeWire, works with Firefox and other apps) and a volume control in the panel
  pipewire pipewire-pulse pipewire-alsa wireplumber xfce4-pulseaudio-plugin pavucontrol
  # shared folder: map the Mac user to the box user so files can be saved there
  bindfs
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
# Desktop user: auto-login, can read system logs, NOT in the sudo group and no password at all.
# Admin rights come only from MacBox's sudo rule, which the network policy adds or removes at every boot.
useradd -m -s /bin/bash -G autologin,systemd-journal agent
passwd -l agent
install -d -o agent -g agent /home/agent/Shared
# The shared folder is mounted by MacBox's policy at every boot (see image/policy/policy.sh).

chown root:root /etc/sudoers.d/90-macbox-agent
chmod 0440 /etc/sudoers.d/90-macbox-agent
chmod 0750 /etc/sudoers.d
visudo -cf /etc/sudoers.d/90-macbox-agent
# Admin rights are OFF on the disk itself; MacBox's policy puts the rule back only when the user allows it.
install -d -m 0700 /var/lib/macbox
mv /etc/sudoers.d/90-macbox-agent /var/lib/macbox/sudoers-agent

# No password, but logging back in from the login screen (after a logout) still works:
# members of "nopasswdlogin" may log in to the desktop without a password.
groupadd -rf nopasswdlogin
usermod -aG nopasswdlogin agent
grep -q nopasswdlogin /etc/pam.d/lightdm || \
  sed -i '1a auth sufficient pam_succeed_if.so user ingroup nopasswdlogin' /etc/pam.d/lightdm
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
