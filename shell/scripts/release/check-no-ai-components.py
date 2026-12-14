#!/usr/bin/env python3
"""Release gate (security NA-01 addendum, 2026-12-05): the release engine, launched with the
feature lists a shipped Darni passes (the shell's, and the two the bridge's own launch adds:
`launch_features.shipped_feature_lists`), runs none of Chrome's AI pieces that the off list
alone did not stop.

On 12-05 a fresh profile of build 2095 (and shipped 2024) ran the "Gemini in Chrome" and
"Contextual Tasks" component extensions, Settings had "AI in Chrome" and chrome://skills, and
https requests to Google domains carried `Chrome-Search-Capabilities-Version: 1.1`, all with
Glic and ContextualTasks already off. This launches a copy of the engine headless on a scratch
profile and FAILS if:
  1. a component extension other than ALLOWED_EXTENSIONS (Chromium PDF Viewer) is loaded
     (chrome://extensions-internals);
  2. chrome://settings/ai stays on the AI page, or Settings' showAiPage is true;
  3. chrome://skills opens (anything but an error page);
  4. a navigation to https://www.google.com/ (mapped to a TLS stand-in on loopback) carries
     Chrome-Search-Capabilities-Version. The stand-in must see the request, or the check fails;
  5. chrome://contextual-tasks opens, or makes any request to the www.google.com stand-in. Until
     ContextualTasksSidePanel was turned off (12-05 next-nightly review), the 159 engine sent it to
     Google's AI Mode (https://www.google.com/search?udm=50…); now it must be an error page. The
     shell also refuses the host (NavigationURLPolicy.refusedAIWebUIHosts), but this checks the
     engine alone and fails whatever the shell does;
  6. the component updater has a component that is not in ALLOWED_COMPONENTS (chrome://components).
     Chromium 160 removed the feature that gated the on-device model's proactive download
     (OnDeviceModelBackgroundDownload), so the off list no longer names it: what shows that no
     model is fetched is that no model component is registered (security's condition R-2,
     RULING-BUMP-160-first-inputs.md). The allowed list is what the 160.0.8195.20 engine with
     engine patch tab/124 registers: 14. Until that patch the engine registered 17. The three
     that left are REFUSED_COMPONENTS: the on-device models *manifest* (NA-02, which a shipped
     2565 and 2606 fetched), Actor Safety Lists and the WASM TTS Engine (NA-05), by security's
     addendum of 2026-12-14 in NA-01-no-ai-engine-features.md. One of them registered again
     fails by name; any other new name at a pin fails until security rules on it.
     check-component-update-egress.py shows the same for the updater's requests.

Off-screen and loopback only: `MAP * ~NOTFOUND` but the stand-in, --headless=new. The launch goes
through the shared launcher (shell/scripts/engine_probe.py): a QA copy of the engine under
~/Library/Caches/rearc-qa/ with every bundle ID rewritten and re-signed ad hoc, mock keychain,
basic password store, a scratch profile and home, so the launch never shares an identity,
defaults or Keychain item with the owner's Darni.

Usage: check-no-ai-components.py --engine-app <out>/Chromium.app [--swift <ChromiumLaunchArguments.swift>]
       [--keep] [--wait S]
Exit 0 pass, 1 fail, 2 could not run.
"""
import argparse
import base64
import hashlib
import http.server
import json
import re
import secrets
import socket
import ssl
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SWIFT = HERE.parents[1] / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
ALLOWED_EXTENSIONS = {"mhjfbmdgcfjbbpaeojofohoefgiehjai": "Chromium PDF Viewer"}
# What the component updater registers on a fresh profile (the names chrome://components shows),
# reviewed at 160.0.8195.20 (security R-2), less the three of REFUSED_COMPONENTS.
ALLOWED_COMPONENTS = frozenset((
    "Amount Extraction Heuristic Regexes", "Captcha Providers", "Certificate Error Assistant",
    "CRLSet", "Crowd Deny", "File Type Policies", "MEI Preload",
    "Optimization Hints", "Origin Trials", "PKI Metadata", "Safety Tips", "Subresource Filter Rules",
    "Trust Token Key Commitments", "Zxcvbn Data Dictionaries"))
# The components engine patch tab/124 no longer registers (security NA-02 and NA-05, 2026-12-14),
# by the name chrome://components shows: the id an update request would name (the letters of the
# key hash in the component's installer, in the engine's tree), the folder an earlier build
# downloaded it into (in the user data folder), and the finding.
REFUSED_COMPONENTS = {
    "Optimization Guide On DeviceModels Manifest": {
        "id": "ceofaddefefcbblgcgnibnonglccbfja", "folder": "OptimizationGuideModelsManifest", "finding": "NA-02"},
    "Actor Safety Lists": {"id": "ninodabcejpeglfjbkhdplaoglpcbffj", "folder": "ActorSafetyLists", "finding": "NA-05"},
    "WASM TTS Engine": {"id": "bjbcblmdcnggnibecjikpoljcgkbgphl", "folder": "WasmTtsEngine", "finding": "NA-05"},
}
HEADER = "Chrome-Search-Capabilities-Version"
QA_NAME = "noai"

import importlib.util as _importlib_util

# The one engine launcher (security 12-05) and, through it, the shell's feature lists (loaded by path for python3 -I).
_spec = _importlib_util.spec_from_file_location("engine_probe", HERE.parent / "engine_probe.py")
engine_probe = _importlib_util.module_from_spec(_spec)
_spec.loader.exec_module(engine_probe)
launch_features = engine_probe.launch_features
SCRATCH_ROOT = engine_probe.SCRATCH_ROOT
QA_ID = engine_probe.QA_ID  # the one QA identifier of every copy


# ---- the shell's lists -------------------------------------------------------------------------

def shell_feature_lists(text):
    """(enabled, disabled) as the shell passes them (`launch_features`)."""
    return launch_features.shell_feature_lists(text)


# ---- the verdict (pure, tested) ----------------------------------------------------------------

def contextual_tasks_reached(tasks):
    """What chrome://contextual-tasks did in the engine alone: None (an error page), or a description."""
    href = str(tasks.get("href", ""))
    if tasks.get("standin_requests") or href.startswith("http"):
        return (f"chrome://contextual-tasks reached {href or 'the web'} "
                f"(stand-in requests: {', '.join(tasks.get('standin_requests') or []) or 'none'})")
    if not href.startswith("chrome-error://"):
        return f"chrome://contextual-tasks opens: {href} ({tasks.get('title')})"
    return None


def verdict(results):
    """List of failure strings from the probe's results dict."""
    failures = []
    extensions = results.get("extensions")
    if not isinstance(extensions, list):
        failures.append(f"could not read chrome://extensions-internals: {extensions!r}"[:300])
    else:
        for ext in extensions:
            if ext.get("id") not in ALLOWED_EXTENSIONS:
                failures.append(f"component extension loaded: {ext.get('name')} ({ext.get('id')}, {ext.get('location')})")
    settings = results.get("settings_ai") or {}
    if settings.get("showAiPage") is not False:
        failures.append(f"Settings' showAiPage is {settings.get('showAiPage')!r} (the \"AI in Chrome\" entry shows)")
    if str(settings.get("href", "")).startswith("chrome://settings/ai"):
        failures.append(f"chrome://settings/ai opens: {settings.get('href')} ({settings.get('title')})")
    skills = results.get("skills") or {}
    if not str(skills.get("href", "")).startswith("chrome-error://"):
        failures.append(f"chrome://skills opens: {skills.get('href')} ({skills.get('title')})")
    tasks = results.get("contextual_tasks")
    if not isinstance(tasks, dict):
        failures.append(f"could not read chrome://contextual-tasks: {tasks!r}"[:300])
    elif reached := contextual_tasks_reached(tasks):
        failures.append(reached)
    components = results.get("components")
    names = [c.get("name") for c in components.get("components", [])] if isinstance(components, dict) else None
    if not names or not str(components.get("href", "")).startswith("chrome://components"):
        failures.append(f"could not read chrome://components: {components!r}"[:300])
    else:
        for name in sorted(set(names) - ALLOWED_COMPONENTS):
            if name in REFUSED_COMPONENTS:
                failures.append(f"component registered that Darni refuses (security {REFUSED_COMPONENTS[name]['finding']}; "
                                f"is engine patch tab/124 in this engine?): {name}")
            else:
                failures.append(f"component registered that security has not ruled on: {name}")
    requests = results.get("standin_requests")
    if not requests:
        failures.append("the www.google.com stand-in saw no request: the header check did not run")
    else:
        sent = [r["path"] for r in requests if r.get("header") is not None]
        if sent:
            failures.append(f"{HEADER} sent to www.google.com on {len(sent)} of {len(requests)} requests ({', '.join(sent)})")
    return failures


# ---- the TLS stand-in -------------------------------------------------------------------------

def make_cert(scratch, host="www.google.com"):
    """A one-day certificate for a loopback stand-in of `host`: (key file, certificate file, the
    key's hash for --ignore-certificate-errors-spki-list)."""
    key, cert = scratch / "key.pem", scratch / "cert.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key), "-out", str(cert),
                    "-days", "1", "-subj", f"/CN={host}", "-addext", f"subjectAltName=DNS:{host}"],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    pub = subprocess.run(["openssl", "x509", "-in", str(cert), "-pubkey", "-noout"], check=True, capture_output=True).stdout
    der = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "der"], input=pub, check=True, capture_output=True).stdout
    return key, cert, base64.b64encode(hashlib.sha256(der).digest()).decode()


def start_standin(key, cert):
    seen = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append({"path": self.path.split("?")[0], "header": self.headers.get(HEADER)})
            body = b"<!doctype html><title>stand-in</title><img src='/pixel.png'>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(cert), str(key))
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, seen


# ---- a minimal DevTools client (stdlib only) --------------------------------------------------

class DevTools:
    def __init__(self, url):
        match = re.match(r"ws://([^/:]+):(\d+)(/.*)", url)
        self.sock = socket.create_connection((match.group(1), int(match.group(2))), timeout=30)
        key = base64.b64encode(secrets.token_bytes(16)).decode()
        self.sock.sendall((f"GET {match.group(3)} HTTP/1.1\r\nHost: {match.group(1)}:{match.group(2)}\r\n"
                           f"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
                           "Sec-WebSocket-Version: 13\r\n\r\n").encode())
        response = b""
        while b"\r\n\r\n" not in response:
            response += self.sock.recv(4096)
        if b" 101 " not in response.split(b"\r\n", 1)[0]:
            raise RuntimeError("DevTools refused the websocket")
        self.buffer = response.split(b"\r\n\r\n", 1)[1]
        self.next_id = 0

    def _recv_exact(self, n):
        while len(self.buffer) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("DevTools closed the websocket")
            self.buffer += chunk
        data, self.buffer = self.buffer[:n], self.buffer[n:]
        return data

    def _frame(self):
        message = b""
        while True:
            head = self._recv_exact(2)
            fin, opcode, length = head[0] & 0x80, head[0] & 0x0F, head[1] & 0x7F
            if length == 126:
                length = struct.unpack(">H", self._recv_exact(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", self._recv_exact(8))[0]
            payload = self._recv_exact(length)
            if opcode == 8:
                raise RuntimeError("DevTools closed the websocket")
            if opcode in (0, 1, 2):
                message += payload
                if fin:
                    return message

    def call(self, method, params=None, session=None):
        self.next_id += 1
        body = {"id": self.next_id, "method": method, "params": params or {}}
        if session:
            body["sessionId"] = session
        data = json.dumps(body).encode()
        mask = secrets.token_bytes(4)
        header = bytes([0x81])
        if len(data) < 126:
            header += bytes([0x80 | len(data)])
        elif len(data) < 65536:
            header += bytes([0x80 | 126]) + struct.pack(">H", len(data))
        else:
            header += bytes([0x80 | 127]) + struct.pack(">Q", len(data))
        self.sock.sendall(header + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
        while True:
            reply = json.loads(self._frame())
            if reply.get("id") == self.next_id:
                if "error" in reply:
                    raise RuntimeError(f"{method}: {reply['error']}")
                return reply.get("result", {})

    def evaluate_in(self, url, expression, wait):
        target = self.call("Target.createTarget", {"url": url})["targetId"]
        session = self.call("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]
        time.sleep(wait)
        result = self.call("Runtime.evaluate", {"expression": expression, "returnByValue": True, "awaitPromise": True}, session)
        self.call("Target.closeTarget", {"targetId": target})
        return result.get("result", {}).get("value", result)


EXTENSIONS_JS = """(() => { try { return JSON.parse(document.body.innerText).map(e => ({id: e.id, name: e.name, location: e.location})); }
  catch (x) { return 'unreadable: ' + document.body.innerText.slice(0, 200); } })()"""
SETTINGS_JS = """(async () => { const o = {href: location.href, title: document.title};
  try { const {loadTimeData} = await import('chrome://resources/js/load_time_data.js');
        o.showAiPage = loadTimeData.valueExists('showAiPage') ? loadTimeData.getBoolean('showAiPage') : null; }
  catch (x) { o.showAiPage = 'error: ' + x; } return o; })()"""
PAGE_JS = "({href: location.href, title: document.title})"
COMPONENTS_JS = """(() => ({href: location.href, components: [...document.querySelectorAll('.component')].map(c => ({
  name: ((c.querySelector('.component-name') || {}).textContent || '').trim(),
  version: ((c.querySelector('[id^="version-"]') || {}).textContent || '').trim(),
  status: ((c.querySelector('[id^="status-"]') || {}).textContent || '').trim()}))}))()"""


def probe(engine, scratch, source, wait):
    key, cert, spki = make_cert(scratch)
    server, seen = start_standin(key, cert)
    port = server.server_address[1]
    profile = scratch / "profile"
    # As a shipped Darni's engine starts: the shell's lists and the bridge's own (the launcher's).
    args = engine_probe.command(engine, profile, [
        "--headless=new", "--no-first-run", "--no-default-browser-check", "--remote-debugging-port=0",
        f"--host-resolver-rules=MAP www.google.com:443 127.0.0.1:{port}, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
        f"--ignore-certificate-errors-spki-list={spki}", "about:blank"], source=source)
    process = subprocess.Popen(args, env=engine_probe.environment(scratch), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    results = {}
    try:
        port_file = profile / "DevToolsActivePort"
        for _ in range(200):
            if port_file.is_file() and len(port_file.read_text().split()) >= 2:
                break
            if process.poll() is not None:
                raise RuntimeError(f"the engine exited ({process.returncode}) before DevTools started")
            time.sleep(0.1)
        devtools_port, path = port_file.read_text().split()[:2]
        tools = DevTools(f"ws://127.0.0.1:{devtools_port}{path}")
        time.sleep(wait)  # component extensions load with the profile
        results["extensions"] = tools.evaluate_in("chrome://extensions-internals", EXTENSIONS_JS, 4)
        results["settings_ai"] = tools.evaluate_in("chrome://settings/ai", SETTINGS_JS, 5)
        results["skills"] = tools.evaluate_in("chrome://skills", PAGE_JS, 4)
        results["components"] = tools.evaluate_in("chrome://components", COMPONENTS_JS, 5)
        before = len(seen)
        tasks = tools.evaluate_in("chrome://contextual-tasks", PAGE_JS, 5)
        if isinstance(tasks, dict):
            tasks["standin_requests"] = [r["path"] for r in seen[before:]]
        results["contextual_tasks"] = tasks
        tools.evaluate_in("https://www.google.com/search?q=darni", PAGE_JS, 5)
        results["standin_requests"] = list(seen)
        try:
            tools.call("Browser.close")
        except Exception:
            pass
    finally:
        try:
            process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()
        server.shutdown()
    return results


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--engine-app", type=Path, required=True)
    parser.add_argument("--swift", type=Path, default=SWIFT)
    parser.add_argument("--keep", action="store_true", help="keep the scratch folder")
    parser.add_argument("--wait", type=float, default=10.0)
    args = parser.parse_args(argv)
    if not (args.engine_app / "Contents/Info.plist").is_file():
        print(f"check-no-ai-components: no engine at {args.engine_app}", file=sys.stderr)
        return 2
    source = args.swift.read_text()
    launch_features.shipped_feature_lists(source)  # a missing list stops it here
    scratch = engine_probe.scratch("no-ai-components")
    try:
        engine = engine_probe.qa_copy(args.engine_app, scratch, QA_NAME)
        results = probe(engine, scratch, source, args.wait)
    except Exception as error:
        print(f"check-no-ai-components: could not run: {error}", file=sys.stderr)
        return 2
    finally:
        engine_probe.cleanup(scratch, keep=args.keep)
    extensions = results.get("extensions")
    names = ", ".join(f"{e.get('name')} ({e.get('id')})" for e in extensions) if isinstance(extensions, list) else extensions
    print(f"component extensions: {names}")
    print(f"chrome://settings/ai: {results.get('settings_ai')}")
    print(f"chrome://skills: {results.get('skills')}")
    components = results.get("components")
    listed = components.get("components", []) if isinstance(components, dict) else []
    print(f"components ({len(listed)}): " + "; ".join(f"{c.get('name')} {c.get('version')} [{c.get('status')}]" for c in listed))
    print(f"chrome://contextual-tasks: {results.get('contextual_tasks')}")
    print(f"www.google.com stand-in: {len(results.get('standin_requests') or [])} requests, "
          f"{sum(1 for r in results.get('standin_requests') or [] if r.get('header') is not None)} with {HEADER}")
    failures = verdict(results)
    if failures:
        print("check-no-ai-components: FAIL\n  " + "\n  ".join(failures), file=sys.stderr)
        return 1
    print("check-no-ai-components: PASS: no AI component extension, no AI settings page, chrome://skills or chrome://contextual-tasks, "
          "no capability header, no component beyond the reviewed list")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
