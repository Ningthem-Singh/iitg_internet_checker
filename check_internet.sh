#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CREDENTIALS_FILE="$SCRIPT_DIR/credentials.txt"
LOG_FILE="$SCRIPT_DIR/internet_check.log"
KEEPALIVE_FILE="$SCRIPT_DIR/.keepalive_url"
MODE_FILE="$SCRIPT_DIR/.checker_mode"
TIMESTAMP="$(date '+%Y-%m-%d %H:%M:%S')"
PORTAL_CHECK_URL="http://detectportal.firefox.com/success.txt"

if [[ ! -f "$CREDENTIALS_FILE" ]]; then
    message="[$TIMESTAMP] ERROR: credentials.txt is missing. Create it with username= and password= entries."
    echo "$message" >&2
    echo "$message" >> "$LOG_FILE"
    exit 1
fi

MODE="curl"
if [[ -f "$MODE_FILE" ]]; then
    loaded_mode="$(awk -F= '$1 == "MODE" { gsub(/[[:space:]]/, "", $2); print tolower($2); exit }' "$MODE_FILE" 2>/dev/null || true)"
    case "$loaded_mode" in
        curl|firefox) MODE="$loaded_mode" ;;
    esac
fi

LOG_PRUNED=0

prune_old_logs() {
    [[ -f "$LOG_FILE" ]] || return 0
    local cutoff tmp_log
    cutoff="$(date -d '30 days ago' '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
    [[ -n "$cutoff" ]] || return 0

    tmp_log="$(mktemp "$SCRIPT_DIR/.internet_check.log.XXXXXX")"
    if awk -v cutoff="$cutoff" '
        /^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\]/ {
            ts = substr($0, 2, 19)
            keep = (ts >= cutoff)
        }
        keep
    ' "$LOG_FILE" > "$tmp_log"; then
        mv -f "$tmp_log" "$LOG_FILE"
    else
        rm -f "$tmp_log"
    fi
}

log_msg() {
    if [[ "$LOG_PRUNED" == "0" ]]; then
        prune_old_logs
        LOG_PRUNED=1
    fi
    printf '[%s] %s\n' "$TIMESTAMP" "$1" >> "$LOG_FILE"
}

export_gui_env() {
    local uid
    uid="$(id -u)"
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$uid}"
    export DISPLAY="${DISPLAY:-:0}"
    if [[ -z "${WAYLAND_DISPLAY:-}" ]] && [[ -S "$XDG_RUNTIME_DIR/wayland-0" ]]; then
        export WAYLAND_DISPLAY="wayland-0"
    fi
    if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]] && [[ -S "$XDG_RUNTIME_DIR/bus" ]]; then
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
    fi
}

notify_user() {
    local urgency="$1"
    local title="$2"
    local body="$3"

    export_gui_env

    if command -v notify-send >/dev/null 2>&1; then
        notify-send -u "$urgency" "$title" "$body" >/dev/null 2>&1 || true
    fi
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

read_credentials() {
    local line key val
    USERNAME=""
    PASSWORD=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="$(trim "$line")"
        [[ -z "$line" || "$line" == \#* || "$line" != *=* ]] && continue
        key="$(trim "${line%%=*}")"
        key="${key,,}"
        val="$(trim "${line#*=}")"
        case "$key" in
            username) USERNAME="$val" ;;
            password) PASSWORD="$val" ;;
        esac
    done < "$CREDENTIALS_FILE"

    if [[ -z "$USERNAME" || -z "$PASSWORD" ]]; then
        log_msg "ERROR: Both username and password must be set in credentials.txt"
        return 1
    fi
}

curl_escape_cfg() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

check_internet() {
    local resp http_code body
    resp="$(curl -sS --max-time 5 -w "\n%{http_code}" "$PORTAL_CHECK_URL" 2>/dev/null || true)"
    http_code="$(printf '%s\n' "$resp" | tail -n 1)"
    body="$(printf '%s\n' "$resp" | sed '$d' | tr -d '\r\n')"
    [[ "$http_code" == "200" && "$body" == "success" ]]
}

save_keepalive_url() {
    local url="$1"
    if [[ -n "$url" ]]; then
        umask 077
        printf '%s\n' "$url" > "$KEEPALIVE_FILE"
        chmod 600 "$KEEPALIVE_FILE"
    fi
}

extract_keepalive_url() {
    grep -oE 'https?://[^"'\''<>[:space:]]+/keepalive\?[^"'\''<>[:space:]]+' | head -n 1 || true
}

refresh_keepalive() {
    [[ -f "$KEEPALIVE_FILE" ]] || return 0

    local saved_url resp next_url
    saved_url="$(tr -d '\r\n' < "$KEEPALIVE_FILE" 2>/dev/null || true)"
    [[ -n "$saved_url" ]] || return 0

    resp="$(curl -sS --max-time 5 "$saved_url" 2>/dev/null || true)"
    next_url="$(printf '%s\n' "$resp" | extract_keepalive_url)"
    if [[ -n "$next_url" ]]; then
        save_keepalive_url "$next_url"
    elif grep -qiE 'fgtauth|User Authentication Required|type="password"' <<<"$resp"; then
        rm -f "$KEEPALIVE_FILE"
    fi
}

discover_portal_url() {
    local probe loc body js_url
    probe="$(curl -sS -i --max-time 5 "$PORTAL_CHECK_URL" 2>/dev/null || true)"

    loc="$(printf '%s\n' "$probe" | awk 'BEGIN{IGNORECASE=1} /^Location:[[:space:]]*/ { sub(/^Location:[[:space:]]*/, ""); sub(/\r$/, ""); print; exit }')"
    if [[ -n "$loc" ]]; then
        printf '%s\n' "$loc"
        return 0
    fi

    body="$(printf '%s\n' "$probe" | sed '1,/^\r*$/d')"
    js_url="$(printf '%s\n' "$body" | grep -oE 'https?://[^"'\''<>[:space:]]+/fgtauth\?[^"'\''<>[:space:]]+' | head -n 1 || true)"
    if [[ -z "$js_url" ]]; then
        js_url="$(printf '%s\n' "$body" | grep -oE 'https?://[^"'\''<>[:space:]]+' | head -n 1 || true)"
    fi
    if [[ -n "$js_url" ]]; then
        printf '%s\n' "$js_url"
        return 0
    fi

    return 1
}

resolve_action_url() {
    local base_url="$1"
    local action="$2"
    local origin

    if [[ "$action" =~ ^https?:// ]]; then
        printf '%s\n' "$action"
        return 0
    fi

    origin="$(printf '%s\n' "$base_url" | sed -E 's#^(https?://[^/]+).*#\1#')"
    if [[ -z "$action" || "$action" == "/" ]]; then
        printf '%s/\n' "$origin"
    elif [[ "$action" == /* ]]; then
        printf '%s%s\n' "$origin" "$action"
    else
        printf '%s/%s\n' "$origin" "$action"
    fi
}

extract_attr_for_input() {
    local html="$1"
    local input_name="$2"
    printf '%s' "$html" \
        | tr '\r\n' ' ' \
        | grep -oE "<input[^>]*name=[\"']${input_name}[\"'][^>]*>" \
        | head -n 1 \
        | sed -nE "s/.*value=[\"']([^\"']*)[\"'].*/\1/p"
}

login_captive_portal_curl() {
    local portal_url="$1"
    local login_html form_action post_url magic redir post_resp keepalive_url

    read_credentials || return 1

    login_html="$(curl -sS -L --max-time 10 "$portal_url" 2>/dev/null || true)"
    if [[ -z "$login_html" ]]; then
        log_msg "OFFLINE (curl) -> Failed to fetch portal page ($portal_url)"
        return 1
    fi

    form_action="$(printf '%s' "$login_html" | tr '\r\n' ' ' | grep -oE '<form[^>]*>' | head -n 1 | sed -nE "s/.*action=[\"']([^\"']*)[\"'].*/\1/Ip" || true)"
    post_url="$(resolve_action_url "$portal_url" "${form_action:-/}")"

    magic="$(extract_attr_for_input "$login_html" "magic")"
    if [[ -z "$magic" && "$portal_url" == *\?* ]]; then
        magic="${portal_url#*\?}"
        magic="${magic%%&*}"
    fi

    redir="$(extract_attr_for_input "$login_html" "4Tredir")"
    redir="${redir:-$PORTAL_CHECK_URL}"

    if [[ -z "$magic" ]]; then
        log_msg "OFFLINE (curl) -> No FortiGate login form found at $portal_url"
        return 1
    fi

    post_resp="$(
        {
            printf 'url = "%s"\n' "$(curl_escape_cfg "$post_url")"
            printf 'data-urlencode = "4Tredir=%s"\n' "$(curl_escape_cfg "$redir")"
            printf 'data-urlencode = "magic=%s"\n' "$(curl_escape_cfg "$magic")"
            printf 'data-urlencode = "username=%s"\n' "$(curl_escape_cfg "$USERNAME")"
            printf 'data-urlencode = "password=%s"\n' "$(curl_escape_cfg "$PASSWORD")"
        } | curl -sS -L --max-time 10 -K - 2>/dev/null || true
    )"

    keepalive_url="$(printf '%s\n' "$post_resp" | extract_keepalive_url)"
    if [[ -n "$keepalive_url" ]]; then
        save_keepalive_url "$keepalive_url"
    fi

    if check_internet; then
        log_msg "OFFLINE (curl) -> Logged into Agnigarh headlessly ($post_url)"
        notify_user normal "Internet Check" "Agnigarh re-authenticated headlessly via curl ($TIMESTAMP)"
        return 0
    fi

    log_msg "OFFLINE (curl) -> Headless login attempt failed ($portal_url)"
    notify_user critical "Internet Check" "No internet connection and headless Agnigarh login failed ($TIMESTAMP)"
    return 1
}

is_firefox_running() {
    local uid
    uid="$(id -u)"
    ps -u "$uid" -o args= 2>/dev/null | awk '
        /firefox/ && !/-contentproc/ && !/crashhelper/ && !/click_me\.sh/ && !/check_internet\.sh/ && !/awk/ {
            found=1; exit
        }
        END { exit (found ? 0 : 1) }
    '
}

open_portal_in_existing_firefox_tab() {
    local portal_url="$1"

    export_gui_env

    if ! command -v firefox >/dev/null 2>&1; then
        log_msg "OFFLINE (firefox) -> firefox binary not found in PATH"
        notify_user critical "Internet Check" "No internet connection and firefox was not found ($TIMESTAMP)"
        return 1
    fi

    if is_firefox_running; then
        nohup setsid firefox --new-tab "$portal_url" >/dev/null 2>&1 < /dev/null &
        log_msg "OFFLINE (firefox) -> Opened portal in new tab ($portal_url)"
        notify_user critical "Internet Check" "No internet connection. Opened Agnigarh in a new Firefox tab ($TIMESTAMP)"
    else
        nohup setsid firefox "$portal_url" >/dev/null 2>&1 < /dev/null &
        log_msg "OFFLINE (firefox) -> Firefox was not running; started Firefox ($portal_url)"
        notify_user critical "Internet Check" "No internet connection. Started Firefox for Agnigarh login ($TIMESTAMP)"
    fi
}

if ! command -v curl >/dev/null 2>&1; then
    log_msg "ERROR: curl is required for internet check."
    exit 1
fi

if [[ "$MODE" == "curl" ]]; then
    refresh_keepalive
fi

if check_internet; then
    log_msg "ONLINE (mode: $MODE)"
    exit 0
fi

if [[ "$MODE" == "firefox" ]]; then
    PORTAL_URL="$(discover_portal_url || printf '%s\n' "$PORTAL_CHECK_URL")"
    open_portal_in_existing_firefox_tab "$PORTAL_URL" || true
else
    if PORTAL_URL="$(discover_portal_url)"; then
        login_captive_portal_curl "$PORTAL_URL" || true
    else
        log_msg "OFFLINE (curl) -> No internet connection and no captive portal redirect detected"
        notify_user critical "Internet Check" "No internet connection and no captive portal detected ($TIMESTAMP)"
    fi
fi
