# Internet Checker & Agnigarh Auto-Login

This directory automates checking your internet connection every 15 minutes and, when disconnected or logged out of the Agnigarh captive portal, opens Firefox, fills in your login form, and clicks **LOGIN** automatically.

---

## Files in This Folder

| File | Purpose |
| :--- | :--- |
| `click_me.sh` | One-click setup & launcher. Sets file permissions, registers the 15-minute background timer, and runs an immediate check. |
| `check_internet.sh` | Checks whether real internet access is working and triggers Firefox auto-login when offline or behind the captive portal. |
| `autofill_portal.py` | Launches/reuses an isolated Firefox session (`ff_profile/`) via Marionette, fills in the login form, and clicks **LOGIN**. |
| `credentials.txt` | Local-only credential file (`chmod 600`) storing your Agnigarh `username` and `password`. |
| `stop_checker.sh` | Stops and disables the 15-minute automatic check timer. |
| `internet_check.log` | Timestamped log of `ONLINE` / `OFFLINE` check results (never records credentials). |
| `ff_profile/` | Dedicated Firefox profile with telemetry, sync, password manager, and Safe Browsing disabled. |

---

## How the Shell Scripts Work

### 1. Setup & Scheduling (`click_me.sh`)
When you run `./click_me.sh`:
1. **Checks for `credentials.txt` first.** If it is missing, the script prints an error and exits; create the file with `username=` and `password=` entries before running it. When present, it locks down `credentials.txt` (`chmod 600`, readable/writable only by your Linux user) and fixes script permissions (`chmod +x`).
2. **Creates a `systemd --user` service and timer** in `~/.config/systemd/user/`:
   - `internet-checker.service` (`Type=oneshot`, `KillMode=process`) runs `check_internet.sh`. Using `KillMode=process` ensures Firefox stays open after `check_internet.sh` exits.
   - `internet-checker.timer` (`OnBootSec=1min`, `OnUnitActiveSec=15min`, `Persistent=true`) runs the check 1 minute after login/boot and every **15 minutes** afterward.
   - *(If `systemd --user` is unavailable, `click_me.sh` falls back to adding a `*/15 * * * *` `crontab` entry.)*
3. **Runs an immediate check** and shows a desktop notification (`notify-send`) plus the latest log line.

### 2. Connectivity Detection (`check_internet.sh`)
Every 15 minutes, `check_internet.sh`:
1. Requests `http://detectportal.firefox.com/success.txt` with `curl` (5-second timeout).
2. Verifies **both** that the HTTP status is `200` and the response body is literally `success`:
   - Captive portals often return HTTP `200` with an HTML login page or `302` redirect—checking the exact body ensures a captive portal is never mistaken for real internet access.
   - This check also avoids contacting Google servers (`gstatic.com`).
3. **If ONLINE:** Appends `[YYYY-MM-DD HH:MM:SS] ONLINE` to `internet_check.log`.
4. **If OFFLINE / Captive Portal:**
   - Probes `http://detectportal.firefox.com/success.txt` headers for a `Location:` redirect URL (falling back to the portal trigger URL so Firefox follows any HTML/JS redirect to Agnigarh).
   - Appends `[YYYY-MM-DD HH:MM:SS] OFFLINE -> Opening Firefox (<url>)` to `internet_check.log`.
   - Shows a critical desktop alert via `notify-send`.
   - Starts `autofill_portal.py` in the background (`nohup setsid ... &`).

### 3. Browser Automation (`autofill_portal.py`)
1. Reads `username` and `password` in memory from `credentials.txt`.
2. Ensures `ff_profile/user.js` has privacy protections enabled:
   - `signon.rememberSignons = false` and `signon.autofillForms = false` (Firefox will not save passwords into its database)
   - `identity.fxaccounts.enabled = false` (Firefox Sync disabled)
   - Telemetry, health reports, studies, and Google Safe Browsing disabled
   - Marionette local control port bound to `127.0.0.1:28280`
3. Opens (or reuses) the `ff_profile` Firefox window, navigates to the portal URL, polls up to 15 seconds for the password field to render, fills both inputs, clicks **LOGIN**, and disconnects the automation session—leaving the Firefox window open for the Agnigarh session keepalive.

### 4. Stopping the Automation (`stop_checker.sh`)
Run `./stop_checker.sh` anytime to disable `internet-checker.timer` (or remove the `crontab` fallback) and pause the 15-minute checks. Run `./click_me.sh` again to re-enable them.

---

## Why `credentials.txt` Is Important

`credentials.txt` is the single local source of truth for your Agnigarh login:

1. **Separates secrets from code:** Keeping credentials out of `check_internet.sh` and `autofill_portal.py` means you can update or share the scripts without exposing your password, and rotate your password in one place:
   ```ini
   username=your_username
   password=your_password
   ```
2. **Stays strictly on your machine:** `autofill_portal.py` reads `credentials.txt` directly into memory only when filling the local Firefox form. The username and password are **never** written to `internet_check.log`, `systemd` logs, Firefox's synced password manager, or external servers (including Google servers).
3. **Protected by file permissions (`chmod 600`):** `click_me.sh` enforces `-rw-------` permissions so only your Linux user account (`dell`) can read or edit `credentials.txt`.
4. **Required for unattended re-login:** Without `credentials.txt` (or if either `username=` or `password=` is missing/empty), `autofill_portal.py` will refuse to run and cannot auto-fill or click **LOGIN** when your session expires.
