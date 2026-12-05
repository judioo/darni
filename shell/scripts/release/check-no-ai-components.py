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
  5. chrome://contextual-tasks opens, or reaches www.google.com (the stand-in), while the shell
     does not refuse the host. With ApiContextualTasksPrivate off, the 159 engine alone sends it
     to Google's AI Mode (https://www.google.com/search?udm=50…: ContextualTasksSidePanel with
     ContextualTasks off, ShouldRedirectIneligibleRequest; seen 2026-12-05 on 159.0.8154.59).
     The shell refuses the host everywhere (NavigationURLPolicy.refusedAIWebUIHosts, read from
     the Swift source) and stops the engine's redirect (AIPageGuard); then the engine's
     behaviour is printed as a NOTE, not a failure.

Off-screen and loopback only: `MAP * ~NOTFOUND` but the stand-in, --headless=new, mock keychain,
basic password store. The engine app is cloned (cp -c) to a scratch folder under
~/Library/Caches/rearc-qa/ and every bundle ID in it is rewritten and re-signed ad hoc, so the
launch never shares an identity, defaults or Keychain item with the owner's Darni.

Usage: check-no-ai-components.py --engine-app <out>/Chromium.app [--swift <ChromiumLaunchArguments.swift>]
       [--keep] [--wait S]
Exit 0 pass, 1 fail, 2 could not run.
"""
import argparse
import base64
import hashlib
import http.server
import json
import os
import plistlib
import re
import secrets
import shutil
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SWIFT = HERE.parents[1] / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
POLICY_SWIFT = HERE.parents[1] / "Sources/SidebarModel/NavigationURLPolicy.swift"
SCRATCH_ROOT = Path.home() / "Library/Caches/rearc-qa"
ALLOWED_EXTENSIONS = {"mhjfbmdgcfjbbpaeojofohoefgiehjai": "Chromium PDF Viewer"}
HEADER = "Chrome-Search-Capabilities-Version"
QA_ID = "com.rearc.qa.noai"

import importlib.util as _importlib_util

# The shell's feature lists, read once for every script (launch_features.py; loaded by path for python3 -I).
_spec = _importlib_util.spec_from_file_location("launch_features", HERE.parent / "launch_features.py")
launch_features = _importlib_util.module_from_spec(_spec)
_spec.loader.exec_module(launch_features)


# ---- the shell's lists -------------------------------------------------------------------------

def shell_feature_lists(text):
    """(enabled, disabled) as the shell passes them (`launch_features`)."""
    return launch_features.shell_feature_lists(text)


def shell_refused_ai_hosts(text):
    """The hosts in NavigationURLPolicy.refusedAIWebUIHosts (Swift source), or an empty set."""
    match = re.search(r"static let refusedAIWebUIHosts: Set<String> = \[(.*?)\]", text, re.S)
    return set(re.findall(r'"([^"]+)"', match.group(1))) if match else set()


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


def notes(results, shell_refused=frozenset()):
    """Engine behaviour the shell covers: printed, not failed."""
    tasks = results.get("contextual_tasks")
    if isinstance(tasks, dict) and "contextual-tasks" in shell_refused:
        reached = contextual_tasks_reached(tasks)
        if reached:
            return [f"{reached}; the shell refuses the host and stops the redirect (NavigationURLPolicy, AIPageGuard)"]
    return []


def verdict(results, shell_refused=frozenset()):
    """List of failure strings from the probe's results dict. `shell_refused`: the hosts the
    shell refuses (`shell_refused_ai_hosts`)."""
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
    elif "contextual-tasks" not in shell_refused and (reached := contextual_tasks_reached(tasks)):
        failures.append(f"{reached}, and the shell does not refuse the host")
    requests = results.get("standin_requests")
    if not requests:
        failures.append("the www.google.com stand-in saw no request: the header check did not run")
    else:
        sent = [r["path"] for r in requests if r.get("header") is not None]
        if sent:
            failures.append(f"{HEADER} sent to www.google.com on {len(sent)} of {len(requests)} requests ({', '.join(sent)})")
    return failures


# ---- a scratch copy of the engine -------------------------------------------------------------

def clone_engine(app, scratch):
    copy = scratch / "Engine.app"
    subprocess.run(["cp", "-cR", str(app), str(copy)], check=True)
    for plist in copy.rglob("Info.plist"):
        try:
            data = plistlib.loads(plist.read_bytes())
        except Exception:
            continue
        ident = data.get("CFBundleIdentifier", "")
        if ident.startswith("com.rearc.browser") or ident.startswith("org.chromium"):
            data["CFBundleIdentifier"] = QA_ID + ident.split("browser", 1)[-1] if "browser" in ident else QA_ID + ".x"
            plist.write_bytes(plistlib.dumps(data))
    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(copy)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return copy


# ---- the TLS stand-in -------------------------------------------------------------------------

def make_cert(scratch):
    key, cert = scratch / "key.pem", scratch / "cert.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key), "-out", str(cert),
                    "-days", "1", "-subj", "/CN=www.google.com", "-addext", "subjectAltName=DNS:www.google.com"],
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


def probe(engine, scratch, enable, disable, wait):
    key, cert, spki = make_cert(scratch)
    server, seen = start_standin(key, cert)
    port = server.server_address[1]
    profile = scratch / "profile"
    args = [str(engine / "Contents/MacOS/Chromium"), "--headless=new", f"--user-data-dir={profile}", "--no-first-run",
            "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", "--remote-debugging-port=0",
            f"--host-resolver-rules=MAP www.google.com:443 127.0.0.1:{port}, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
            f"--ignore-certificate-errors-spki-list={spki}",
            "--enable-features=" + ",".join(enable), "--disable-features=" + ",".join(disable), "about:blank"]
    env = {k: v for k, v in os.environ.items() if k not in ("GOOGLE_API_KEY", "GOOGLE_DEFAULT_CLIENT_ID", "GOOGLE_DEFAULT_CLIENT_SECRET", "SSLKEYLOGFILE")}
    env["BREAKPAD_DUMP_LOCATION"] = str(scratch / "crash")
    process = subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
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
    if not (args.engine_app / "Contents/MacOS/Chromium").is_file():
        print(f"check-no-ai-components: no engine at {args.engine_app}", file=sys.stderr)
        return 2
    # As a shipped Darni's engine starts: the shell's lists and the bridge's own two.
    enable, disable = launch_features.shipped_feature_lists(args.swift.read_text())
    SCRATCH_ROOT.mkdir(parents=True, exist_ok=True)
    scratch = Path(tempfile.mkdtemp(prefix="no-ai-components-", dir=SCRATCH_ROOT))
    try:
        engine = clone_engine(args.engine_app.resolve(), scratch)
        results = probe(engine, scratch, enable, disable, args.wait)
    except Exception as error:
        print(f"check-no-ai-components: could not run: {error}", file=sys.stderr)
        return 2
    finally:
        if not args.keep:
            shutil.rmtree(scratch, ignore_errors=True)
    extensions = results.get("extensions")
    names = ", ".join(f"{e.get('name')} ({e.get('id')})" for e in extensions) if isinstance(extensions, list) else extensions
    print(f"component extensions: {names}")
    print(f"chrome://settings/ai: {results.get('settings_ai')}")
    print(f"chrome://skills: {results.get('skills')}")
    print(f"chrome://contextual-tasks: {results.get('contextual_tasks')}")
    shell_refused = shell_refused_ai_hosts(POLICY_SWIFT.read_text())
    for note in notes(results, shell_refused):
        print(f"check-no-ai-components: NOTE: {note}")
    print(f"www.google.com stand-in: {len(results.get('standin_requests') or [])} requests, "
          f"{sum(1 for r in results.get('standin_requests') or [] if r.get('header') is not None)} with {HEADER}")
    failures = verdict(results, shell_refused)
    if failures:
        print("check-no-ai-components: FAIL\n  " + "\n  ".join(failures), file=sys.stderr)
        return 1
    print("check-no-ai-components: PASS: no AI component extension, no AI settings page, chrome://skills or chrome://contextual-tasks, no capability header")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
