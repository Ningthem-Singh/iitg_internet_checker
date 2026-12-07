#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_SCRIPT="$SCRIPT_DIR/check_internet.sh"
STOP_SCRIPT="$SCRIPT_DIR/stop_checker.sh"
AUTOFILL_SCRIPT="$SCRIPT_DIR/autofill_portal.py"
CREDENTIALS_FILE="$SCRIPT_DIR/credentials.txt"
LOG_FILE="$SCRIPT_DIR/internet_check.log"

if [[ ! -f "$CREDENTIALS_FILE" ]]; then
    echo "Error: credentials.txt is missing. Create it with username= and password= entries before running this script." >&2
    exit 1
fi

chmod +x "$CHECK_SCRIPT" "$SCRIPT_DIR/click_me.sh"
if [[ -f "$STOP_SCRIPT" ]]; then
    chmod +x "$STOP_SCRIPT"
fi
if [[ -f "$AUTOFILL_SCRIPT" ]]; then
    chmod +x "$AUTOFILL_SCRIPT"
fi
if [[ -f "$CREDENTIALS_FILE" ]]; then
    chmod 600 "$CREDENTIALS_FILE"
fi

setup_systemd_timer() {
    local systemd_user_dir="$HOME/.config/systemd/user"
    mkdir -p "$systemd_user_dir"

    cat > "$systemd_user_dir/internet-checker.service" <<EOF
[Unit]
Description=Check internet connectivity
After=network-online.target

[Service]
Type=oneshot
KillMode=process
ExecStart="$CHECK_SCRIPT"
EOF

    cat > "$systemd_user_dir/internet-checker.timer" <<EOF
[Unit]
Description=Run internet connectivity check every 15 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=15min
AccuracySec=1min
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl --user daemon-reload
    systemctl --user enable --now internet-checker.timer
    systemctl --user start internet-checker.service

    echo "Systemd user timer enabled and started (every 15 minutes)."
    systemctl --user list-timers internet-checker.timer --no-pager
}

setup_cron_fallback() {
    local cron_cmd="*/15 * * * * \"$CHECK_SCRIPT\""
    local existing_cron=""
    existing_cron="$(crontab -l 2>/dev/null || true)"

    if ! grep -Fq "$CHECK_SCRIPT" <<<"$existing_cron"; then
        {
            printf '%s\n' "$existing_cron" | sed '/^$/d'
            printf '%s\n' "$cron_cmd"
        } | crontab -
    fi

    "$CHECK_SCRIPT"
    echo "Cron job configured (every 15 minutes) and initial check completed."
}

if command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
    setup_systemd_timer
elif command -v crontab >/dev/null 2>&1; then
    setup_cron_fallback
else
    echo "Error: Neither systemd --user nor crontab is available." >&2
    exit 1
fi

echo ""
echo "Latest log entry:"
tail -n 1 "$LOG_FILE"

if command -v notify-send >/dev/null 2>&1; then
    notify-send "Internet Checker Active" "Checking every 15 minutes. Log: $LOG_FILE" >/dev/null 2>&1 || true
fi
