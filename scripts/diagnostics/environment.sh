#!/bin/sh
# QOVU: read-only Keenetic/Entware environment diagnostics.
# Run with: sh environment.sh
# Writes only to stdout. Review the report before sharing it.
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

section 'QOVU environment report v1'
printf 'Read-only; no routes, firewall rules or configuration are changed.\n'
run date -u
run uname -srm
run id -u
run free
run df -h /opt /tmp

section 'Entware architecture'
if command -v opkg >/dev/null 2>&1; then
    run opkg print-architecture
else
    printf 'opkg: not found\n'
fi

section 'Command availability'
for name in sh ndmc opkg curl wget timeout ip iptables ipset mndwd git; do
    printf '%s: ' "$name"
    command -v "$name" 2>/dev/null || printf 'not found\n'
done

section 'NDM integration'
run ls -l /var/run/ndm.core.socket
printf 'PATH=%s\n' "$PATH"
printf 'LD_LIBRARY_PATH=%s\n' "${LD_LIBRARY_PATH-}"
# Do not print LD_PRELOAD: its contents are unnecessary for this report.
if [ -n "${LD_PRELOAD-}" ]; then printf 'LD_PRELOAD: set\n'; else printf 'LD_PRELOAD: unset\n'; fi

if command -v ndmc >/dev/null 2>&1; then
    section 'NDM version (selected fields only, clean library environment)'
    # A subshell leaves the caller environment unchanged. No full configuration,
    # serial number or complete version output is printed.
    (
        unset LD_LIBRARY_PATH LD_PRELOAD
        if command -v timeout >/dev/null 2>&1; then
            output=$(timeout 8 ndmc -c 'show version' 2>&1)
        else
            output=$(ndmc -c 'show version' 2>&1)
        fi
        result=$?
        printf '%s\n' "$output" | awk '
            /^[[:space:]]*(release|title|model|architecture|manufacturer|hw_id):/ { print; next }
            /initialization failure|system failed|not found|Permission denied/ { print }
        '
        printf '[ndmc exit=%s; other output omitted]\n' "$result"
    )
fi

section 'mndw installation'
run ls -ld /opt/etc/mndw.conf /opt/etc/init.d/S70mndwd
if [ -r /opt/var/lib/mndw/frontend-port ]; then
    printf 'mndw frontend port: '
    head -n 1 /opt/var/lib/mndw/frontend-port
else
    printf 'mndw frontend-port file not found\n'
fi

section 'Local RCI availability (HTTP status only)'
if command -v curl >/dev/null 2>&1; then
    run curl --noproxy '*' -sS -o /dev/null -w 'HTTP %{http_code}\n' --connect-timeout 2 --max-time 4 http://127.0.0.1:79/rci/show/version
else
    printf 'curl absent; request skipped\n'
fi
printf '\nFinished. No package installation or service restart was performed.\n'
