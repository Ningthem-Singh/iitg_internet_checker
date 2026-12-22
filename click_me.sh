#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_SCRIPT="$SCRIPT_DIR/check_internet.sh"
STOP_SCRIPT="$SCRIPT_DIR/stop_checker.sh"
CREDENTIALS_FILE="$SCRIPT_DIR/credentials.txt"
LOG_FILE="$SCRIPT_DIR/internet_check.log"
MODE_FILE="$SCRIPT_DIR/.checker_mode"
KEEPALIVE_FILE="$SCRIPT_DIR/.keepalive_url"

if [[ ! -f "$CREDENTIALS_FILE" ]]; then
    echo "Error: credentials.txt is missing. Create it with username= and password= entries before running this script." >&2
    exit 1
fi

chmod +x "$CHECK_SCRIPT" "$SCRIPT_DIR/click_me.sh"
if [[ -f "$STOP_SCRIPT" ]]; then
    chmod +x "$STOP_SCRIPT"
fi
chmod 600 "$CREDENTIALS_FILE"

CURRENT_MODE="curl"
if [[ -f "$MODE_FILE" ]]; then
    loaded_mode="$(awk -F= '$1 == "MODE" { gsub(/[[:space:]]/, "", $2); print tolower($2); exit }' "$MODE_FILE" 2>/dev/null || true)"
    case "$loaded_mode" in
        curl|firefox) CURRENT_MODE="$loaded_mode" ;;
    esac
fi

SELECTED_MODE=""
FORCE_TERMINAL=false

for arg in "$@"; do
    case "$arg" in
        --firefox|-a|-A)
            SELECTED_MODE="firefox"
            ;;
        --curl|-b|-B)
            SELECTED_MODE="curl"
            ;;
        --terminal|-t)
            FORCE_TERMINAL=true
            ;;
        --help|-h)
            cat <<'EOF'
Usage: ./click_me.sh [OPTION]
  (no args)     Show modal window to choose Case A (Firefox new tab) or Case B (curl headless)
  --firefox     Select Case A: Firefox new tab (in existing window)
  --curl        Select Case B: Headless curl (no Firefox, saves memory)
  --terminal    Force terminal modal/menu instead of GUI dialog
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $arg (use --help for usage)" >&2
            exit 1
            ;;
    esac
done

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

choose_mode_gui() {
    local sel_a="FALSE" sel_b="TRUE"
    if [[ "$CURRENT_MODE" == "firefox" ]]; then
        sel_a="TRUE"
        sel_b="FALSE"
    fi

    zenity --list --radiolist \
        --title="Internet Checker — Select Mode" \
        --text="Choose how the internet check should run when offline or keeping Agnigarh active:" \
        --width=840 \
        --height=340 \
        --column="Select" \
        --column="Case" \
        --column="Mode" \
        --column="Description" \
        --hide-column=2 \
        --print-column=2 \
        "$sel_a" "firefox" "Case A: Firefox (New Tab)" "Uses existing Firefox tab (starts Firefox if closed)" \
        "$sel_b" "curl" "Case B: Headless curl (Low Memory)" "Background check, login & keepalive via curl (no Firefox)"
}

choose_mode_terminal() {
    if command -v whiptail >/dev/null 2>&1 && [[ -t 0 && -t 1 ]]; then
        local on_a="OFF" on_b="ON"
        if [[ "$CURRENT_MODE" == "firefox" ]]; then
            on_a="ON"
            on_b="OFF"
        fi
        whiptail --title "Internet Checker — Select Mode" \
            --radiolist "Choose how the internet check should run (Space to select, Enter to confirm):" \
            14 78 2 \
            "firefox" "Case A: Firefox new tab in existing window" "$on_a" \
            "curl" "Case B: Headless curl (no Firefox, saves memory)" "$on_b" \
            3>&1 1>&2 2>&3
        return
    fi

    if [[ ! -t 0 ]]; then
        return 2
    fi

    {
        echo "============================================================"
        echo "  Internet Checker — Select Mode (Current: $CURRENT_MODE)"
        echo "============================================================"
        echo "  1) Case A: Firefox (New Tab) — open in a new tab of existing Firefox"
        echo "  2) Case B: Headless curl     — no Firefox, saves memory (recommended)"
        echo ""
    } >&2
    local choice
    read -r -p "Enter choice [1-2] (or q to cancel): " choice
    case "$choice" in
        1|a|A) printf 'firefox\n' ;;
        2|b|B) printf 'curl\n' ;;
        *) return 1 ;;
    esac
}

if [[ -z "$SELECTED_MODE" ]]; then
    gui_attempted=false
    gui_rc=0

    if [[ "$FORCE_TERMINAL" == false ]] \
        && command -v zenity >/dev/null 2>&1 \
        && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
        gui_attempted=true
        SELECTED_MODE="$(choose_mode_gui 2>/dev/null)" || gui_rc=$?
    fi

    # Only treat exit 1 / 5 (Cancel or closed dialog) as explicit cancel;
    # if GUI failed (rc >= 2) or wasn't available, fall back to terminal chooser.
    if [[ "$gui_attempted" == false || ( "$gui_rc" -ne 0 && "$gui_rc" -ne 1 && "$gui_rc" -ne 5 ) ]]; then
        term_rc=0
        SELECTED_MODE="$(choose_mode_terminal)" || term_rc=$?
        if [[ "$term_rc" -eq 2 && -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
            # Launched without a terminal (e.g., double-clicked in file manager without zenity)
            for term_bin in gnome-terminal kgx konsole xfce4-terminal terminator xterm; do
                if command -v "$term_bin" >/dev/null 2>&1; then
                    case "$term_bin" in
                        gnome-terminal) exec "$term_bin" -- "$SCRIPT_DIR/click_me.sh" --terminal ;;
                        *) exec "$term_bin" -e "$SCRIPT_DIR/click_me.sh --terminal" ;;
                    esac
                fi
            done
            if command -v notify-send >/dev/null 2>&1; then
                notify-send -u critical "Internet Checker" "Run $SCRIPT_DIR/click_me.sh from a terminal (zenity not installed)." >/dev/null 2>&1 || true
            fi
            echo "Error: No GUI dialog (zenity) or interactive terminal available." >&2
            exit 1
        fi
    fi
fi

if [[ "$SELECTED_MODE" != "firefox" && "$SELECTED_MODE" != "curl" ]]; then
    echo "Cancelled. No changes made."
    exit 0
fi

umask 077
printf 'MODE=%s\n' "$SELECTED_MODE" > "$MODE_FILE"
chmod 600 "$MODE_FILE"

if [[ "$SELECTED_MODE" == "firefox" ]]; then
    rm -f "$KEEPALIVE_FILE"
    TIMER_SEC="15min"
    TIMER_ACCURACY="1min"
    CRON_EXPR="*/15 * * * *"
    MODE_LABEL="Case A: Firefox (New Tab in existing window)"
else
    TIMER_SEC="150s"
    TIMER_ACCURACY="5s"
    CRON_EXPR="*/3 * * * *"
    MODE_LABEL="Case B: Headless curl (No Firefox / Memory Saver)"
fi

setup_systemd_timer() {
    local systemd_user_dir="$HOME/.config/systemd/user"
    mkdir -p "$systemd_user_dir"

    cat > "$systemd_user_dir/internet-checker.service" <<EOF
[Unit]
Description=Check internet connectivity ($MODE_LABEL)
After=network-online.target

[Service]
Type=oneshot
KillMode=process
ExecStart="$CHECK_SCRIPT"
EOF

    cat > "$systemd_user_dir/internet-checker.timer" <<EOF
[Unit]
Description=Run internet connectivity check ($MODE_LABEL)

[Timer]
OnBootSec=1min
OnUnitActiveSec=$TIMER_SEC
AccuracySec=$TIMER_ACCURACY
Persistent=true

[Install]
WantedBy=timers.target
EOF

    if command -v restorecon >/dev/null 2>&1; then
        restorecon -RF "$SCRIPT_DIR" "$systemd_user_dir" >/dev/null 2>&1 || true
    fi

    systemctl --user daemon-reload
    systemctl --user enable --now internet-checker.timer
    if ! systemctl --user start internet-checker.service; then
        echo "Warning: internet-checker.service reported an error. Recent logs:" >&2
        journalctl --user -u internet-checker.service -n 10 --no-pager >&2 || true
        "$CHECK_SCRIPT" || true
    fi

    echo "Selected: $MODE_LABEL"
    echo "Systemd user timer enabled and started (interval: $TIMER_SEC)."
    systemctl --user list-timers internet-checker.timer --no-pager 2>/dev/null \
        || systemctl --user list-timers --no-pager 2>/dev/null \
        || true
}

setup_cron_fallback() {
    local cron_cmd="$CRON_EXPR \"$CHECK_SCRIPT\""
    local existing_cron=""
    existing_cron="$(crontab -l 2>/dev/null || true)"

    {
        printf '%s\n' "$existing_cron" | grep -Fv "$CHECK_SCRIPT" | sed '/^$/d' || true
        printf '%s\n' "$cron_cmd"
    } | crontab -

    "$CHECK_SCRIPT"
    echo "Selected: $MODE_LABEL"
    echo "Cron job configured ($CRON_EXPR) and initial check completed."
}

if [[ "$SELECTED_MODE" == "firefox" ]] && command -v firefox >/dev/null 2>&1; then
    if ! is_firefox_running; then
        echo "Firefox is not running; starting Firefox..."
        nohup setsid firefox >/dev/null 2>&1 < /dev/null &
        for _ in {1..20}; do
            is_firefox_running && break
            sleep 0.5
        done
    fi
fi

if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
    setup_systemd_timer
elif command -v crontab >/dev/null 2>&1; then
    setup_cron_fallback
else
    echo "Error: Neither systemd --user nor crontab is available." >&2
    exit 1
fi

echo ""
echo "Latest log entry:"
if [[ -f "$LOG_FILE" ]]; then
    tail -n 1 "$LOG_FILE"
else
    echo "(no log entries yet)"
fi

if command -v notify-send >/dev/null 2>&1; then
    notify-send "Internet Checker Active" "$MODE_LABEL (interval: $TIMER_SEC)" >/dev/null 2>&1 || true
fi
