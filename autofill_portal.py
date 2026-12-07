#!/usr/bin/env python3
"""Open the captive portal URL in Firefox and auto-fill saved credentials locally."""

from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
CREDENTIALS_FILE = SCRIPT_DIR / "credentials.txt"
FF_PROFILE_DIR = SCRIPT_DIR / "ff_profile"
MARIONETTE_PORT = 28280


def load_credentials(path: Path) -> tuple[str, str]:
    """Read username= and password= lines from credentials.txt."""
    if not path.is_file():
        raise FileNotFoundError(f"Credentials file not found: {path}")

    creds: dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        creds[key.strip().lower()] = value.strip()

    username = creds.get("username", "")
    password = creds.get("password", "")
    if not username or not password:
        raise ValueError(f"Both username and password must be set in {path}")
    return username, password


def ensure_profile(profile_dir: Path, port: int) -> None:
    """Create a dedicated Firefox profile with telemetry, sync, and password saving disabled."""
    profile_dir.mkdir(parents=True, exist_ok=True)
    user_js = profile_dir / "user.js"
    prefs = "\n".join(
        [
            f'user_pref("marionette.port", {port});',
            'user_pref("browser.shell.checkDefaultBrowser", false);',
            'user_pref("browser.startup.homepage_override.mstone", "ignore");',
            'user_pref("browser.tabs.warnOnClose", false);',
            'user_pref("signon.rememberSignons", false);',
            'user_pref("signon.autofillForms", false);',
            'user_pref("identity.fxaccounts.enabled", false);',
            'user_pref("datareporting.policy.dataSubmissionEnabled", false);',
            'user_pref("datareporting.healthreport.uploadEnabled", false);',
            'user_pref("toolkit.telemetry.enabled", false);',
            'user_pref("toolkit.telemetry.unified", false);',
            'user_pref("app.shield.optoutstudies.enabled", false);',
            'user_pref("browser.safebrowsing.malware.enabled", false);',
            'user_pref("browser.safebrowsing.phishing.enabled", false);',
            'user_pref("browser.safebrowsing.downloads.enabled", false);',
            "",
        ]
    )
    user_js.write_text(prefs, encoding="utf-8")


class MarionetteClient:
    """Minimal WebDriver/Marionette client using only Python stdlib."""

    def __init__(self, host: str = "127.0.0.1", port: int = MARIONETTE_PORT) -> None:
        self.sock = socket.create_connection((host, port), timeout=15)
        self._msg_id = 0
        self._buffer = b""
        self._recv_json()

    def _recv_exact(self, n: int) -> bytes:
        while len(self._buffer) < n:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("Marionette connection closed")
            self._buffer += chunk
        data = self._buffer[:n]
        self._buffer = self._buffer[n:]
        return data

    def _recv_json(self) -> object:
        while b":" not in self._buffer:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("Marionette connection closed during header")
            self._buffer += chunk
        sep = self._buffer.index(b":")
        length = int(self._buffer[:sep].decode("ascii"))
        self._buffer = self._buffer[sep + 1 :]
        payload = self._recv_exact(length)
        return json.loads(payload.decode("utf-8"))

    def command(self, name: str, params: dict | None = None) -> object:
        self._msg_id += 1
        req_id = self._msg_id
        body = json.dumps([0, req_id, name, params or {}]).encode("utf-8")
        frame = f"{len(body)}:".encode("ascii") + body
        self.sock.sendall(frame)
        while True:
            resp = self._recv_json()
            if isinstance(resp, list) and len(resp) >= 4 and resp[0] == 1 and resp[1] == req_id:
                err, result = resp[2], resp[3]
                if err is not None:
                    raise RuntimeError(f"Marionette error in {name}: {err}")
                return result

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass


AUTOFILL_JS = r"""
const [username, password] = arguments;

function isVisible(el) {
    if (!el || el.disabled) return false;
    const style = window.getComputedStyle(el);
    return style.display !== 'none' && style.visibility !== 'hidden' && el.type !== 'hidden';
}

function setFieldValue(el, val) {
    const proto = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
    if (proto && proto.set) {
        proto.set.call(el, val);
    } else {
        el.value = val;
    }
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
}

function fillDoc(doc) {
    const pwFields = Array.from(doc.querySelectorAll('input[type="password"]')).filter(isVisible);
    if (pwFields.length === 0) return false;

    const pw = pwFields[0];
    const scope = pw.form || doc;
    const candidates = Array.from(
        scope.querySelectorAll('input[type="text"], input[type="email"], input:not([type])')
    ).filter(isVisible);

    let userField = candidates.find((el) =>
        /user|login|name|id|email|uid|uname/i.test((el.name || '') + ' ' + (el.id || '') + ' ' + (el.placeholder || ''))
    );
    if (!userField && candidates.length > 0) {
        userField = candidates[0];
    }

    if (userField) {
        setFieldValue(userField, username);
    }
    setFieldValue(pw, password);

    const buttons = Array.from(
        scope.querySelectorAll('button, input[type="submit"], input[type="button"], [role="button"]')
    ).filter(isVisible);
    const linkButtons = Array.from(scope.querySelectorAll('a')).filter(isVisible);

    const getLabel = (el) => (el.innerText || el.textContent || el.value || el.getAttribute('aria-label') || '').trim();

    let loginBtn = [...buttons, ...linkButtons].find((el) => /^(log\s*in|sign\s*in|submit|connect)$/i.test(getLabel(el)));
    if (!loginBtn) {
        loginBtn = buttons.find((el) => /log\s*in|sign\s*in|submit|connect/i.test(getLabel(el)));
    }
    if (!loginBtn) {
        loginBtn = buttons.find((el) => el.type === 'submit') || buttons[0] || null;
    }

    if (loginBtn) {
        loginBtn.click();
    } else if (pw.form) {
        pw.form.submit();
    }
    return true;
}

if (fillDoc(document)) return true;

for (const frame of Array.from(document.querySelectorAll('iframe, frame'))) {
    try {
        if (frame.contentDocument && fillDoc(frame.contentDocument)) return true;
    } catch (e) {}
}
return false;
"""


def wait_for_port(port: int, timeout_sec: float = 20.0) -> bool:
    deadline = time.monotonic() + timeout_sec
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=1):
                return True
        except OSError:
            time.sleep(0.25)
    return False


def main() -> int:
    url = sys.argv[1] if len(sys.argv) > 1 else "http://detectportal.firefox.com/success.txt"
    headless = "--headless" in sys.argv[2:]
    verify = "--verify" in sys.argv[2:]

    username, password = load_credentials(CREDENTIALS_FILE)
    ensure_profile(FF_PROFILE_DIR, MARIONETTE_PORT)

    firefox_bin = shutil.which("firefox")
    if not firefox_bin:
        print("firefox binary not found in PATH", file=sys.stderr)
        return 1

    env = os.environ.copy()
    env.setdefault("DISPLAY", ":0")
    if "DBUS_SESSION_BUS_ADDRESS" not in env:
        bus_path = Path(f"/run/user/{os.getuid()}/bus")
        if bus_path.is_socket():
            env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={bus_path}"

    if not wait_for_port(MARIONETTE_PORT, timeout_sec=0.5):
        cmd = [
            firefox_bin,
            "--no-remote",
            "--profile",
            str(FF_PROFILE_DIR),
            "--marionette",
        ]
        if headless:
            cmd.append("--headless")
        cmd.append("about:blank")
        subprocess.Popen(
            cmd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )

    if not wait_for_port(MARIONETTE_PORT, timeout_sec=20.0):
        print("Timed out waiting for Firefox Marionette port", file=sys.stderr)
        return 1

    client = MarionetteClient(port=MARIONETTE_PORT)
    try:
        client.command("WebDriver:NewSession", {"capabilities": {"acceptInsecureCerts": True}})
        client.command("WebDriver:Navigate", {"url": url})

        filled = False
        deadline = time.monotonic() + 15.0
        while time.monotonic() < deadline:
            try:
                res = client.command(
                    "WebDriver:ExecuteScript",
                    {"script": AUTOFILL_JS, "args": [username, password]},
                )
                if isinstance(res, dict) and res.get("value") is True:
                    filled = True
                    break
            except RuntimeError:
                pass
            time.sleep(0.5)

        if verify and filled:
            check = client.command(
                "WebDriver:ExecuteScript",
                {
                    "script": """
                        const u = document.querySelector('input[type="text"], input[type="email"]');
                        const p = document.querySelector('input[type="password"]');
                        return {
                            userLen: u ? u.value.length : 0,
                            passLen: p ? p.value.length : 0,
                            submitted: document.body ? (document.body.dataset.submitted || '') : ''
                        };
                    """,
                    "args": [],
                },
            )
            print("VERIFY_RESULT:", check.get("value") if isinstance(check, dict) else check)

        try:
            client.command("WebDriver:DeleteSession", {})
        except RuntimeError:
            pass

        print("AUTOFILL_OK" if filled else "AUTOFILL_NO_FORM_FOUND")
    finally:
        client.close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
