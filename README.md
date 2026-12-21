# Internet Checker & Agnigarh Auto-Login

This directory automates checking your internet connection and keeping your IITG Agnigarh captive portal session active, with a modal chooser for **two modes**:

- **Case A (`firefox` — New Tab):** Opens the portal URL as a **new tab in your existing Firefox window** (never launches a second separate Firefox window/profile).
- **Case B (`curl` — Headless Memory Saver):** Checks connectivity, submits the FortiGate (`fgtauth`) login form, and refreshes the `keepalive` URL completely via `curl` with **zero Firefox memory overhead**.

---

## Files in This Folder

| File | Purpose |
| :--- | :--- |
| `click_me.sh` | Interactive modal chooser & setup script (`zenity` GUI modal by default, or `whiptail`/terminal menu with `--terminal`). Configures the timer for Case A or Case B and runs an immediate check. |
| `check_internet.sh` | Reads `.checker_mode` and runs either Case A (`firefox --new-tab`) or Case B (headless `curl` login + keepalive). |
| `credentials.txt` | Local-only credential file (`chmod 600`) storing your Agnigarh `username` and `password`. |
| `.checker_mode` | Local-only state file (`chmod 600`) storing `MODE=curl` or `MODE=firefox`. |
| `.keepalive_url` | Local-only state file (`chmod 600`) storing the active Agnigarh `keepalive` URL in `curl` mode. |
| `stop_checker.sh` | Stops and disables the automatic check timer. |
| `internet_check.log` | Timestamped log of `ONLINE` / `OFFLINE` check results (never records credentials). |

---

## Usage

Run the modal chooser from a terminal or file manager:
```bash
./click_me.sh
```

Or select directly via CLI flags:
```bash
./click_me.sh --terminal   # Terminal modal dialog (whiptail) / menu
./click_me.sh --firefox    # Switch directly to Case A (Firefox new tab)
./click_me.sh --curl       # Switch directly to Case B (Headless curl)
./stop_checker.sh          # Stop automatic checks
```
