#!/bin/sh
# QOVU: read-only routing diagnostics. No active traffic probes.
# Reports may contain IP addresses and interface/set names. Review before sharing.
# Run as root for firewall counters: sh network.sh
umask 077
export LC_ALL=C

section() { printf '\n=== %s ===\n' "$1"; }
run() {
    printf '\n$'; for arg do printf ' %s' "$arg"; done; printf '\n'
    if command -v timeout >/dev/null 2>&1; then
        timeout 8 "$@" 2>&1
    else
        "$@" 2>&1
    fi
    result=$?
    printf '[exit=%s]\n' "$result"
    return 0
}

section 'QOVU network report v1'
printf 'READ ONLY. Contains network addresses; review before sharing.\n'
printf 'No ping, DNS queries, rule updates, flushes or connection resets.\n'
run date -u

if command -v ip >/dev/null 2>&1; then
    section 'Tunnel interface'
    run ip link show dev opkgtun0
    run ip addr show dev opkgtun0
    # Keenetic BusyBox ip may not support -s. Read Linux counters directly.
    for counter in rx_packets tx_packets rx_bytes tx_bytes rx_errors tx_errors rx_dropped tx_dropped; do
        counter_path="/sys/class/net/opkgtun0/statistics/$counter"
        if [ -r "$counter_path" ]; then
            printf '%s=' "$counter"
            cat "$counter_path"
        fi
    done
    section 'Policy routing'
    run ip rule show
    run ip route show table main
    run ip route show table 100
    run ip route show table 1001
    section 'IPv6 rules and main routes'
    run ip -6 rule show
    run ip -6 route show table main
else
    printf 'ip: not found\n'
fi

section 'Forwarding and reverse path filtering'
for path in /proc/sys/net/ipv4/ip_forward /proc/sys/net/ipv4/conf/all/rp_filter /proc/sys/net/ipv4/conf/opkgtun0/rp_filter /proc/sys/net/ipv6/conf/all/forwarding; do
    if [ -r "$path" ]; then
        printf '%s=' "$path"
        cat "$path"
    fi
done

section 'IPv4 firewall counters'
if command -v iptables >/dev/null 2>&1; then
    run iptables -t mangle -vnL
    run iptables -t nat -vnL
    run iptables -t filter -vnL FORWARD
else
    printf 'iptables: not found\n'
fi

section 'IP set names only (no members)'
if command -v ipset >/dev/null 2>&1; then
    run ipset list -name
else
    printf 'ipset: not found\n'
fi
printf '\nFinished. Empty table or missing interface errors are diagnostic results.\n'
printf 'This report does not prove end-to-end connectivity or absence of leaks.\n'
