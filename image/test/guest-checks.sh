#!/bin/sh
# Runs INSIDE a freshly built MacBox disk during the GitHub release (via a test cloud-init seed).
# Prints "MACBOX_TEST PASS/FAIL <what>" lines and a final "MACBOX_TEST_DONE fail=N".
fail=0
# Results go to a file on the disk (read by the tester after shutdown) and to the serial port.
# The port is reopened for every line: the login service can take over the port during boot,
# which would silently swallow everything written to an already-open handle.
ID="$(cat /var/lib/cloud/data/instance-id 2>/dev/null || echo unknown)"
RESULTS="/root/macbox-test-$ID.txt"
: > "$RESULTS"
emit() {
  echo "$*" >> "$RESULTS"
  for t in /dev/ttyS0 /dev/ttyAMA0; do [ -c "$t" ] && echo "$*" > "$t" 2>/dev/null; done
  return 0
}
ok()  { emit "MACBOX_TEST PASS $*"; }
bad() { emit "MACBOX_TEST FAIL $*"; fail=$((fail+1)); }
check() { desc="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi; }

MODE="$(cat /run/macbox/mode 2>/dev/null)"
emit "MACBOX_TEST mode=$MODE arch=$(uname -m)"
sleep 15   # let networking settle
if [ "$MODE" = vpn ]; then   # give the VPN starter time to bring its client up (up to 2 minutes)
  i=0
  while [ "$i" -lt 120 ] && ! ip link show wg0 >/dev/null 2>&1 && ! pgrep -x openvpn >/dev/null; do
    i=$((i+1)); sleep 1
  done
fi

# The disk itself
check "desktop user exists" id agent
check "desktop user can read system logs" sh -c 'id -nG agent | grep -qw systemd-journal'
check "no SSH server" sh -c '! command -v sshd && ! systemctl is-enabled ssh'
check "desktop starts at boot" systemctl is-enabled lightdm
check "boots to the desktop" sh -c '[ "$(systemctl get-default)" = graphical.target ]'
check "network policy ran" systemctl is-active macbox-net
check "Firefox installed" command -v firefox-esr
check "OpenVPN installed" command -v openvpn
check "WireGuard installed" command -v wg-quick
check "copy-and-paste helper installed" command -v spice-vdagent
check "sudo settings valid" visudo -c
check "desktop user not in sudo group" sh -c '! id -nG agent | grep -qw sudo'
check "desktop user has no usable password" sh -c 'passwd -S agent | grep -q " L "'
check "can log back in after logging out (no password needed)" sh -c 'id -nG agent | grep -qw nopasswdlogin && grep -q nopasswdlogin /etc/pam.d/lightdm'
check "shared folder mount point" test -d /home/agent/Shared
check "sound system installed" sh -c 'command -v pipewire && command -v wireplumber'
check "volume control installed" command -v pavucontrol
check "shared-folder user mapping installed" command -v bindfs
check "no shared folder: normal Downloads folder" sh -c '[ -d /home/agent/Downloads ] && [ ! -L /home/agent/Downloads ]'
check "Mac keyboard shortcuts set up" grep -q altwin:ctrl_win /etc/X11/xorg.conf.d/90-macbox-keyboard.conf

# Screen scaling written by the policy, as the desktop user
X=/home/agent/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml
check "screen scaling applied" grep -q 'WindowScalingFactor" type="int" value="2"' "$X"
check "scaling files owned by desktop user" sh -c "[ \"\$(stat -c %U $X)\" = agent ]"

case "$MODE" in
  direct)
    check "internet works" curl -fsS --max-time 30 -o /dev/null https://deb.debian.org/
    check "name lookups work" getent hosts deb.debian.org
    check "admin rights when switched on" test -f /etc/sudoers.d/90-macbox-agent
    check "admin rule is valid" visudo -c
    ;;
  vpn)
    check "kill switch: no internet outside the VPN" sh -c '! curl -fsS --max-time 10 -o /dev/null https://1.1.1.1/'
    check "kill switch: no name lookups outside the VPN" sh -c '! timeout 10 getent hosts example.com'
    check "kill switch: everything else dropped" sh -c 'iptables -S OUTPUT | grep -q -- "-P OUTPUT DROP"'
    VTYPE="$(cat /run/macbox/vpn-type 2>/dev/null)"
    if [ "$VTYPE" = wireguard ]; then
      check "WireGuard tunnel is up" ip link show wg0
      check "WireGuard marks its own traffic" sh -c 'wg show wg0 fwmark | grep -q 0xca6c'
      check "kill switch: VPN server allowed only for WireGuard" sh -c 'iptables -S OUTPUT | grep 192.0.2.20 | grep -q "mark 0xca6c"'
      check "name lookups go to the VPN" sh -c 'resolvectl dns wg0 | grep -q 9.9.9.9'
    else
      check "kill switch: VPN server allowed only for the VPN program" sh -c 'iptables -S OUTPUT | grep 192.0.2.10 | grep -q "uid-owner 0"'
    fi
    check "IPv6 blocked" sh -c 'ip6tables -S OUTPUT | grep -q -- "-P OUTPUT DROP"'
    check "no admin rights in VPN mode" sh -c '! test -f /etc/sudoers.d/90-macbox-agent'
    check "VPN client was started" sh -c 'journalctl -q -u macbox-vpn | grep -q .'
    ;;
  *)
    check "locked: no internet" sh -c '! curl -fsS --max-time 10 -o /dev/null https://1.1.1.1/'
    check "locked: everything dropped" sh -c 'iptables -S OUTPUT | grep -q -- "-P OUTPUT DROP"'
    check "locked: no admin rights" sh -c '! test -f /etc/sudoers.d/90-macbox-agent'
    ;;
esac
emit "MACBOX_TEST_DONE fail=$fail"
sync
