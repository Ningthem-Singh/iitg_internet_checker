#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="$SCRIPT_DIR/internet_check.log"
AUTOFILL_SCRIPT="$SCRIPT_DIR/autofill_portal.py"
TIMESTAMP="$(date '+%Y-%m-%d %H:%M:%S')"
PORTAL_CHECK_URL="http://detectportal.firefox.com/success.txt"

if [[ ! -f "$SCRIPT_DIR/credentials.txt" ]]; then
    message="[$TIMESTAMP] ERROR: credentials.txt is missing. Create it with username= and password= entries."
    echo "$message" >&2
    echo "$message" >> "$LOG_FILE"
    exit 1
fi

check_internet() {
    if command -v curl >/dev/null 2>&1; then
        local resp http_code body
        resp="$(curl -sS --max-time 5 -w "\n%{http_code}" "$PORTAL_CHECK_URL" 2>/dev/null || true)"
        http_code="$(printf '%s\n' "$resp" | tail -n 1)"
        body="$(printf '%s\n' "$resp" | sed '$d' | tr -d '\r\n')"
        [[ "$http_code" == "200" && "$body" == "success" ]]
        return
    fi

    if command -v ping >/dev/null 2>&1; then
        ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1
        return
    fi

    return 1
}

get_portal_url() {
    local redirect_url=""
    if command -v curl >/dev/null 2>&1; then
        redirect_url="$(curl -s -I --max-time 5 "$PORTAL_CHECK_URL" 2>/dev/null \
            | awk 'tolower($1) == "location:" { sub(/\r$/, "", $2); print $2; exit }' || true)"
    fi

    if [[ -n "$redirect_url" ]]; then
        printf '%s\n' "$redirect_url"
    else
        printf '%s\n' "$PORTAL_CHECK_URL"
    fi
}

open_portal_in_firefox() {
    local portal_url="$1"

    export DISPLAY="${DISPLAY:-:0}"
    if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]] && [[ -S "/run/user/$(id -u)/bus" ]]; then
        export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
    fi

    if [[ -f "$AUTOFILL_SCRIPT" ]] && command -v python3 >/dev/null 2>&1; then
        nohup setsid python3 "$AUTOFILL_SCRIPT" "$portal_url" >/dev/null 2>&1 < /dev/null &
    elif command -v firefox >/dev/null 2>&1; then
        nohup setsid firefox --new-tab "$portal_url" >/dev/null 2>&1 < /dev/null &
    else
        echo "[$TIMESTAMP] WARN: neither python3/autofill_portal.py nor firefox available" >> "$LOG_FILE"
    fi
}

if check_internet; then
    echo "[$TIMESTAMP] ONLINE" >> "$LOG_FILE"
else
    PORTAL_URL="$(get_portal_url)"
    echo "[$TIMESTAMP] OFFLINE -> Opening Firefox ($PORTAL_URL)" >> "$LOG_FILE"

    if command -v notify-send >/dev/null 2>&1; then
        notify-send -u critical "Internet Check" "No internet connection. Opening Firefox for Agnigarh login ($TIMESTAMP)" >/dev/null 2>&1 || true
    fi

    open_portal_in_firefox "$PORTAL_URL"
fi
