#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_SCRIPT="$SCRIPT_DIR/check_internet.sh"

if command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
    systemctl --user disable --now internet-checker.timer >/dev/null 2>&1 || true
    echo "Stopped and disabled internet-checker.timer."
fi

if command -v crontab >/dev/null 2>&1; then
    existing_cron="$(crontab -l 2>/dev/null || true)"
    if grep -Fq "$CHECK_SCRIPT" <<<"$existing_cron"; then
        printf '%s\n' "$existing_cron" | grep -Fv "$CHECK_SCRIPT" | crontab -
        echo "Removed internet checker entry from crontab."
    fi
fi

if command -v notify-send >/dev/null 2>&1; then
    notify-send "Internet Checker Stopped" "15-minute automatic checks have been disabled." >/dev/null 2>&1 || true
fi
