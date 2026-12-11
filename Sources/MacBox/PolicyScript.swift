// GENERATED from image/policy/policy.sh. Keep them identical (a unit test checks this).
// The policy is delivered to the box on every start, so network fixes ship with the app.
enum PolicyScript {
    static let text = ##"""
#!/bin/sh
# MacBox network policy. Delivered by the MacBox app on every start (read-only disk) and run
# as root before networking comes up.
#   policy.sh off|direct|vpn|<other = locked>   apply the firewall for this mode
#   policy.sh vpn-start                          (internal) bring the VPN up once the network is up
#   policy.sh vpn-dns <dev> ...                  (internal) OpenVPN "up" hook: send DNS through the VPN
MODE="$1"

say() { [ -e /dev/hvc0 ] && echo "MACBOX_NET $*" > /dev/hvc0 2>/dev/null; return 0; }

reset() {
  for t in iptables ip6tables; do
    $t -P INPUT ACCEPT; $t -P OUTPUT ACCEPT; $t -P FORWARD ACCEPT
    $t -F; $t -X
  done
  iptables -t nat -F
  ip6tables -t nat -F 2>/dev/null || true
}
# No admin rights for the desktop user: no sudo rule, not in the sudo group, no usable password.
sudo_off() {
  gpasswd -d agent sudo >/dev/null 2>&1 || true
  usermod -L agent >/dev/null 2>&1 || true
  if [ -f /etc/sudoers.d/90-macbox-agent ]; then
    mkdir -p /var/lib/macbox
    mv /etc/sudoers.d/90-macbox-agent /var/lib/macbox/sudoers-agent
  fi
}
sudo_on() {
  if [ -f /var/lib/macbox/sudoers-agent ]; then
    mv /var/lib/macbox/sudoers-agent /etc/sudoers.d/90-macbox-agent
  fi
}
base_rules() {
  iptables -A INPUT -i lo -j ACCEPT
  iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  iptables -A INPUT -p udp --sport 67 --dport 68 -j ACCEPT
  iptables -A OUTPUT -o lo -j ACCEPT
  iptables -A OUTPUT -p udp --sport 68 --dport 67 -j ACCEPT
  iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ip6tables -A INPUT -i lo -j ACCEPT
  ip6tables -A OUTPUT -o lo -j ACCEPT
}
lock_policies() {
  iptables -P INPUT DROP; iptables -P OUTPUT DROP; iptables -P FORWARD DROP
  ip6tables -P INPUT DROP; ip6tables -P OUTPUT DROP; ip6tables -P FORWARD DROP
}
phys_dev() { ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'; }

# Send all name lookups through the VPN interface, never the normal network.
dns_via() {
  dev="$1"; shift
  resolvectl dns "$dev" "$@" 2>/dev/null || true
  resolvectl domain "$dev" '~.' 2>/dev/null || true
  resolvectl default-route "$dev" true 2>/dev/null || true
  p="$(cat /run/macbox/phys 2>/dev/null)"
  [ -n "$p" ] && resolvectl default-route "$p" false 2>/dev/null
  resolvectl flush-caches 2>/dev/null || true
}

# Desktop scaling (1 = normal, 2 = sharp/large on Retina). Written as the desktop user, never
# as root, so nothing inside the box can trick this into changing system files.
apply_display() {
  S="$(tr -dc '0-9' < /run/macbox/scale 2>/dev/null)"
  case "$S" in 1|2) ;; *) return 0 ;; esac
  id agent >/dev/null 2>&1 || return 0
  if [ "$S" = 2 ]; then theme=Default-xhdpi; cursor=48; else theme=Default; cursor=24; fi
  runuser -u agent -- env S="$S" THEME="$theme" CURSOR="$cursor" /bin/sh -c '
    d="$HOME/.config/xfce4/xfconf/xfce-perchannel-xml"
    mkdir -p "$d" || exit 0
    x="$d/xsettings.xml"
    if [ -f "$x" ] && grep -q WindowScalingFactor "$x"; then
      sed -i "s/\(name=\"WindowScalingFactor\" type=\"int\" value=\"\)[0-9]*/\1$S/" "$x"
      sed -i "s/\(name=\"CursorThemeSize\" type=\"int\" value=\"\)[0-9]*/\1$CURSOR/" "$x"
    else
      printf "%s\n" "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" \
        "<channel name=\"xsettings\" version=\"1.0\">" \
        "  <property name=\"Gdk\" type=\"empty\">" \
        "    <property name=\"WindowScalingFactor\" type=\"int\" value=\"$S\"/>" \
        "  </property>" \
        "  <property name=\"Gtk\" type=\"empty\">" \
        "    <property name=\"CursorThemeSize\" type=\"int\" value=\"$CURSOR\"/>" \
        "  </property>" \
        "</channel>" > "$x"
    fi
    w="$d/xfwm4.xml"
    if [ -f "$w" ] && grep -q "name=\"theme\"" "$w"; then
      sed -i "s/\(name=\"theme\" type=\"string\" value=\"\)[^\"]*/\1$THEME/" "$w"
    elif [ ! -f "$w" ]; then
      printf "%s\n" "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" \
        "<channel name=\"xfwm4\" version=\"1.0\">" \
        "  <property name=\"general\" type=\"empty\">" \
        "    <property name=\"theme\" type=\"string\" value=\"$THEME\"/>" \
        "  </property>" \
        "</channel>" > "$w"
    fi
  ' 2>/dev/null || true
}
apply_display

# Shared folder. The Mac's files show up owned by your Mac user, which the box's user isn't,
# so the box couldn't save there. bindfs maps your Mac user to the box's user. When the folder
# can be written to, the box's Downloads, Documents, Pictures, Music and Videos live inside it,
# so everything you save ends up in the shared folder on your Mac.
link_user_dirs() {   # on | off
  runuser -u agent -- env WANT="$1" /bin/sh -c '
    for d in Downloads Documents Pictures Music Videos; do
      h="$HOME/$d"; t="$HOME/Shared/$d"
      if [ "$WANT" = on ]; then
        mkdir -p "$t" || continue
        if [ -d "$h" ] && [ ! -L "$h" ]; then
          for f in "$h"/* "$h"/.[!.]*; do [ -e "$f" ] && mv -n "$f" "$t"/; done
          rmdir "$h" 2>/dev/null || continue
        fi
        [ -L "$h" ] || ln -s "$t" "$h"
      else
        [ -L "$h" ] && rm -f "$h"
        mkdir -p "$h"
      fi
    done' 2>/dev/null || true
}
setup_share() {
  SHARE="$(tr -dc 'a-z' < /run/macbox/share 2>/dev/null)"
  HU="$(tr -dc '0-9' < /run/macbox/hostuid 2>/dev/null)"
  HG="$(tr -dc '0-9' < /run/macbox/hostgid 2>/dev/null)"
  id agent >/dev/null 2>&1 || return 0
  sed -i '\#^workspace /home/agent/Shared virtiofs#d' /etc/fstab 2>/dev/null || true
  mountpoint -q /home/agent/Shared && umount -l /home/agent/Shared
  mountpoint -q /mnt/macbox-share && umount -l /mnt/macbox-share
  install -d -o agent -g agent /home/agent/Shared
  if [ -z "$SHARE" ]; then link_user_dirs off; return 0; fi
  install -d -m 0700 /mnt/macbox-share
  modprobe virtiofs 2>/dev/null || true
  if ! mount -t virtiofs workspace /mnt/macbox-share; then link_user_dirs off; return 0; fi
  if command -v bindfs >/dev/null 2>&1 && [ -n "$HU" ] && [ -n "$HG" ]; then
    AU="$(id -u agent)"; AG="$(id -g agent)"
    systemd-run --no-block --unit=macbox-share bindfs -f -o allow_other \
      --map="$HU/$AU:@$HG/@$AG" /mnt/macbox-share /home/agent/Shared 2>/dev/null || true
    i=0
    until mountpoint -q /home/agent/Shared || [ "$i" -ge 15 ]; do i=$((i+1)); sleep 1; done
  else
    # Older disk without bindfs: mount directly (saving may not be allowed there).
    umount /mnt/macbox-share 2>/dev/null
    mount -t virtiofs workspace /home/agent/Shared 2>/dev/null || true
  fi
  if [ "$SHARE" = rw ] && mountpoint -q /home/agent/Shared && runuser -u agent -- test -w /home/agent/Shared; then
    link_user_dirs on
  else
    link_user_dirs off
  fi
}
setup_share

# Mac keyboard: the Command key works like Ctrl inside the box, so Cmd+C / Cmd+V / Cmd+Z /
# Cmd+A / Cmd+F ... behave like on a Mac. The real Control key still works as Control.
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/90-macbox-keyboard.conf <<'XKB'
Section "InputClass"
    Identifier "MacBox Mac keyboard"
    MatchIsKeyboard "on"
    Option "XkbOptions" "altwin:ctrl_win"
EndSection
XKB

case "$MODE" in
  direct)
    reset
    # Admin rights only if the user switched them on for this box.
    if [ "$(tr -dc '0-9' < /run/macbox/admin 2>/dev/null)" = 1 ]; then sudo_on; else sudo_off; fi
    say "mode=direct"
    ;;

  vpn)
    reset
    chmod 600 /run/macbox/* 2>/dev/null || true
    base_rules
    # Kill switch: the only thing allowed out on the normal network is the VPN program itself,
    # talking to the VPN server (OpenVPN runs as root; WireGuard's packets carry its 0xca6c mark).
    VTYPE="$(cat /run/macbox/vpn-type 2>/dev/null)"
    if [ -f /run/macbox/vpn-endpoints ]; then
      while read -r ip port proto; do
        [ -n "$ip" ] || continue
        case "$proto" in tcp*) p=tcp ;; *) p=udp ;; esac
        if [ "$VTYPE" = wireguard ]; then
          iptables -A OUTPUT -d "$ip" -p "$p" --dport "$port" -m mark --mark 0xca6c -j ACCEPT
        else
          iptables -A OUTPUT -d "$ip" -p "$p" --dport "$port" -m owner --uid-owner 0 -j ACCEPT
        fi
      done < /run/macbox/vpn-endpoints
    fi
    iptables -A OUTPUT -o tun+ -j ACCEPT
    iptables -A OUTPUT -o wg+ -j ACCEPT
    lock_policies
    sudo_off
    systemd-run --no-block --unit=macbox-vpn /bin/sh /run/macbox/policy.sh vpn-start 2>/dev/null || true
    say "mode=vpn"
    ;;

  vpn-start)
    i=0
    while [ ! -e /dev/hvc0 ] && [ "$i" -lt 30 ]; do i=$((i+1)); sleep 1; done
    i=0
    until [ -n "$(phys_dev)" ] || [ "$i" -ge 60 ]; do i=$((i+1)); sleep 1; done
    phys_dev > /run/macbox/phys
    TYPE="$(cat /run/macbox/vpn-type 2>/dev/null)"
    case "$TYPE" in
      openvpn)
        command -v openvpn >/dev/null || { echo "MACBOX_VPN error=old-disk" > /dev/hvc0; exit 0; }
        echo "MACBOX_VPN connecting kind=openvpn" > /dev/hvc0
        exec openvpn --config /run/macbox/vpn.ovpn --script-security 2 \
          --up "/bin/sh /run/macbox/policy.sh vpn-dns" --verb 3 --suppress-timestamps > /dev/hvc0 2>&1
        ;;
      wireguard)
        command -v wg-quick >/dev/null || { echo "MACBOX_VPN error=old-disk" > /dev/hvc0; exit 0; }
        echo "MACBOX_VPN connecting kind=wireguard" > /dev/hvc0
        if ! wg-quick up /run/macbox/wg0.conf > /dev/hvc0 2>&1; then
          echo "MACBOX_VPN error=wireguard-start" > /dev/hvc0; exit 0
        fi
        # shellcheck disable=SC2046
        dns_via wg0 $(cat /run/macbox/vpn-dns 2>/dev/null)
        state=""
        while true; do
          hs="$(wg show wg0 latest-handshakes 2>/dev/null | awk '{print $2; exit}')"
          now="$(date +%s)"
          if [ -n "$hs" ] && [ "$hs" -gt 0 ] && [ $((now - hs)) -lt 180 ]; then
            [ "$state" = up ] || { echo "MACBOX_VPN connected" > /dev/hvc0; state=up; }
          else
            [ "$state" = down ] || { echo "MACBOX_VPN waiting" > /dev/hvc0; state=down; }
          fi
          sleep 5
        done
        ;;
      *)
        echo "MACBOX_VPN error=no-vpn" > /dev/hvc0
        ;;
    esac
    ;;

  vpn-dns)
    # OpenVPN "up" hook. Use the DNS servers the VPN pushes, or safe public ones.
    DEV="${dev:-$2}"
    DNS=""
    n=1
    while :; do
      eval "opt=\${foreign_option_$n:-}"
      # shellcheck disable=SC2154
      [ -n "$opt" ] || break
      case "$opt" in "dhcp-option DNS "*) DNS="$DNS ${opt#dhcp-option DNS }" ;; esac
      n=$((n+1))
    done
    [ -n "$DNS" ] || DNS="1.1.1.1 9.9.9.9"
    # shellcheck disable=SC2086
    dns_via "$DEV" $DNS
    echo "MACBOX_VPN connected" > /dev/hvc0 2>/dev/null
    exit 0
    ;;

  *)
    reset
    base_rules
    lock_policies
    sudo_off
    say "mode=locked"
    ;;
esac
exit 0
"""##
}
