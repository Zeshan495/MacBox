// GENERATED from image/policy/policy.sh. Keep them identical (a unit test checks this).
// The policy is delivered to the box on every start, so network fixes ship with the app.
enum PolicyScript {
    static let text = ##"""
#!/bin/sh
# MacBox network policy. Delivered by the MacBox app on every start (read-only disk) and run
# as root before networking comes up. Argument: off | direct | tor | anything else = locked.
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
sudo_off() {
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
write_torrc() {
  cat > /etc/tor/torrc <<'TORRC'
SocksPort 9050
TransPort 127.0.0.1:9040
DNSPort 127.0.0.1:9053
AutomapHostsOnResolve 1
VirtualAddrNetworkIPv4 10.192.0.0/10
ClientOnly 1
Log notice stdout
TORRC
  if [ -s /run/macbox/bridges ]; then
    echo "UseBridges 1" >> /etc/tor/torrc
    echo "ClientTransportPlugin obfs4 exec /usr/bin/obfs4proxy" >> /etc/tor/torrc
    while IFS= read -r line; do
      [ -n "$line" ] && echo "Bridge $line" >> /etc/tor/torrc
    done < /run/macbox/bridges
  fi
}

case "$MODE" in
  direct)
    reset
    sudo_on
    systemctl stop tor@default 2>/dev/null || true
    say "mode=direct"
    ;;
  tor)
    reset
    write_torrc
    TORUID="$(id -u debian-tor)"
    # Tor itself may connect out directly; everything else is forced through Tor.
    iptables -t nat -A OUTPUT -m owner --uid-owner "$TORUID" -j RETURN
    iptables -t nat -A OUTPUT -p udp --dport 53 -j REDIRECT --to-ports 9053
    iptables -t nat -A OUTPUT -p tcp --dport 53 -j REDIRECT --to-ports 9053
    iptables -t nat -A OUTPUT -o lo -j RETURN
    iptables -t nat -A OUTPUT -p tcp --syn -j REDIRECT --to-ports 9040
    base_rules
    iptables -A OUTPUT -m owner --uid-owner "$TORUID" -j ACCEPT
    lock_policies
    sudo_off
    systemctl restart --no-block tor@default
    # Stream Tor's progress to the Mac so MacBox can show "Connecting to Tor... 45%".
    systemd-run --no-block --unit=macbox-torlog /bin/sh -c \
      'while [ ! -e /dev/hvc0 ]; do sleep 1; done; exec journalctl -f -n 50 -o cat -u tor@default > /dev/hvc0' \
      2>/dev/null || true
    say "mode=tor bridges=$([ -s /run/macbox/bridges ] && echo yes || echo no)"
    ;;
  *)
    reset
    base_rules
    lock_policies
    say "mode=locked"
    ;;
esac
exit 0
"""##
}
