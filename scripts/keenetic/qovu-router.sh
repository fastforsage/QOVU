#!/bin/sh
# QOVU Keenetic routing helper. POSIX sh / BusyBox. No package installation.
# Never changes TLS, tunnel binaries, firewall, NAT, DNS override or saved config.
umask 077
LC_ALL=C
export LC_ALL
GROUP=QOVU_AUTO
IFACE=OpkgTun0
NDMC=${QOVU_NDMC:-/bin/ndmc}
STATE=${QOVU_STATE_DIR:-/opt/var/lib/qovu-routing}
LOCK="${STATE}.lock"
DOMAIN=2ip.io
PROCROOT=${QOVU_PROC_ROOT:-/proc}
LOCKED=0
TRANSACTION=0

say() { printf '%s\n' "$*"; }
fail() { say "ERROR: $*" >&2; exit 1; }
usage() {
    cat <<'EOF'
QOVU Keenetic routing helper
  sh qovu-router.sh diagnose          Read-only report (no DNS/ping probes)
  sh qovu-router.sh dns-audit         Read-only DNS/DHCP socket ownership
  sh qovu-router.sh apply [domain]    Own group QOVU_AUTO -> OpkgTun0;
                                     request OPKG FQDN resolution
  sh qovu-router.sh status            Read-only group/interface state
  sh qovu-router.sh rollback          Remove ONLY this helper's group/rules

Default domain: 2ip.io. Existing QOVU_RAW/QOVU_TEST are never modified.
No system configuration save; no DNS override changes; no firewall changes.
Reports contain network addresses. Review before sharing; do not commit reports.
EOF
}
# ndmc sometimes returns exit 0 for a device-side error. Check both channels.
ndm() {
    OUT=$(
        unset LD_PRELOAD
        LD_LIBRARY_PATH=/lib:/usr/lib
        export LD_LIBRARY_PATH
        "$NDMC" -c "$1" 2>&1
    )
    RC=$?
    printf '%s\n' "$OUT"
    [ "$RC" -eq 0 ] || return 1
    if printf '%s\n' "$OUT" | grep -Eiq 'error\[|initialization failure|argument parse error|unknown command|command not found|system failed'; then
        return 1
    fi
    return 0
}
header() { printf '\n=== %s ===\n' "$1"; }
readrun() {
    printf '\n$'; for a do printf ' %s' "$a"; done; printf '\n'
    "$@" 2>&1
    CODE=$?
    say "[exit=$CODE]"
    return 0
}
lock() {
    mkdir -p "$(dirname "$STATE")" || fail 'Cannot create state parent'
    mkdir "$LOCK" 2>/dev/null || fail "Lock exists: $LOCK. Another run may be active; do not remove until checked."
    LOCKED=1
}
# Pending markers are written BEFORE a change: even a partial ndmc failure is
# eligible for cleanup. Never source/eval state files.
undo_one() {
    MARK=$1
    COMMAND=$2
    if [ -f "$STATE/$MARK" ]; then
        if ndm "$COMMAND"; then
            rm -f "$STATE/$MARK" || return 1
        else
            return 1
        fi
    fi
    return 0
}
undo() {
    [ -f "$STATE/owner" ] || { say 'No owned configuration to undo.'; return 0; }
    [ "$(cat "$STATE/owner")" = qovu-routing-v1 ] || { say 'Unknown state owner; refusing cleanup.'; return 1; }
    # Keep state on failure and permit a later rollback to retry.
    undo_one resolver "no opkg object-group fqdn $GROUP enable" || return 1
    undo_one route "no dns-proxy route object-group $GROUP $IFACE auto" || return 1
    undo_one group "no object-group fqdn $GROUP" || return 1
    rm -f "$STATE/domain" "$STATE/applied" "$STATE/owner"
    rmdir "$STATE" 2>/dev/null || :
    say 'Rollback complete. Existing groups, DNS override and firewall untouched.'
}
on_exit() {
    EXIT_CODE=$?
    trap - 0 INT TERM HUP
    if [ "$TRANSACTION" -eq 1 ]; then
        say 'Apply incomplete; attempting rollback of owned changes only.' >&2
        if ! undo; then
            say "Rollback incomplete. Keep $STATE and run rollback again; report device errors." >&2
        fi
    fi
    if [ "$LOCKED" -eq 1 ]; then rmdir "$LOCK" 2>/dev/null || :; fi
    exit "$EXIT_CODE"
}
trap on_exit 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

status() {
    header 'Owned domain state'
    if [ -f "$STATE/domain" ]; then cat "$STATE/domain"; else say 'No local apply state.'; fi
    header "$GROUP runtime (a static IP elsewhere is not proof of FQDN resolution)"
    ndm "show object-group fqdn $GROUP" || :
    header 'Tunnel interface (up is NOT proof of gRPC health)'
    ndm "show interface $IFACE" || :
}
dns_audit() {
    header 'QOVU DNS audit v2 — READ ONLY'
    say 'No service stops/restarts, DNS probes or configuration writes.'
    say 'A running dnsmasq may also provide DHCP; never stop it blindly.'
    header 'DNS override and DNS service configuration'
    if CONFIG=$(ndm 'show running-config'); then
        SELECTED=$(printf '%s\n' "$CONFIG" | awk '
          /^[ \t]*(no )?opkg dns-override[ \t]*$/ {print}
          /^[ \t]*(no )?service dns-proxy[ \t]*$/ {print}
          /^dns-proxy[ \t]*$/ {print}
        ')
        if [ -n "$SELECTED" ]; then printf '%s\n' "$SELECTED"; else say 'No selected explicit lines (absence is not proof of runtime state).'; fi
    else
        say 'Cannot inspect configuration; full output suppressed.'
    fi
    unset CONFIG SELECTED
    header 'DNS processes: name / PID / executable only'
    for NAME in ndnproxy dnsmasq AdGuardHome; do
        PIDS=$(pidof "$NAME" 2>/dev/null)
        if [ -z "$PIDS" ]; then say "$NAME: not found"; continue; fi
        for PID in $PIDS; do
            printf '%s pid=%s exe=' "$NAME" "$PID"
            readlink "$PROCROOT/$PID/exe" 2>/dev/null || say 'unavailable'
        done
    done
    header 'UDP listeners with process owners (may be unsupported by netstat)'
    if command -v netstat >/dev/null 2>&1; then
        readrun netstat -lnup
        header 'TCP listeners with process owners'
        readrun netstat -lntp
    fi
    header 'Kernel port 53 and DHCP port 67 sockets (hex addresses)'
    INODES=''
    for PROTO in udp udp6 tcp tcp6; do
        TABLE="$PROCROOT/net/$PROTO"
        [ -r "$TABLE" ] || continue
        ROWS=$(awk 'NR>1 && toupper($2) ~ /:(0035|0043)$/ {print "local=" $2, "state=" $4, "inode=" $10}' "$TABLE")
        if [ -n "$ROWS" ]; then printf '%s\n%s\n' "$PROTO:" "$ROWS"; fi
        IDS=$(awk 'NR>1 && toupper($2) ~ /:(0035|0043)$/ {print $10}' "$TABLE")
        INODES="$INODES $IDS"
    done
    # Normalize whitespace for exact inode membership; avoids dependence on netstat -p.
    INODES=$(printf '%s\n' "$INODES" | tr '\n' ' ')
    header 'Owners of those sockets from /proc (no command-line arguments)'
    FOUND=0
    for DIR in "$PROCROOT"/[0-9]*; do
        [ -d "$DIR/fd" ] || continue
        MATCHES=''
        for FD in "$DIR"/fd/*; do
            TARGET=$(readlink "$FD" 2>/dev/null) || continue
            case "$TARGET" in
                'socket:['*']')
                    INODE=${TARGET#socket:[}
                    INODE=${INODE%]}
                    case " $INODES " in *" $INODE "*) MATCHES="$MATCHES $INODE";; esac
                    ;;
            esac
        done
        if [ -n "$MATCHES" ]; then
            FOUND=1
            printf 'pid=%s sockets=%s name=' "${DIR##*/}" "$MATCHES"
            if [ -r "$DIR/comm" ]; then cat "$DIR/comm"; else say 'unavailable'; fi
            printf 'exe='
            readlink "$DIR/exe" 2>/dev/null || say 'unavailable'
        fi
    done
    [ "$FOUND" -eq 1 ] || say 'No owners mapped. Root/proc permissions or a process race may prevent mapping.'
    header 'Entware DNS init filenames only (not contents, not executed)'
    for FILE in /opt/etc/init.d/*; do
        [ -f "$FILE" ] || continue
        case "${FILE##*/}" in *dns*|*DNS*|*kvas*|*Kvas*|*AdGuard*) printf '%s\n' "$FILE";; esac
    done
    header 'Selected default dnsmasq bind settings (not full config)'
    FILE=/opt/etc/dnsmasq.conf
    if [ -r "$FILE" ]; then
        awk '
          /^[ \t]*#/ {next}
          /^[ \t]*(port|listen-address|interface|except-interface|bind-interfaces|bind-dynamic|conf-file|conf-dir)([ \t]*=|[ \t]*$)/ {print}
          /^[ \t]*dhcp-range[ \t]*=/ {dhcp=1}
          END {if (dhcp) print "DHCP range configured: yes (values suppressed)"}
        ' "$FILE"
    else
        say 'Default dnsmasq.conf not readable; dnsmasq may use another config.'
    fi
    say 'Included/alternate configs and command-line overrides are not read automatically.'
    header 'Interpretation'
    say 'If dnsmasq owns port 53 and ndnproxy is absent, requests bypass the native DNS process.'
    say 'That is consistent with empty FQDN groups; socket ownership must be confirmed.'
    say 'Do not kill dnsmasq or reboot as an automatic repair. Preserve working DNS/DHCP first.'
}

diagnose() {
    header 'QOVU router diagnostic v2 — READ ONLY'
    date -u
    say 'No probes, resets, writes, restarts or full running-config output.'
    say 'Contains IP/network metadata; review before sharing.'
    if ! command -v timeout >/dev/null 2>&1; then
        say 'timeout is unavailable. If a device command hangs, interrupt with Ctrl+C.'
    fi
    header 'Selected running-config lines (not full config)'
    # Capture internally; never print unrelated config or errors containing config.
    if CONFIG=$(ndm 'show running-config'); then
        printf '%s\n' "$CONFIG" | awk '
          /^[ \t]*no opkg dns-override[ \t]*$/ { print; next }
          /^[ \t]*opkg dns-override[ \t]*$/ { print; next }
          /^[ \t]*object-group fqdn QOVU_(AUTO|RAW|TEST)([ \t]|$)/ { print; next }
          /^[ \t]*(no )?opkg object-group fqdn QOVU_(AUTO|RAW|TEST)([ \t]|$)/ { print; next }
          /^[ \t]*route object-group QOVU_(AUTO|RAW|TEST)([ \t]|$)/ { print }
        '
    else
        say 'Cannot read running-config; raw output suppressed.'
    fi
    unset CONFIG
    for G in QOVU_AUTO QOVU_RAW QOVU_TEST; do
        header "FQDN group $G"
        ndm "show object-group fqdn $G" || :
    done
    header 'DNS process identities (no arguments/tokens)'
    for P in ndnproxy dnsmasq AdGuardHome; do
        printf '%s: ' "$P"
        pidof "$P" 2>/dev/null || say 'not found'
    done
    header 'UDP listeners (including port 53)'
    if command -v netstat >/dev/null 2>&1; then readrun netstat -lnu; else say 'netstat not found'; fi
    dns_audit
    status
    header 'Kernel interface / counters'
    readrun ip addr show dev opkgtun0
    for F in rx_packets tx_packets rx_bytes tx_bytes rx_errors tx_errors rx_dropped tx_dropped; do
        FILE="/sys/class/net/opkgtun0/statistics/$F"
        if [ -r "$FILE" ]; then printf '%s=' "$F"; cat "$FILE"; fi
    done
    header 'Policy routing'
    readrun ip rule show
    readrun ip route show table all
    readrun ip -6 route show table main
    header 'DNS-related NAT rules only (read-only)'
    if command -v iptables >/dev/null 2>&1; then
        iptables -t nat -S 2>&1 | grep -E -- '(^-P|--dport 53([[:space:]]|$)|--sport 53([[:space:]]|$)|DNS|dns)' || :
    fi
    header 'Result interpretation'
    say 'FQDN success requires addresses under the DOMAIN entry, not just a nonzero group total.'
    say 'No automatic verdict about tunnel security, HTTPS, LAN transit or IPv6/DNS leaks.'
}
validate_domain() {
    [ "${#DOMAIN}" -le 253 ] || fail 'Domain too long'
    case "$DOMAIN" in ''|*[!a-z0-9.-]*|.*|*.|*..*|-*|*.-*|*-.*|*-) fail 'Use a plain lowercase domain, not a URL or Markdown link';; esac
    case "$DOMAIN" in *.*) :;; *) fail 'Domain must contain a dot';; esac
    case "$DOMAIN" in *[a-z]*) :;; *) fail 'Use a domain, not a numeric IP';; esac
}
apply() {
    validate_domain
    [ "$(id -u)" = 0 ] || fail 'Run apply as root in Entware shell'
    lock
    if [ -e "$STATE" ]; then
        fail "State already exists at $STATE. Use status or rollback; apply will not overwrite it."
    fi
    CONFIG=$(ndm 'show running-config') || fail 'Cannot inspect configuration safely'
    if printf '%s\n' "$CONFIG" | grep -Eq "^[[:space:]]*object-group fqdn $GROUP([[:space:]]|$)"; then
        fail "$GROUP already exists without owned state. Refusing to modify it."
    fi
    unset CONFIG
    # Interface existence check. Runtime up/down is shown, not guessed.
    ndm "show interface $IFACE" || fail "Cannot inspect $IFACE"
    mkdir "$STATE" || fail 'Cannot create state directory'
    printf '%s\n' qovu-routing-v1 > "$STATE/owner" || fail 'Cannot record owner'
    TRANSACTION=1
    printf '%s\n' "$DOMAIN" > "$STATE/domain" || fail 'Cannot record domain'
    : > "$STATE/group" || fail 'Cannot journal group'
    ndm "object-group fqdn $GROUP" || fail 'Group creation failed'
    ndm "object-group fqdn $GROUP include $DOMAIN" || fail 'Domain insertion failed'
    : > "$STATE/route" || fail 'Cannot journal route'
    ndm "dns-proxy route object-group $GROUP $IFACE auto" || fail 'Route setup failed'
    : > "$STATE/resolver" || fail 'Cannot journal resolver'
    ndm "opkg object-group fqdn $GROUP enable" || fail 'FQDN resolver activation failed'
    : > "$STATE/applied" || fail 'Cannot record completion'
    TRANSACTION=0
    say 'Configuration commands accepted. This is NOT proof that the domain has resolved.'
    say 'Waiting 10 seconds before reading group state...'
    sleep 10
    status
    say 'Do not save the system configuration yet. Run diagnose and inspect DOMAIN addresses.'
    say 'Your pre-existing QOVU_RAW static-IP route remains untouched.'
}

[ "$#" -ge 1 ] || { usage; exit 0; }
ACTION=$1
shift
case "$ACTION" in
    apply) [ "$#" -le 1 ] || fail 'Too many arguments'; DOMAIN=${1:-2ip.io};;
    diagnose|dns-audit|status|rollback) [ "$#" -eq 0 ] || fail 'Unexpected arguments';;
    -h|--help|help) usage; exit 0;;
    *) usage; exit 2;;
esac
[ -x "$NDMC" ] || fail "ndmc is not executable: $NDMC"
case "$ACTION" in
    diagnose) diagnose;;
    dns-audit) dns_audit;;
    status) status;;
    apply) apply;;
    rollback)
        [ "$(id -u)" = 0 ] || fail 'Run rollback as root'
        lock
        undo || fail 'Rollback incomplete; state kept for retry'
        ;;
esac
