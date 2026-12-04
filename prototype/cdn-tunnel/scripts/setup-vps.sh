#!/bin/bash
# ARCHIVAL SCRIPT. Changes host forwarding/firewall and may open a public port.
# Do not run against an Internet-facing VPS before fixing authentication and TLS.
set -e
if [ "$EUID" -ne 0 ]; then
    echo "run as root"; exit 1
fi
WAN=$(ip route show default | awk '{print $5; exit}')
echo "[+] WAN interface: $WAN"
sysctl -w net.ipv4.ip_forward=1
echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-cdn.conf
iptables -t nat -C POSTROUTING -s 10.0.1.0/24 -o "$WAN" -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -s 10.0.1.0/24 -o "$WAN" -j MASQUERADE
iptables -C FORWARD -i tun-srv -o "$WAN" -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -i tun-srv -o "$WAN" -j ACCEPT
iptables -C FORWARD -i "$WAN" -o tun-srv -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -i "$WAN" -o tun-srv -m state --state RELATED,ESTABLISHED -j ACCEPT
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw allow 50051/tcp
fi
echo "[+] VPS ready. NAT: 10.0.1.0/24 -> $WAN"
