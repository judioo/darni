#!/usr/bin/env python3
"""Native ABI integration tests; run after build.sh, without an active build."""
import os
import contextlib
import hashlib
import importlib.util
import re
import json
import sys
from pathlib import Path
import shutil
import struct
import sqlite3
import subprocess
import threading
import time
import socket
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ENGINE = Path(__file__).resolve().parents[1]
SRC = ENGINE / "chromium/src"
OUT = Path(os.environ.get("REARC_CHROMIUM_OUT", SRC / "out/ReArc-dev-arm64"))
BRIDGE = Path(os.environ.get("REARC_TEST_ABI_HEADER_DIR", SRC / "chrome/browser/rearc_bridge"))

# The one engine launcher (security 12-05): every run of an out dir's Chromium.app, a host
# written into a copy of it too, is a QA copy with its one QA identifier (engine_probe.QA_ID) under
# ~/Library/Caches/rearc-qa/, with the mock keychain, basic password store and a scratch profile.
_spec = importlib.util.spec_from_file_location("engine_probe", ENGINE.parent / "shell/scripts/engine_probe.py")
engine_probe = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(engine_probe)
QA_NAME = "c-abi"
# The net-log reading of the Autofill server check (security EG-02) and its DNS probe signs (EG-03).
_spec = importlib.util.spec_from_file_location("check_autofill_server_egress", ENGINE.parent / "shell/scripts/check-autofill-server-egress.py")
autofill_egress = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(autofill_egress)
# The harness tests the bridge as built, so its launches carry its own feature lists
# (merge_disabled_features), not a shipped Darni's (pinned in test_engine_probe.py).
ENGINE_LISTS_REASON = "C ABI harness: the bridge as built, with the harness's own feature lists"


def qa_engine(prefix):
    """(scratch folder, QA copy of OUT's Chromium.app in it, its main executable) for a host."""
    workspace = engine_probe.scratch(prefix)
    app = engine_probe.qa_copy(OUT / "Chromium.app", workspace, QA_NAME)
    return workspace, app, engine_probe.executable(app)


def host_command(app, profile, switches, timeout=None):
    """A host's command line through the launcher (timeout first when given), its lists merged."""
    line = engine_probe.command(app, profile, switches, engine_lists_reason=ENGINE_LISTS_REASON)
    return merge_disabled_features([*(["timeout", "-k", "5", timeout] if timeout else []), *line])


def host_environment(workspace, **values):
    """The environment of a host: the launcher's (no Google keys, crashes in the workspace), the
    real home (the harness's kinds plant their own fake homes), and the QA identifier the
    branding host checks."""
    env = engine_probe.environment(workspace, scratch_home=False)
    env["REARC_TEST_BUNDLE_ID"] = engine_probe.QA_ID
    env.update(values)
    return env


def build_gate():
    # The bracket keeps the probe from matching its own command line.
    # Wait (bounded) for real builders and old wrappers with literal text.
    deadline = time.monotonic() + 1800
    while True:
        raw = subprocess.run(["pgrep", "-fl", "siso[ ]ninja"], capture_output=True, text=True)
        if raw.returncode == 1 or time.monotonic() > deadline:
            break
        time.sleep(10)
    assert raw.returncode == 1, raw.stdout
    # Also detect builder processes independent of their command line.
    process = subprocess.run(["pgrep", "-lx", "siso|ninja|autoninja"], capture_output=True)
    assert process.returncode == 1, process.stdout.decode()


# Kinds whose host became the active app in a run (2026-12-01): dark_mode at launch,
# agent_compat mid-run. Security's rule (PIN-159 addendum 6) until the cause is fixed: such a kind
# runs only while the owner is away, so it never takes the keyboard from a person typing in
# another app. Every on-screen run (REARC_TEST_ON_SCREEN=1) counts as one too.
MAY_ACTIVATE_KINDS = {"dark_mode", "agent_compat"}
AWAY_GATE = Path.home() / "Library/Caches/rearc-input-allowed"
AWAY_IDLE_SECONDS = 60


def hid_idle_seconds():
    """Seconds since the last real keyboard, mouse or trackpad input; None when unreadable."""
    raw = subprocess.run(["ioreg", "-c", "IOHIDSystem", "-d", "4"], capture_output=True, text=True).stdout
    found = re.search(r'"HIDIdleTime" = (\d+)', raw)
    return int(found.group(1)) / 1e9 if found else None


def owner_away_refusal(kind):
    """Why a kind that may activate must not run now, or None when it may (fails closed)."""
    if kind not in MAY_ACTIVATE_KINDS and os.environ.get("REARC_TEST_ON_SCREEN") != "1":
        return None
    if not AWAY_GATE.exists():
        return f"{AWAY_GATE} is missing (the owner has not left the Mac to the agents)"
    idle = hid_idle_seconds()
    if idle is None:
        return "HID idle time unreadable"
    if idle < AWAY_IDLE_SECONDS:
        return f"input {idle:.0f} s ago (needs {AWAY_IDLE_SECONDS} s idle)"
    return None


# Every activation c_abi_no_activation.mm refused or saw arrive, with its stack, for the run's
# summary (security PIN-159 addendum 7): a refused activation a page or an extension started (a
# Chromium dialog, bubble or widget shown at its request) is a product path in Darni.
ACTIVATION_MARKS = ("TEST HOST ACTIVATION REFUSED", "TEST HOST BECOMING ACTIVE", "TEST HOST ACTIVATION:")
ACTIVATION_EVENTS = []


def activation_events(text):
    """Each activation mark in a host's log, with the indented lines (its stack) after it."""
    blocks, current = [], None
    for line in text.splitlines():
        if line.startswith(ACTIVATION_MARKS):
            current = [line]
            blocks.append(current)
        elif current is not None and line.startswith("  "):
            current.append(line)
        else:
            current = None
    return ["\n".join(block) for block in blocks]


def print_activation_summary():
    refused = sum(1 for _, block in ACTIVATION_EVENTS if block.startswith("TEST HOST ACTIVATION REFUSED"))
    print(f"Activation summary: {refused} refused, {len(ACTIVATION_EVENTS) - refused} other "
          "(became active, or could not become background-only)", flush=True)
    for label, block in ACTIVATION_EVENTS:
        print(f"[{label}] {block}", flush=True)


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


STORE_CRXS = {
    "jlnmailbicnpnbggmhfebbomaddckncf": SRC / "components/test/data/crx_file/valid_test_publisher.crx3",
    "enfkhcelefdadlmkffamgdlgplcionje": SRC / "chrome/test/data/extensions/api_test/webstore_private/extension.crx",
}


def store_manifest(crx):
    """The manifest inside a CRX3/CRX2 archive (the zip after its header)."""
    import io, zipfile
    data = crx.read_bytes()
    version, = struct.unpack("<I", data[4:8])
    if version == 3:
        offset = 12 + struct.unpack("<I", data[8:12])[0]
    else:
        key, sig = struct.unpack("<II", data[8:16])
        offset = 16 + key + sig
    return zipfile.ZipFile(io.BytesIO(data[offset:])).read("manifest.json").decode()


# pending_address (security, 2026-12-03: the address a load shows before it commits). Page A of
# the first site (127.0.0.1) starts a load of the other site (localhost) by itself, as `how` says;
# the other site answers after PENDING_SLOW_SECONDS, so the load is pending meanwhile. `push` and
# `twice` also end a navigation while the load is pending (a same-document commit; an aborted
# load), which is when the bridge sends the tab's address again. `typed` (pushState) and
# `pagelink` (replaceState) keep committing same-document navigations, and the host starts the
# load; for `typedasked` and `linkasked` the page does nothing (c_abi_pending_address_host.mm).
PENDING_SLOW_SECONDS = 4
PENDING_ADDRESS_PAGE = b"""<!doctype html><title>pending A</title><body><p>page A</p>
<a id="go">a link</a><form id="f" method="get"><input type="hidden" name="how"></form>
<button id="b" style="position:absolute;left:0;top:0;width:400px;height:300px">open</button>
<script>
const query = new URLSearchParams(location.search), how = query.get('how');
const site = 'http://localhost:' + location.port;
const other = site + '/pending-slow?how=' + how;
const later = (ms, f) => setTimeout(f, ms);
// A click opens the other site in a new tab; before it answers the opener writes into the new
// tab's empty document (popup2: after a second location change, which aborts the first load;
// popup3: the other site's address answers 204 at once, so the load ends with no page first).
if (how.startsWith('popup')) document.getElementById('b').onclick = () => {
  const w = window.open(how === 'popup3' ? site + '/pending-204?how=' + how : other + '&n=1');
  const write = () => {
    try {
      w.document.write('<title>written by the opener</title><h1>the opener wrote this</h1>');
      document.title = 'pending A wrote';
    } catch (e) { document.title = 'pending A could not write: ' + e; }
  };
  if (how === 'popup2') { later(1500, () => { w.location = other + '&n=2'; }); later(3000, write); }
  else later(how === 'popup3' ? 2000 : 1500, write);
};
if (!query.has('pushed')) later(200, () => {
  if (how === 'script') location.href = other;
  if (how === 'link') { go.href = other; go.click(); }
  if (how === 'form') { f.action = site + '/pending-slow'; f.how.value = how; f.submit(); }
  if (how === 'redirect') location.href = '/pending-hop?how=' + how;
  if (how === 'push') { location.href = other; later(300, () => history.pushState({}, '', '/pending-a?how=push&pushed=1')); }
  if (how === 'twice') { location.href = other + '&n=1'; later(300, () => { location.href = other + '&n=2'; }); }
  // pushState is a new entry: Chromium then drops its pending entry (the load goes on).
  // replaceState is not, and Chromium keeps the pending entry (crbug.com/900036).
  if (how === 'typed' || how === 'pagelink') {
    let n = 0;
    setInterval(() => history[how === 'typed' ? 'pushState' : 'replaceState']({}, '', '/pending-a?how=' + how + '&pushed=' + (++n)), 500);
  }
});
</script>"""


# c_abi_discard_asking_host.mm (ABI 1.84, tab/125): the page of each case. It counts, by beacon,
# the handlers of leaving it that ran: pagehide, unload, beforeunload (security's condition 2:
# does the in-place discard run them?). With bu=1 it has a beforeunload handler that asks to stay
# once the host has set window.stay (Chromium shows nothing without user activation).
DISCARD_ASKING_PAGE = b"""<!doctype html><title>dka TAG</title><body style="margin:0;height:100vh">
<input id=f style="position:absolute;left:0;top:250px"><script>
const q=new URLSearchParams(location.search),tag=q.get('tag');window.asked=0;
const beacon=ev=>navigator.sendBeacon('/dka/beacon?ev='+ev+'&tag='+tag,'x');
addEventListener('pagehide',()=>beacon('pagehide'));
addEventListener('unload',()=>beacon('unload'));
if(q.get('bu'))addEventListener('beforeunload',e=>{window.asked++;beacon('beforeunload');
 if(window.stay){e.preventDefault();e.returnValue='stay';}});
</script>"""


class Fixture(BaseHTTPRequestHandler):
    suggest_queries = []
    # The no_suggest kind (security MS-01, MS-02, MS-06): when each suggest request came and what
    # it carried. While suggest_probe is on, a /visit- page sets a cookie, as a site the profile
    # visited would, so a suggest request from the engine shows whether it carries the profile's.
    suggest_requests = []
    suggest_probe = False
    auth_seen = set()
    link_referrers = []

    # The site_data kind (security C5): every request the fixture is asked, with its Host. None
    # while another kind runs.
    site_data_requests = None
    # The discard_asking kind: beacons by (tag, event).
    discard_asking_beacons = {}
    discard_asking_lock = threading.Lock()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        if self.path.startswith("/dka/beacon?"):
            from urllib.parse import parse_qs, urlsplit
            query = parse_qs(urlsplit(self.path).query)
            key = (query.get("tag", [""])[0], query.get("ev", [""])[0])
            with Fixture.discard_asking_lock:
                Fixture.discard_asking_beacons[key] = Fixture.discard_asking_beacons.get(key, 0) + 1
            self.send_response(204)
        else:
            self.send_response(404)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        if Fixture.site_data_requests is not None:
            Fixture.site_data_requests.append((self.path, self.headers.get("Host", "")))
        if self.path == "/link-result":
            Fixture.link_referrers.append(self.headers.get("Referer", ""))
        if self.path.startswith("/auth/"):
            from urllib.parse import urlsplit, parse_qs
            import base64, hashlib, re
            route = urlsplit(self.path)
            realm = parse_qs(route.query).get("realm", ["rearc"])[0]
            scheme = "Digest" if route.path.endswith("digest") else "Basic"
            auth = self.headers.get("Authorization", "")
            ok = auth == "Basic " + base64.b64encode(b"rearc:local-secret").decode() if scheme == "Basic" else False
            if scheme == "Digest" and auth.startswith("Digest "):
                fields = dict((k, v or token) for k, v, token in re.findall(r'(\w+)=(?:"([^"]*)"|([^, ]+))', auth[7:]))
                md5 = lambda x: hashlib.md5(x.encode()).hexdigest()
                ha1 = md5("rearc:" + realm + ":local-secret")
                ha2 = md5("GET:" + fields.get("uri", ""))
                expected = md5(ha1 + ":rearc-local-nonce:" + fields.get("nc", "") + ":" + fields.get("cnonce", "") + ":auth:" + ha2)
                ok = fields.get("username") == "rearc" and fields.get("realm") == realm and fields.get("response") == expected and fields.get("uri") == self.path
            # A new realm must challenge even if Chromium preemptively sends
            # previously cached Basic credentials for the shared /auth/ path.
            if self.path not in Fixture.auth_seen:
                Fixture.auth_seen.add(self.path)
                ok = False
            body = ("<!doctype html><title>auth-ok-" + realm + "</title>local authenticated").encode() if ok else b"<!doctype html><title>auth-denied</title>local denied"
            self.send_response(200 if ok else 401)
            if not ok:
                challenge = f'{scheme} realm="{realm}"'
                if scheme == "Digest": challenge += ', nonce="rearc-local-nonce", algorithm=MD5, qop="auth"'
                self.send_header("WWW-Authenticate", challenge)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers(); self.wfile.write(body); return
        if self.path.startswith("/download/"):
            return self.download()
        if self.path.startswith("/pending-hop"):
            # The page's own site sends the load on to the other site.
            port = self.headers.get("Host", "").rsplit(":", 1)[-1]
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{port}/pending-slow?{self.path.partition('?')[2]}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path.startswith("/pending-204"):
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path.startswith("/pending-slow"):
            time.sleep(PENDING_SLOW_SECONDS)
            body = b"<!doctype html><title>pending B</title><p>the other site's page"
            try:
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass  # the load was replaced or stopped meanwhile
            return
        if self.path.startswith(("/suggest?", "/suggest-slow?")):
            from urllib.parse import parse_qs, urlsplit
            query = parse_qs(urlsplit(self.path).query).get("q", [""])[0]
            Fixture.suggest_queries.append(query)
            Fixture.suggest_requests.append((time.time() * 1000, self.path, dict(self.headers.items())))
            if self.path.startswith("/suggest-slow?"):
                time.sleep(8)
            body = json.dumps([query, [query + " suggestion one", query + " suggestion two"]]).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            return
        if self.path.startswith("/favicon"):
            body = (b"\x89PNG\r\n\x1a\n" +
                    chunk(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 2, 0, 0, 0)) +
                    chunk(b"IDAT", zlib.compress((b"\0" + b"\x11\x22\x33" * 16) * 16)) +
                    chunk(b"IEND", b""))
            mime = "image/png"
        elif self.path.startswith("/visit-"):
            letter = self.path[-1].upper().encode()
            body = b"<!doctype html><title>ReArc visit " + letter + b"</title><p>visit " + letter
            mime = "text/html"
        elif self.path == "/pip":
            body = (b"<!doctype html><title>pip</title><body style='margin:0'>"
                    b"<video id=v muted playsinline style='position:absolute;left:0;top:0;width:400px;height:300px'></video><script>"
                    b"const c=document.createElement('canvas');c.width=320;c.height=180;const g=c.getContext('2d');let n=0;"
                    b"setInterval(()=>{g.fillStyle='hsl('+(n++*10%360)+',80%,50%)';g.fillRect(0,0,320,180)},50);"
                    b"const s=c.captureStream(20);const ac=new AudioContext();const o=ac.createOscillator();"
                    b"const d=ac.createMediaStreamDestination(),q=ac.createGain();q.gain.value=0;o.connect(q);q.connect(d);o.start();s.addTrack(d.stream.getAudioTracks()[0]);"
                    b"v.srcObject=s;v.onloadedmetadata=()=>v.play().then(()=>document.title='pip:ready');"
                    b"v.onclick=()=>v.requestPictureInPicture().catch(e=>document.title='pip:err:'+e.name);"
                    b"v.addEventListener('enterpictureinpicture',()=>document.title='pip:in');"
                    b"v.addEventListener('leavepictureinpicture',()=>document.title='pip:out');"
                    # A recorded WebM is a persistent player with audio: Chromium's media
                    # session offers browser-initiated PiP for it (not for MediaStreams).
                    b"window.toFile=()=>new Promise(r=>{const m=new MediaRecorder(s,{mimeType:'video/webm;codecs=vp8,opus'});"
                    b"const parts=[];m.ondataavailable=e=>parts.push(e.data);m.onstop=()=>{v.srcObject=null;v.loop=true;v.muted=false;"
                    b"v.src=URL.createObjectURL(new Blob(parts,{type:'video/webm'}));v.onloadedmetadata=null;v.play().then(()=>r(true))};"
                    b"m.start();setTimeout(()=>m.stop(),6500)});</script>")
            mime = "text/html"
        elif self.path == "/drop":
            body = (b"<!doctype html><title>drop</title><body style='margin:0;height:100vh'><script>window.log=[];"
                    b"for(const t of ['dragenter','dragover'])document.addEventListener(t,e=>{e.preventDefault();"
                    b"if(t==='dragenter')log.push('enter:'+[...e.dataTransfer.types].join(','))});"
                    b"document.addEventListener('drop',async e=>{e.preventDefault();const d=e.dataTransfer,f=[...d.files];"
                    b"let c='';if(f[0])c=(await f[0].text()).slice(0,40);"
                    b"log.push('drop|types='+[...d.types].join(',')+'|text='+d.getData('text/plain')+'|uri='+d.getData('text/uri-list')"
                    b"+'|files='+f.map(x=>x.name+':'+x.type+':'+x.size).join(';')+'|content='+c)});</script>")
            mime = "text/html"
        elif self.path.startswith("/print"):
            body = (b"<!doctype html><title>print</title><style>div{height:900px;break-after:page}</style>"
                    b"<div>page one</div><div>page two</div><div>page three</div>"
                    b"<script>addEventListener('beforeprint',()=>document.title='beforeprint');"
                    b"addEventListener('afterprint',()=>document.title+='+afterprint')</script>")
            mime = "text/html"
        elif self.path == "/webstore" or self.path.startswith("/webstore/extension.crx"):
            # Fake Web Store (--apps-gallery-url=http://localhost:PORT/) with
            # Chromium's own test CRXs: components' valid_test_publisher.crx3
            # carries the test publisher proof the gallery override accepts;
            # webstore_private's extension.crx has none (install must fail).
            if self.path == "/webstore":
                manifests = {store_id: store_manifest(path) for store_id, path in STORE_CRXS.items()}
                body = ("<!doctype html><title>store</title><script>const manifests=" + json.dumps(manifests) + ";"
                        "const done=ok=>chrome.runtime.lastError?'error:'+chrome.runtime.lastError.message:ok;"
                        "window.begin=id=>new Promise(r=>chrome.webstorePrivate.beginInstallWithManifest3({id,manifest:manifests[id]},x=>r(done('ok:'+x))));"
                        "window.complete=id=>new Promise(r=>chrome.webstorePrivate.completeInstall(id,()=>r(done('complete'))));"
                        "</script>").encode()
                mime = "text/html"
            else:
                from urllib.parse import parse_qs, urlsplit
                x = parse_qs(urlsplit(self.path).query).get("x", [""])[0]
                store_id = parse_qs(x).get("id", [""])[0]
                body = STORE_CRXS[store_id].read_bytes()
                mime = "application/x-chrome-extension"
        elif self.path == "/perf":
            # perf-0: text and an inline image give FCP, LCP and a load event.
            body = (b"<!doctype html><title>perf</title><body style='margin:0;font:20px -apple-system'>"
                    b"<h1 style='font-size:64px'>ReArc perf page</h1><p>" + b"Loopback text. " * 200 +
                    b"<p><img width=300 height=200 src='data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22300%22 height=%22200%22%3E%3Crect width=%22300%22 height=%22200%22 fill=%22%232a6%22/%3E%3C/svg%3E'>")
            mime = "text/html"
        elif self.path == "/devtools":
            body = b'<!doctype html><title>devtools-ready</title><body style="margin:0"><p id="pick">select me</p>'
            mime = "text/html"
        elif self.path == "/link-open":
            body = (b'<!doctype html><title>links-ready</title><body style="margin:0">'
                    b'<a href="/link-result" style="position:absolute;left:0;top:10px;width:400px;height:40px">ordinary link</a>'
                    b'<a href="/link-result" rel="noreferrer" style="position:absolute;left:0;top:70px;width:400px;height:40px">no referrer link</a></body>')
            mime = "text/html"
        elif self.path == "/link-result":
            body = b'<!doctype html><title>link-result</title>opened by host'
            mime = "text/html"
        elif self.path.startswith("/save"):
            def field(name, auto):
                return f'<input id="{name}" name="{name}" autocomplete="{auto}">'.encode()
            body = (b'<!doctype html><title>save</title><form id="address" action="/welcome">' +
                    b''.join(field(n,a) for n,a in [('name','name'),('street','street-address'),('city','address-level2'),
                        ('state','address-level1'),('zip','postal-code'),('email','email'),('phone','tel')]) +
                    b'<select id="country" name="country" autocomplete="country"><option value="US" selected>United States</option></select></form>' +
                    b'<form id="card" action="/welcome">' + field('ccname','cc-name') + field('ccnum','cc-number') + field('ccexp','cc-exp') + b'</form>')
            mime = "text/html"
        elif self.path == "/autofill":
            # Fields at fixed CSS positions so the host can check view bounds.
            def field(name, auto, top):
                return (f'<input id="{name}" name="{name}" autocomplete="{auto}" style="position:absolute;'
                        f'left:10px;top:{top}px;width:300px;height:30px;box-sizing:border-box">').encode()
            body = (b'<!doctype html><title>autofill</title><body style="margin:0">'
                    b'<form id="a" action="/welcome" method="get">' + field("name", "name", 10) +
                    field("street", "street-address", 60) + field("city", "address-level2", 110) +
                    field("zip", "postal-code", 160) + field("email", "email", 210) + b'</form>'
                    b'<form id="c" action="/welcome" method="get">' + field("ccname", "cc-name", 300) +
                    field("ccnum", "cc-number", 350) + field("ccexp", "cc-exp", 400) + b'</form>')
            mime = "text/html"
        elif self.path == "/autofill-local":
            body = AUTOFILL_LOCAL_PAGE
            mime = "text/html"
        elif self.path == "/ext":
            body = b"<!doctype html><title>ext</title><p>extension fixture page"
            mime = "text/html"
        elif self.path == "/dbg/sw.js":
            # c_abi_debugger_sessions_host.mm: a shared worker, a target that belongs to no tab.
            body = b"onconnect = (e) => e.ports[0].postMessage('up');"
            mime = "text/javascript"
        elif self.path.startswith("/grp/"):
            # The pages of c_abi_extension_tab_groups_host.mm (tab/116).
            body = b"<!doctype html><title>grp " + self.path[5:].encode() + b"</title><p>grp page"
            mime = "text/html"
        elif self.path.startswith("/dbg/"):
            # The pages of c_abi_debugger_sessions_host.mm; the one on screen starts the shared worker.
            body = (b"<!doctype html><title>dbg " + self.path[5:].encode() + b"</title><p>dbg page" +
                    (b"<script>new SharedWorker('/dbg/sw.js').port.start()</script>" if self.path == "/dbg/home" else b""))
            mime = "text/html"
        elif self.path.startswith("/pwt1/private"):
            # The private window's page (c_abi_otr_visibility_host.mm): its URL and title must
            # reach no extension that is not allowed in Incognito.
            body = b"<!doctype html><title>PWT1 private page title</title><p>private"
            mime = "text/html"
        elif self.path.startswith("/pwt1/home"):
            body = b"<!doctype html><title>PWT1 home</title><p>home"
            mime = "text/html"
        elif self.path.startswith("/agent/"):
            # c_abi_agent_compat_host.mm: the pages an agent extension opens and works in. The OpenAI
            # session page counts visibilitychange from its first script (tab/113: none may fire).
            counter = b"<script>window.vc=0;document.addEventListener('visibilitychange',()=>{window.vc++;});</script>"
            body = (b"<!doctype html><title>agent " + self.path[7:].encode() + b"</title>" +
                    (counter if self.path.startswith("/agent/openai-session") else b"") + b"<p>agent page")
            mime = "text/html"
        elif self.path.startswith("/search?"):
            body = b"<!doctype html><title>ReArc search</title><p>results"
            mime = "text/html"
        elif self.path.startswith("/pending-a"):
            body = PENDING_ADDRESS_PAGE
            mime = "text/html"
        elif self.path == "/find":
            body = b"<!doctype html><title>find</title><p>alpha Alpha ALPHA gamma alpha</p>"
            mime = "text/html"
        elif self.path == "/login":
            body = (b'<!doctype html><title>login</title><form action="/welcome" method="get">'
                    b'<input id="u" name="u" autocomplete="username" style="position:absolute;left:0;top:0;width:300px">'
                    b'<input id="p" name="p" type="password" autocomplete="current-password" style="position:absolute;left:0;top:60px;width:300px">'
                    b'<script>window.__c=[];for(const t of ["mousedown","click","submit"])addEventListener(t,e=>__c.push(t),true)</script>'
                    b'<button id="s" type="submit" style="position:absolute;left:0;top:200px;width:300px;height:100px">Sign in</button></form>')
            mime = "text/html"
        elif self.path.startswith("/welcome"):
            body = b"<!doctype html><title>welcome</title><p>signed in"
            mime = "text/html"
        elif self.path in THEME_PAGES:
            body = THEME_PAGES[self.path]
            mime = "text/html"
        elif self.path.startswith("/capture"):
            body = CAPTURE_PAGE
            mime = "text/html"
        elif self.path.startswith("/fp01"):
            body = BOOST_MARKERS_PAGE
            mime = "text/html"
        elif self.path.startswith("/freeze"):
            body = FREEZE_PAGE
            mime = "text/html"
        elif self.path.split("?")[0] == "/sd-page":
            body = SITE_DATA_PAGE
            mime = "text/html"
        elif self.path == "/sd-frame":
            body = SITE_DATA_FRAME
            mime = "text/html"
        elif self.path == "/sd-cached":
            SITE_DATA_SERIAL[0] += 1
            body = f"serial-{SITE_DATA_SERIAL[0]}".encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Cache-Control", "public, max-age=3600")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        elif self.path.startswith("/dka/count?"):
            from urllib.parse import parse_qs, urlsplit
            tag = parse_qs(urlsplit(self.path).query).get("tag", [""])[0]
            with Fixture.discard_asking_lock:
                counts = {ev: Fixture.discard_asking_beacons.get((tag, ev), 0) for ev in ("beforeunload", "pagehide", "unload")}
            body = json.dumps(counts, separators=(",", ":")).encode()
            mime = "application/json"
        elif self.path.startswith("/dka/page?"):
            from urllib.parse import parse_qs, urlsplit
            tag = parse_qs(urlsplit(self.path).query).get("tag", [""])[0]
            body = DISCARD_ASKING_PAGE.replace(b"TAG", tag.encode())
            mime = "text/html"
        elif self.path == "/dka/probe":
            body = b"<!doctype html><title>dka probe</title><p>beacon counts are read from here"
            mime = "text/html"
        elif self.path.split("?")[0] in DARK_PAGES:
            body = DARK_PAGES[self.path.split("?")[0]]
            mime = "text/html"
        else:
            body = b'''<!doctype html><html><head><link rel="icon" href="/favicon.png"><script>
const pageWorld = typeof rearcSecret === 'undefined';
let hadStyle=false;
new MutationObserver(()=>{
 // A boost's <style> has no name since tab/111 (security FP-01); this page has none of its own.
 const count=document.querySelectorAll('style').length;
 if(count)hadStyle=true;
 else if(hadStyle){
  hadStyle=false;window.dispatchEvent(new PageTransitionEvent('pageshow'));
  document.title='removed:'+document.querySelectorAll('style').length;
 }
}).observe(document.documentElement,{childList:true,subtree:true,attributes:true});
document.addEventListener('DOMContentLoaded',()=>{
 document.title='probe:'+document.documentElement.dataset.start+':'+document.documentElement.dataset.end+':'+pageWorld+':'+getComputedStyle(document.body).backgroundColor;
});
</script></head><body style="margin:0;height:2200px"><a href="https://example.com/peek" style="display:block;width:500px;height:80px">Shift click</a><p>ABI snapshot fixture</p></body></html>'''
            mime = "text/html"
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        if Fixture.suggest_probe and self.path.startswith("/visit-"):
            self.send_header("Set-Cookie", NO_SUGGEST_COOKIE + "; Path=/; Max-Age=600")
        self.end_headers()
        self.wfile.write(body)

    def download(self):
        # small completes; slow trickles for pause/resume/cancel; broken drops
        # the connection early so Chromium interrupts the item.
        name = self.path.rsplit("/", 1)[1]
        size = 65536 if name == "small" or name.startswith("danger-") else 1048576
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        extension = "sh" if name.startswith("danger-") else "bin"
        self.send_header("Content-Disposition", f'attachment; filename="rearc-{name}.{extension}"')
        self.send_header("Content-Length", str(size))
        self.end_headers()
        try:
            if name == "small" or name.startswith("danger-"):
                self.wfile.write(b"a" * size)
            elif name == "slow":
                for _ in range(size // 16384):
                    self.wfile.write(b"s" * 16384)
                    self.wfile.flush()
                    time.sleep(0.05)
            else:
                self.wfile.write(b"b" * 131072)
                self.wfile.flush()
                self.connection.shutdown(socket.SHUT_RDWR)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        self.close_connection = True

    def log_message(self, *args):
        pass


def write_extensions(root):
    """Local unpacked MV3 fixtures for the extensions host (never the real store)."""
    cs = root / "cs"
    cs.mkdir(parents=True, exist_ok=True)
    (cs / "manifest.json").write_text(json.dumps({
        "name": "ReArc content script fixture", "version": "1.0", "manifest_version": 3,
        "background": {"service_worker": "bg.js"},
        "permissions": ["webNavigation", "scripting"],
        "host_permissions": ["http://127.0.0.1/*"],
        "content_scripts": [{"matches": ["http://127.0.0.1/ext*"], "js": ["cs.js"], "run_at": "document_end"}],
        "options_page": "options.html",
    }))
    (cs / "options.html").write_text("<!doctype html><title>options</title>")
    (cs / "cs.js").write_text(
        "const root=document.documentElement;root.dataset.rearcCs='ran';"
        "chrome.runtime.onMessage.addListener((m,s,send)=>{if(m.ping){root.dataset.rearcPing=m.ping;send({pong:1});}});"
        "window.addEventListener('message',e=>{if(e.source===window&&e.data&&e.data.route)chrome.runtime.sendMessage(e.data,r=>{root.dataset.routing=r});});"
        "chrome.runtime.sendMessage({hello:1},r=>{root.dataset.rearcReply=JSON.stringify(r);});")
    (cs / "bg.js").write_text(
        "const nav={};"
        "chrome.webNavigation.onCommitted.addListener(d=>{if(d.frameId===0)nav[d.tabId]=d.url;});"
        "chrome.runtime.onMessage.addListener((m,sender,send)=>{const tabId=sender.tab?sender.tab.id:-1;"
        "if(m.route){(async()=>{"
        "const q=await chrome.tabs.query({currentWindow:true,active:true});if(q.length!==1)throw Error('active query:'+JSON.stringify(q));"
        "const original=q[0],win=await chrome.windows.getCurrent({populate:true});if(win.tabs.length!==1||win.id!==original.windowId)throw Error('window query');"
        "const created=await chrome.tabs.create({url:m.base+'/visit-a',active:false,openerTabId:original.id});"
        "const got=await chrome.tabs.get(created.id);if(got.active||got.windowId!==win.id)throw Error('get');"
        "const updated=await chrome.tabs.update(created.id,{url:m.base+'/visit-b',active:true});if(!updated.active)throw Error('update');"
        "await chrome.runtime.openOptionsPage();"
        "const nw=await chrome.windows.create({url:'about:blank'});if(nw.id===win.id||nw.tabs.length!==1)throw Error('create window');"
        "const list=await chrome.windows.getAll({populate:true});if(list.length!==2)throw Error('window list');"
        "const single=await chrome.windows.get(nw.id,{populate:true});if(single.tabs[0].id!==nw.tabs[0].id)throw Error('window get');"
        "const focused=await chrome.windows.getLastFocused();if(focused.id!==nw.id)throw Error('last focused');"
        "const filtered=await chrome.tabs.query({windowId:nw.id,active:true});if(filtered.length!==1)throw Error('filter');"
        "await chrome.tabs.remove(created.id);await chrome.tabs.remove(nw.tabs[0].id);"
        "try{await chrome.tabs.get(created.id);throw Error('still present')}catch(e){if(e.message==='still present')throw e}"
        "try{await chrome.tabs.create({url:m.base+'/cancel'});throw Error('not cancelled')}catch(e){if(e.message==='not cancelled')throw e}"
        "return 'routing-pass';})().then(r=>send(r),e=>send('failure:'+e.message));return true;}"

        "const fail=p=>p.then(()=>'opened',e=>'error:'+e.message);"
        "Promise.all([fail(chrome.tabs.create({url:'about:blank'})),fail(chrome.runtime.openOptionsPage())])"
        ".then(([create,options])=>send({tabId,nav:nav[tabId]||null,create,options}));"
        "if(tabId>0)chrome.tabs.sendMessage(tabId,{ping:'from-bg'}).then(r=>chrome.scripting.executeScript("
        "{target:{tabId},func:x=>{document.documentElement.dataset.rearcExec=x;},args:[JSON.stringify(r)]}));return true;});")
    act = root / "act"
    act.mkdir(exist_ok=True)
    (act / "manifest.json").write_text(json.dumps({
        "name": "ReArc popup action fixture", "version": "1.0", "manifest_version": 3,
        "background": {"service_worker": "bg.js"},
        "action": {"default_title": "ReArc popup", "default_popup": "popup.html",
                   "default_icon": {"16": "icon16.png", "32": "icon32.png"}},
    }))
    (act / "icon16.png").write_bytes(png_icon(16, (0xd0, 0x30, 0x30)))
    (act / "icon32.png").write_bytes(png_icon(32, (0xd0, 0x30, 0x30)))
    (act / "bg.js").write_text(
        "const badge=()=>{chrome.action.setBadgeText({text:'7'});chrome.action.setBadgeBackgroundColor({color:'#ff0000'});};"
        "chrome.runtime.onInstalled.addListener(badge);chrome.runtime.onStartup.addListener(badge);")
    # 320x180 of content; the popup reports its view type and closes itself.
    (act / "popup.html").write_text(
        "<!doctype html><title>popup</title><body style='margin:0'><div style='width:320px;height:180px'>popup</div>"
        "<script src='popup.js'></script>")
    (act / "popup.js").write_text(
        "document.title='popup:'+chrome.extension.getViews({type:'popup'}).length;setTimeout(()=>window.close(),2500);")
    click = root / "click"
    click.mkdir(exist_ok=True)
    (click / "manifest.json").write_text(json.dumps({
        "name": "ReArc click action fixture", "version": "1.0", "manifest_version": 3,
        "background": {"service_worker": "bg.js"}, "permissions": ["activeTab", "scripting"],
        "action": {"default_title": "ReArc click"},
    }))
    # Only activeTab (granted by the host's run) lets it script the page.
    (click / "bg.js").write_text(
        "chrome.action.onClicked.addListener(tab=>chrome.scripting.executeScript({target:{tabId:tab.id},"
        "func:()=>{document.documentElement.dataset.rearcClicked='yes';}}));")
    drop = root / "drop"
    drop.mkdir(exist_ok=True)
    (drop / "manifest.json").write_text(json.dumps({
        "name": "ReArc dropped CRX fixture", "version": "1.0", "manifest_version": 3,
        "permissions": ["tabs"], "icons": {"128": "icon.png"},
    }))
    (drop / "icon.png").write_bytes(png_icon(128, (0x20, 0x80, 0xd0)))
    crx = root / "dropped.crx"
    os.environ["REARC_DROP_CRX_ID"] = pack_crx3(drop, crx, root / "dropped.pem")
    os.environ["REARC_DROP_CRX"] = str(crx)
    return [cs, act, click]


def write_group_extensions(root):
    """c_abi_extension_tab_groups_host.mm (tab/116): two fixtures, "grp one" and "grp two", the
    same code. The host drives them from its page with chrome.runtime.sendMessage
    (externally_connectable), so no click is needed; each keeps a log of the tab group events it
    receives (tabGroups.onCreated/onUpdated/onRemoved, tabs.onUpdated groupId)."""
    made = []
    for name in ("one", "two"):
        d = root / f"grp-{name}"
        d.mkdir(parents=True, exist_ok=True)
        (d / "manifest.json").write_text(json.dumps({
            "name": f"ReArc grp {name}", "version": "1.0", "manifest_version": 3,
            "background": {"service_worker": "bg.js"}, "permissions": ["tabs", "tabGroups"],
            "action": {"default_title": f"grp {name}"},
            "externally_connectable": {"matches": ["http://127.0.0.1/*"]}}))
        (d / "bg.js").write_text(
            "const log=[];"
            "chrome.tabGroups.onCreated.addListener(g=>log.push({e:'created',id:g.id}));"
            "chrome.tabGroups.onUpdated.addListener(g=>log.push({e:'updated',id:g.id,title:g.title,color:g.color,collapsed:g.collapsed}));"
            "chrome.tabGroups.onRemoved.addListener(g=>log.push({e:'removed',id:g.id}));"
            "chrome.tabs.onUpdated.addListener((id,c)=>{if('groupId' in c)log.push({e:'tabGroup',tab:id,groupId:c.groupId});});"
            "const ops={"
            "tabs:async()=>(await chrome.tabs.query({})).filter(t=>t.url&&t.url.includes('/grp/')).map(t=>({id:t.id,windowId:t.windowId,groupId:t.groupId,url:t.url})),"
            "group:async m=>await chrome.tabs.group(m.groupId!==undefined?{tabIds:m.tabIds,groupId:m.groupId}:{tabIds:m.tabIds}),"
            "ungroup:async m=>{await chrome.tabs.ungroup(m.tabIds);return 'ok';},"
            "update:async m=>{const g=await chrome.tabGroups.update(m.groupId,m.props);return {title:g.title,color:g.color,collapsed:g.collapsed};},"
            "move:async m=>(await chrome.tabGroups.move(m.groupId,{index:-1})).id,"
            "get:async m=>(await chrome.tabGroups.get(m.groupId)).title,"
            "query:async()=>(await chrome.tabGroups.query({})).map(g=>g.id),"
            "log:async()=>log.splice(0)};"
            "chrome.runtime.onMessageExternal.addListener((m,s,reply)=>{ops[m.op](m).then(v=>reply({ok:true,value:v}),"
            "e=>reply({ok:false,error:String(e&&e.message||e)}));return true;});")
        made.append(d)
    return made


def write_debugger_session_extensions(root):
    """c_abi_debugger_sessions_host.mm (tab/112, DB-01): "dbg two" attaches chrome.debugger to the
    clicked tab and holds it; "dbg one" attaches to the same tab, makes a command at once
    (location.hash = cmd1), waits for the host's Stop, attaches again and detaches itself,
    attaches by targetId to the other space's tab and to the page's shared worker, counts what it
    can see of the off-the-record tab, and writes what it saw into the clicked tab."""
    two = root / "dbg-two"
    two.mkdir(parents=True, exist_ok=True)
    (two / "manifest.json").write_text(json.dumps({
        "name": "ReArc dbg two", "version": "1.0", "manifest_version": 3, "background": {"service_worker": "bg.js"},
        "permissions": ["debugger"], "action": {"default_title": "dbg two"}}))
    # Retries: a click can reach the worker while its page is still settling; the attach is what counts.
    (two / "bg.js").write_text(
        "let held=false;chrome.action.onClicked.addListener(async tab=>{if(held)return;"
        "for(let i=0;i<10&&!held;i++){try{await chrome.debugger.attach({tabId:tab.id},'1.3');held=true;}"
        "catch(e){await new Promise(ok=>setTimeout(ok,500));}}});")
    one = root / "dbg-one"
    one.mkdir(parents=True, exist_ok=True)
    (one / "manifest.json").write_text(json.dumps({
        "name": "ReArc dbg one", "version": "1.0", "manifest_version": 3, "background": {"service_worker": "bg.js"},
        "permissions": ["debugger", "tabs", "scripting"], "host_permissions": ["<all_urls>"],
        "action": {"default_title": "dbg one"}}))
    (one / "bg.js").write_text(
        "chrome.action.onClicked.addListener(async tab=>{"
        "const r={};const t={tabId:tab.id};"
        "const detached=new Promise(ok=>{const l=(s,reason)=>{if(s.tabId===tab.id){chrome.debugger.onDetach.removeListener(l);ok(reason);}};"
        "chrome.debugger.onDetach.addListener(l);setTimeout(()=>ok('timeout'),20000);});"
        "try{await chrome.debugger.attach(t,'1.3');"
        "await chrome.debugger.sendCommand(t,'Runtime.evaluate',{expression:\"location.hash='cmd1'\"});r.attach='ok';}"
        "catch(e){r.attach='error:'+e.message;}"
        "r.stopReason=await detached;"
        "try{await chrome.debugger.attach(t,'1.3');await chrome.debugger.detach(t);r.reattach='ok';}catch(e){r.reattach='error:'+e.message;}"
        "const tabs=await chrome.tabs.query({});const hidden=tabs.find(x=>x.url&&x.url.includes('/dbg/other-space'));"
        "r.otrTabs=tabs.filter(x=>x.url&&x.url.includes('/dbg/otr')).length;"
        "const targets=await chrome.debugger.getTargets();"
        "r.otrTargets=targets.filter(x=>x.url&&x.url.includes('/dbg/otr')).length;"
        "try{const tg=targets.find(x=>hidden&&x.tabId===hidden.id);if(!tg)throw new Error('no target for the other tab');"
        "const tt={targetId:tg.id};await chrome.debugger.attach(tt,'1.3');await chrome.debugger.detach(tt);r.targetAttach='ok';}"
        "catch(e){r.targetAttach='error:'+e.message;}"
        "try{const w=targets.find(x=>x.url&&x.url.includes('/dbg/sw.js'));"
        "if(!w)throw new Error('no worker among '+targets.map(x=>x.type+':'+x.url).join(' '));"
        "const tw={targetId:w.id};await chrome.debugger.attach(tw,'1.3');await new Promise(ok=>setTimeout(ok,300));"
        "await chrome.debugger.detach(tw);r.workerAttach='ok';}catch(e){r.workerAttach='error:'+e.message;}"
        "await chrome.scripting.executeScript({target:{tabId:tab.id},func:x=>{document.documentElement.dataset.dbg=x;},args:[JSON.stringify(r)]});});")
    return [one, two]


def write_watcher_extensions(root):
    """Two copies of one local unpacked MV3 "watcher" for c_abi_otr_visibility_host.mm (security
    PW-T1): the tabs permission, a log of the tab events it receives, and on a click on its action
    what tabs.query, windows.getAll, windows.getCurrent, windows.getLastFocused and
    tabs.get(<probe>) give its service worker, written into the clicked tab. The host allows the
    first in Incognito and leaves the second as it is.

    A click in an off-the-record tab, or in one whose address has "popup" in its query, also
    gives that tab a popup (action.setPopup for the tab), so
    the next click there opens popup.html: it writes what windows.getCurrent,
    windows.getLastFocused and tabs.query's currentWindow and lastFocusedWindow give a popup into
    the tab it was opened on (engine tab/110: a popup's current window is its tab's window)."""
    out = []
    for folder, name, key in (("watcher-allowed", "ReArc PW-T1 watcher, allowed in Incognito", "pwt1Allowed"),
                              ("watcher-blind", "ReArc PW-T1 watcher, not allowed in Incognito", "pwt1Blind")):
        directory = root / folder
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "manifest.json").write_text(json.dumps({
            "name": name, "version": "1.0", "manifest_version": 3,
            "background": {"service_worker": "bg.js"},
            "permissions": ["tabs", "activeTab", "scripting", "storage", "tabGroups"],
            "action": {"default_title": name},
            # tab/116: the host asks for a group and a group query from the browser window's page.
            "externally_connectable": {"matches": ["http://127.0.0.1/*"]},
        }))
        # The log is kept in storage.session: a service worker that was stopped in between loses nothing.
        (directory / "bg.js").write_text(
            "const KEY=" + json.dumps(key) + ";"
            "let chain=Promise.resolve();"
            "function note(e){chain=chain.then(async()=>{const {events=[]}=await chrome.storage.session.get('events');"
            "events.push(e);await chrome.storage.session.set({events});});}"
            "chrome.tabs.onCreated.addListener(t=>note({type:'created',id:t.id,url:t.url||t.pendingUrl||'',title:t.title||'',incognito:!!t.incognito}));"
            "chrome.tabs.onUpdated.addListener((id,change,t)=>note({type:'updated',id,url:t.url||'',title:t.title||'',incognito:!!t.incognito}));"
            "chrome.tabs.onActivated.addListener(i=>note({type:'activated',id:i.tabId,windowId:i.windowId}));"
            # tab/116: group a tab, list the groups it can see, read one, ungroup.
            "chrome.runtime.onMessageExternal.addListener((m,s,reply)=>{(async()=>{"
            "if(m.op==='group')return await chrome.tabs.group({tabIds:[m.tabId]});"
            "if(m.op==='groups')return (await chrome.tabGroups.query({})).map(g=>({id:g.id,windowId:g.windowId}));"
            "if(m.op==='get')return (await chrome.tabGroups.get(m.groupId)).id;"
            "if(m.op==='ungroup'){await chrome.tabs.ungroup([m.tabId]);return 'ok';}"
            "throw new Error('op');})().then(v=>reply({ok:true,value:v}),e=>reply({ok:false,error:String(e&&e.message||e)}));return true;});"
            "chrome.action.onClicked.addListener(async tab=>{"
            "await chain;"
            "const probe=Number(new URL(tab.url).searchParams.get('probe'))||-1;"
            "const brief=t=>({id:t.id,url:t.url||'',title:t.title||'',incognito:!!t.incognito,windowId:t.windowId,active:!!t.active});"
            "const tabs=(await chrome.tabs.query({})).map(brief);"
            "const windows=(await chrome.windows.getAll({populate:true})).map(w=>({id:w.id,incognito:!!w.incognito,focused:!!w.focused,tabs:(w.tabs||[]).map(brief)}));"
            "let get;try{const t=await chrome.tabs.get(probe);get={ok:true,...brief(t)};}catch(e){get={ok:false,error:String(e&&e.message||e)};}"
            "const win=async p=>{try{const w=await p;return {id:w.id,incognito:!!w.incognito,focused:!!w.focused};}"
            "catch(e){return {error:String(e&&e.message||e)};}};"
            "const lastFocused=await win(chrome.windows.getLastFocused());"
            "const current=await win(chrome.windows.getCurrent());"
            "const activeCurrent=(await chrome.tabs.query({active:true,currentWindow:true})).map(brief);"
            "const activeLastFocused=(await chrome.tabs.query({active:true,lastFocusedWindow:true})).map(brief);"
            "const allowed=await chrome.extension.isAllowedIncognitoAccess();"
            "const {events=[]}=await chrome.storage.session.get('events');"
            "const report=JSON.stringify({allowed,clicked:brief(tab),tabs,windows,get,lastFocused,current,activeCurrent,activeLastFocused,events});"
            # Before the report is written: the host clicks again as soon as it has read it.
            "if(tab.incognito||new URL(tab.url).searchParams.has('popup')){await chrome.storage.session.set({popupFor:tab.id});"
            "await chrome.action.setPopup({tabId:tab.id,popup:'popup.html'});}"
            "await chrome.scripting.executeScript({target:{tabId:tab.id},func:(k,r)=>{document.documentElement.dataset[k]=r;},args:[KEY,report]});"
            "});")
        (directory / "popup.html").write_text(
            "<!doctype html><title>PWT1 popup</title><body style='margin:0'><div style='width:200px;height:100px'>popup</div>"
            "<script src='popup.js'></script>")
        # The tab to write into is the one the service worker noted, not anything the popup asks
        # the engine for: the report must arrive whatever "current window" resolves to.
        (directory / "popup.js").write_text(
            "const KEY=" + json.dumps(key + "Popup") + ";"
            "(async()=>{"
            "const brief=t=>({id:t.id,url:t.url||'',title:t.title||'',incognito:!!t.incognito,windowId:t.windowId,active:!!t.active});"
            "const win=async p=>{try{const w=await p;return {id:w.id,incognito:!!w.incognito,focused:!!w.focused};}"
            "catch(e){return {error:String(e&&e.message||e)};}};"
            "const current=await win(chrome.windows.getCurrent());"
            "const lastFocused=await win(chrome.windows.getLastFocused());"
            "const activeCurrent=(await chrome.tabs.query({active:true,currentWindow:true})).map(brief);"
            "const activeLastFocused=(await chrome.tabs.query({active:true,lastFocusedWindow:true})).map(brief);"
            "const {popupFor}=await chrome.storage.session.get('popupFor');"
            "const report=JSON.stringify({from:'popup',current,lastFocused,activeCurrent,activeLastFocused});"
            "await chrome.scripting.executeScript({target:{tabId:popupFor},func:(k,r)=>{document.documentElement.dataset[k]=r;},args:[KEY,report]});"
            "})();")
        out.append(directory)
    return out


def write_agent_compat_extension(root):
    """A local unpacked MV3 "agent" for c_abi_agent_compat_host.mm: the APIs an agent extension
    such as Claude in Chrome drives a browser with (windows, tabs, tabGroups, debugger,
    sidePanel, captureVisibleTab, their events). A click on its action runs every call once and
    writes what each gave into the clicked tab (`agentCompat`). It never fails as a whole: each
    call is reported ok or with its error, and a call that does not answer in 8 s as a timeout."""
    directory = root / "agent"
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "manifest.json").write_text(json.dumps({
        "name": "ReArc agent compatibility probe", "version": "1.0", "manifest_version": 3,
        "background": {"service_worker": "bg.js"},
        "permissions": ["tabs", "tabGroups", "debugger", "sidePanel", "scripting", "storage"],
        "host_permissions": ["<all_urls>"],
        "action": {"default_title": "Agent probe"},
        "side_panel": {"default_path": "panel.html"},
    }))
    (directory / "panel.html").write_text("<!doctype html><title>agent panel</title><p>panel")
    (directory / "bg.js").write_text(
        "const within=(p,ms=8000)=>Promise.race([p,new Promise((_,no)=>setTimeout(()=>no(new Error('timeout')),ms))]);"
        "chrome.action.onClicked.addListener(tab=>{"
        # sidePanel.open needs the click's user gesture: asked before the first await.
        "let panel;try{panel=within(chrome.sidePanel.open({tabId:tab.id})).then(()=>'ok',e=>'error:'+e.message);}"
        "catch(e){panel=Promise.resolve('error:'+e.message);}"
        "run(tab,panel);});"
        "async function run(tab,panel){"
        "const r={};"
        "const step=async(name,f)=>{try{r[name]={ok:true,value:await within(f())};}catch(e){r[name]={ok:false,error:String(e&&e.message||e)};}};"
        "const origin=new URL(tab.url).origin;"
        "r.clicked={id:tab.id,windowId:tab.windowId};"
        "r.sidePanelOpen=await panel;"
        "await step('sidePanelOptions',async()=>{await chrome.sidePanel.setPanelBehavior({openPanelOnActionClick:false});"
        "await chrome.sidePanel.setOptions({tabId:tab.id,path:'panel.html',enabled:true});return (await chrome.sidePanel.getOptions({tabId:tab.id})).path;});"
        "const events={};"
        "for(const [ns,ev] of [['windows','onCreated'],['windows','onRemoved'],['windows','onFocusChanged'],['windows','onBoundsChanged'],"
        "['tabs','onCreated'],['tabs','onUpdated'],['tabs','onActivated'],['tabs','onRemoved'],['tabs','onAttached'],['tabs','onDetached'],"
        "['tabGroups','onCreated'],['tabGroups','onUpdated'],['tabGroups','onRemoved'],['debugger','onDetach'],['debugger','onEvent'],"
        "['sidePanel','onOpened'],['sidePanel','onClosed']]){"
        "const key=ns+'.'+ev;try{events[key]=0;chrome[ns][ev].addListener(()=>{events[key]++;});}catch(e){events[key]='error:'+e.message;}}"
        "r.events=events;"
        "await step('windowsGetAll',async()=>(await chrome.windows.getAll({populate:true})).map(w=>({id:w.id,focused:w.focused,tabs:w.tabs.length,type:w.type})));"
        "await step('windowsGetCurrent',async()=>(await chrome.windows.getCurrent()).id);"
        "await step('windowsGetLastFocused',async()=>(await chrome.windows.getLastFocused()).id);"
        "let nw,second,group;"
        "await step('windowsCreate',async()=>{nw=await chrome.windows.create({url:origin+'/agent/first',focused:true,type:'normal'});"
        "return {id:nw.id,tabs:nw.tabs.map(t=>t.id),type:nw.type};});"
        "if(nw)await step('tabsCreateInWindow',async()=>{second=await chrome.tabs.create({windowId:nw.id,url:origin+'/agent/second',active:false});"
        "return {id:second.id,windowId:second.windowId};});"
        "if(nw&&second)await step('tabsGroup',async()=>{group=await chrome.tabs.group({tabIds:[nw.tabs[0].id,second.id]});return group;});"
        "if(group!==undefined){"
        "await step('tabGroupsUpdate',async()=>{const g=await chrome.tabGroups.update(group,{title:'Agent',color:'yellow'});return {title:g.title,color:g.color,windowId:g.windowId};});"
        "await step('tabGroupsQuery',async()=>(await chrome.tabGroups.query({windowId:nw.id})).length);"
        "await step('tabsQueryGroup',async()=>(await chrome.tabs.query({groupId:group})).length);"
        "await step('tabsUngroup',async()=>{await chrome.tabs.ungroup(second.id);return (await chrome.tabs.get(second.id)).groupId;});}"
        "if(nw)await step('windowsUpdateFocused',async()=>{const w=await chrome.windows.update(nw.id,{focused:true});return {id:w.id,focused:w.focused};});"
        # chrome.debugger in three steps, so a screenshot that never comes does not hide the attach.
        "const debug=async(prefix,tabId)=>{const t={tabId};"
        "await step(prefix+'Attach',async()=>{await chrome.debugger.attach(t,'1.3');"
        "return (await chrome.debugger.sendCommand(t,'Runtime.evaluate',{expression:'6*7',returnByValue:true})).result.value;});"
        "if(!r[prefix+'Attach'].ok)return;"
        "await step(prefix+'Screenshot',async()=>(await within(chrome.debugger.sendCommand(t,'Page.captureScreenshot',{format:'png'}),5000)).data.length);"
        "await step(prefix+'Detach',async()=>{await chrome.debugger.detach(t);return 'detached';});};"
        "if(nw)await debug('debugger',nw.tabs[0].id);"
        "await step('debuggerTargets',async()=>(await chrome.debugger.getTargets()).filter(t=>t.tabId!==undefined).length);"
        "await step('captureVisibleTab',async()=>(await chrome.tabs.captureVisibleTab(tab.windowId,{format:'png'})).length);"
        "const pause=()=>new Promise(ok=>setTimeout(ok,700));"
        "await pause();"
        "await step('captureVisibleTabCurrent',async()=>(await chrome.tabs.captureVisibleTab({format:'png'})).length);"
        # The other space: a window whose tabs are not on screen (the host gives them no view).
        "const windows=await chrome.windows.getAll({populate:true});"
        "const hidden=windows.find(w=>w.id!==tab.windowId&&(!nw||w.id!==nw.id));"
        "r.hiddenWindow=hidden?{id:hidden.id,tabs:hidden.tabs.length}:null;"
        "if(hidden){"
        "await pause();"
        "await step('captureVisibleTabHiddenWindow',async()=>(await chrome.tabs.captureVisibleTab(hidden.id,{format:'png'})).length);"
        "await debug('debuggerHiddenTab',hidden.tabs[0].id);}"
        "if(nw)await step('windowsRemove',async()=>{await chrome.windows.remove(nw.id);return 'removed';});"
        "for(const id of [second&&second.id,nw&&nw.tabs[0].id])if(id){try{await within(chrome.tabs.remove(id),3000);}catch(e){}}"
        # Events are counted as they come; the last ones (tabs closed) are given a moment.
        "await new Promise(ok=>setTimeout(ok,1000));"
        "await chrome.scripting.executeScript({target:{tabId:tab.id},func:x=>{document.documentElement.dataset.agentCompat=x;},args:[JSON.stringify(r)]});}")
    return [directory]


def write_agent_compat_openai_extension(root):
    """The same probe, making the calls OpenAI's ChatGPT extension makes (Web Store
    hehggadaopoacecdllhhajmbjkdcmajg, 1.26.1120.11331, read from its package, never run): a tab
    opened unselected in an existing window, an unfocused windows.create read through tabs.find,
    one titled group per session, chrome.debugger on {tabId} and {targetId} with the CDP domains it
    uses (no captureVisibleTab), scripting, the side panel, an offscreen document, its native host,
    and the read-only browser data it lists. Never a notification: it would show on the screen."""
    directory = root / "agent"
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "manifest.json").write_text(json.dumps({
        "name": "ReArc agent compatibility probe", "version": "1.0", "manifest_version": 3,
        "background": {"service_worker": "bg.js"},
        "permissions": ["tabs", "tabGroups", "debugger", "scripting", "sidePanel", "offscreen", "nativeMessaging",
                        "webNavigation", "bookmarks", "history", "sessions", "topSites", "downloads", "storage"],
        "host_permissions": ["<all_urls>"],
        "action": {"default_title": "Agent probe"},
        "side_panel": {"default_path": "panel.html"},
    }))
    (directory / "panel.html").write_text("<!doctype html><title>agent panel</title><p>panel")
    (directory / "offscreen.html").write_text("<!doctype html><title>offscreen</title><script src=offscreen.js></script>")
    (directory / "offscreen.js").write_text("chrome.runtime.sendMessage({offscreen: 'up'});")
    (directory / "bg.js").write_text(
        "const within=(p,ms=8000)=>Promise.race([p,new Promise((_,no)=>setTimeout(()=>no(new Error('timeout')),ms))]);"
        "let offscreenUp=0;chrome.runtime.onMessage.addListener(m=>{if(m&&m.offscreen)offscreenUp++;});"
        "chrome.action.onClicked.addListener(tab=>{"
        "let panel;try{panel=within(chrome.sidePanel.open({tabId:tab.id})).then(()=>'ok',e=>'error:'+e.message);}"
        "catch(e){panel=Promise.resolve('error:'+e.message);}"
        "run(tab,panel);});"
        "async function run(tab,panel){"
        "const r={};"
        "const step=async(name,f,ms)=>{try{r[name]={ok:true,value:await within(f(),ms)};}catch(e){r[name]={ok:false,error:String(e&&e.message||e)};}};"
        "const origin=new URL(tab.url).origin;"
        "r.clicked={id:tab.id,windowId:tab.windowId};r.sidePanelOpen=await panel;"
        "const events={};"
        "for(const [ns,ev] of [['windows','onFocusChanged'],['tabs','onCreated'],['tabs','onUpdated'],['tabs','onActivated'],"
        "['tabs','onRemoved'],['tabs','onMoved'],['tabs','onAttached'],['tabs','onDetached'],['tabs','onReplaced'],"
        "['tabGroups','onRemoved'],['debugger','onDetach'],['debugger','onEvent'],['webNavigation','onCommitted'],['webNavigation','onCompleted'],"
        "['sidePanel','onOpened'],['sidePanel','onClosed']]){"
        "const key=ns+'.'+ev;try{events[key]=0;chrome[ns][ev].addListener(()=>{events[key]++;});}catch(e){events[key]='error:'+e.message;}}"
        "r.events=events;"
        # Its session tab: an existing normal window, a tab opened unselected (it asks for about:blank, then navigates).
        "let t1,win,group;"
        "await step('windowsGetLastFocused',async()=>(await chrome.windows.getLastFocused()).id);"
        "await step('tabsCreateUnselected',async()=>{t1=await chrome.tabs.create({windowId:tab.windowId,active:false,url:origin+'/agent/openai-session'});"
        "return {id:t1.id,windowId:t1.windowId,active:t1.active};});"
        # Only with no normal window: windows.create unfocused, its tab found in the answer's tabs.
        "await step('windowsCreateUnfocused',async()=>{win=await chrome.windows.create({focused:false,type:'normal',url:origin+'/agent/openai-window'});"
        "const found=(win.tabs||[]).find(t=>t.id!==undefined);return {id:win.id,focused:win.focused,tabs:(win.tabs||[]).map(t=>t.id),found:found?found.id:null};});"
        "if(win)await step('tabsQueryWindow',async()=>(await chrome.tabs.query({windowId:win.id})).length);"
        "if(win)await step('windowsUpdateFocused',async()=>{const w=await chrome.windows.update(win.id,{focused:true});return {id:w.id,focused:w.focused};});"
        # tab/113: the unselected session tab has its window's size, and its page is still hidden.
        "if(t1)await step('sessionTabPage',async()=>(await chrome.scripting.executeScript({target:{tabId:t1.id},world:'MAIN',"
        "func:()=>({state:document.visibilityState,changes:window.vc,w:innerWidth,h:innerHeight})}))[0].result);"
        "if(t1)await step('tabsGroup',async()=>{group=await chrome.tabs.group({tabIds:[t1.id]});return group;});"
        "if(group!==undefined){"
        "await step('tabGroupsUpdate',async()=>{const g=await chrome.tabGroups.update(group,{title:'ChatGPT',color:'blue'});return {title:g.title,color:g.color};});"
        "await step('tabGroupsGet',async()=>(await chrome.tabGroups.get(group)).title);"
        "await step('tabGroupsMove',async()=>(await chrome.tabGroups.move(group,{index:-1})).id===group);"
        "await step('tabsMove',async()=>{const m=await chrome.tabs.move(t1.id,{index:-1});return (Array.isArray(m)?m[0]:m).index;});"
        # tab/114: a reorder the host accepts; another window, the host's call (it declines); the
        # off-the-record window (5) this extension may not see, refused before the host is asked.
        "await step('tabsMoveReorder',async()=>{const m=await chrome.tabs.move(t1.id,{index:0});return {index:m.index,active:m.active,windowId:m.windowId};});"
        "await step('tabsMoveOtherWindow',async()=>{const ws=await chrome.windows.getAll();const other=ws.find(w=>w.id!==t1.windowId&&(!win||w.id!==win.id));"
        "if(!other)throw new Error('no other window');await chrome.tabs.move(t1.id,{windowId:other.id,index:-1});return 'moved';});"
        "await step('tabsMoveOtr',async()=>{await chrome.tabs.move(t1.id,{windowId:5,index:-1});return 'moved';});"
        "await step('tabsUngroup',async()=>{await chrome.tabs.ungroup(t1.id);return (await chrome.tabs.get(t1.id)).groupId;});}"
        # chrome.debugger on the session tab, with the CDP it uses for reading and acting.
        "const cdp=(t,m,p,ms)=>within(chrome.debugger.sendCommand(t,m,p||{}),ms||5000);"
        "if(t1){const t={tabId:t1.id};"
        "await step('debuggerAttach',async()=>{await chrome.debugger.attach(t,'1.3');return (await cdp(t,'Runtime.evaluate',{expression:'6*7',returnByValue:true})).result.value;});"
        "if(r.debuggerAttach.ok){"
        "await step('cdpDOMSnapshot',async()=>(await cdp(t,'DOMSnapshot.captureSnapshot',{computedStyles:[]})).documents.length);"
        "await step('cdpAXTree',async()=>(await cdp(t,'Accessibility.getFullAXTree')).nodes.length);"
        "await step('cdpScreenshot',async()=>{const t0=Date.now();const n=(await cdp(t,'Page.captureScreenshot',{format:'png'},15000)).data.length;return {bytes:n,ms:Date.now()-t0};},20000);"
        # How long each mouse event takes on the never-shown session tab, and whether the page got it.
        # A hidden page draws no frames, so the renderer holds a mouse move (rAF-aligned) until its
        # fallback timer, kMaxRafDelay, 5 s; a press or release goes at once. Chrome does the same
        # for a background tab (main_thread_event_queue.cc).
        "const mouseTiming=async(tt)=>{const out={};"
        "out.size=(await cdp(tt,'Runtime.evaluate',{expression:'innerWidth+\\'x\\'+innerHeight',returnByValue:true})).result.value;"
        "await cdp(tt,'Runtime.evaluate',{expression:'window.__m={move:0,down:0,up:0,click:0};for(const k of [\\'mousemove\\',\\'mousedown\\',\\'mouseup\\',\\'click\\'])addEventListener(k,()=>__m[k.replace(\\'mouse\\',\\'\\')]++,true);1'});"
        "for(const [type,extra] of [['mouseMoved',{}],['mousePressed',{button:'left',clickCount:1}],['mouseReleased',{button:'left',clickCount:1}],['mouseMoved',{}]]){"
        "const t0=Date.now();try{await cdp(tt,'Input.dispatchMouseEvent',Object.assign({type,x:20,y:20},extra),12000);out[type+(out[type]!==undefined?'2':'')]=Date.now()-t0;}"
        "catch(e){out[type+(out[type]!==undefined?'2':'')]='timeout '+(Date.now()-t0);}}"
        "out.page=(await cdp(tt,'Runtime.evaluate',{expression:'JSON.stringify(__m)',returnByValue:true})).result.value;return out;};"
        "await step('cdpMouseTiming',()=>mouseTiming(t),60000);"
        "await step('cdpInsertText',async()=>{await cdp(t,'Input.insertText',{text:''});return 'ok';});"
        "await step('cdpAutoAttachFlat',async()=>{await cdp(t,'Target.setAutoAttach',{autoAttach:true,waitForDebuggerOnStart:false,flatten:true});return 'ok';});"
        "await step('cdpCookies',async()=>(await cdp(t,'Network.getCookies')).cookies.length);"
        "await step('cdpBrowserVersion',async()=>(await cdp(t,'Browser.getVersion')).product);"
        "await step('debuggerDetach',async()=>{await chrome.debugger.detach(t);return 'detached';});}"
        "await step('debuggerTargetAttach',async()=>{const all=await chrome.debugger.getTargets();"
        "const target=all.find(x=>x.tabId===t1.id);if(!target)throw new Error('no target for the tab among '+all.length);"
        "const tt={targetId:target.id};await chrome.debugger.attach(tt,'1.3');"
        "const v=(await cdp(tt,'Runtime.evaluate',{expression:'7*6',returnByValue:true})).result.value;await chrome.debugger.detach(tt);return v;});}"
        "if(t1)await step('scriptingExecute',async()=>(await chrome.scripting.executeScript({target:{tabId:t1.id},func:()=>document.title}))[0].result);"
        "await step('sidePanelOptions',async()=>{await chrome.sidePanel.setPanelBehavior({openPanelOnActionClick:false});"
        "await chrome.sidePanel.setOptions({tabId:tab.id,path:'panel.html',enabled:true});return (await chrome.sidePanel.getOptions({tabId:tab.id})).path;});"
        "await step('offscreenCreate',async()=>{await chrome.offscreen.createDocument({url:'offscreen.html',reasons:['IFRAME_SCRIPTING','WORKERS'],justification:'probe'});"
        "await new Promise(ok=>setTimeout(ok,1000));return {contexts:(await chrome.runtime.getContexts({contextTypes:['OFFSCREEN_DOCUMENT']})).length,messages:offscreenUp};});"
        "await step('offscreenClose',async()=>{await chrome.offscreen.closeDocument();return 'closed';});"
        # Its desktop host: nothing installed for it in a test profile, so the port must close at once.
        "await step('connectNative',()=>new Promise(ok=>{const port=chrome.runtime.connectNative('com.openai.codexextension');"
        "port.onDisconnect.addListener(()=>ok('disconnected: '+(chrome.runtime.lastError?chrome.runtime.lastError.message:'')));}));"
        "await step('bookmarksTree',async()=>(await chrome.bookmarks.getTree()).length);"
        "await step('historySearch',async()=>(await chrome.history.search({text:'',maxResults:5})).length);"
        "await step('sessionsRecentlyClosed',async()=>(await chrome.sessions.getRecentlyClosed({maxResults:5})).length);"
        "await step('topSites',async()=>(await chrome.topSites.get()).length);"
        "if(t1)await step('webNavigationFrames',async()=>(await chrome.webNavigation.getAllFrames({tabId:t1.id})).length);"
        "await step('downloadsSearch',async()=>(await chrome.downloads.search({limit:1})).length);"
        "await step('windowsGetAll',async()=>(await chrome.windows.getAll({populate:true})).map(w=>({id:w.id,focused:w.focused,tabs:w.tabs.length})));"
        "for(const id of [t1&&t1.id,win&&win.tabs&&win.tabs[0]&&win.tabs[0].id])if(id){try{await within(chrome.tabs.remove(id),3000);}catch(e){}}"
        "await new Promise(ok=>setTimeout(ok,1000));"
        "await chrome.scripting.executeScript({target:{tabId:tab.id},func:x=>{document.documentElement.dataset.agentCompat=x;},args:[JSON.stringify(r)]});}")
    return [directory]


def pack_crx3(source, out, key):
    """Packs `source` as a CRX3 signed with a fresh local RSA key (openssl).
    Returns the extension ID. Test-only: no publisher proof, so Chromium
    accepts it only through off-store paths (chrome://extensions drops)."""
    import io, zipfile, hashlib
    subprocess.run(["openssl", "genrsa", "-out", str(key), "2048"], check=True, capture_output=True)
    public = subprocess.run(["openssl", "rsa", "-in", str(key), "-pubout", "-outform", "DER"],
                            check=True, capture_output=True).stdout
    crx_id = hashlib.sha256(public).digest()[:16]
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for item in sorted(source.rglob("*")):
            if item.is_file():
                archive.write(item, item.relative_to(source).as_posix())
    archive = buffer.getvalue()
    def varint(n):
        out = b""
        while True:
            byte = n & 0x7f
            n >>= 7
            out += bytes([byte | (0x80 if n else 0)])
            if not n:
                return out
    def field(number, data):
        return varint(number << 3 | 2) + varint(len(data)) + data
    signed = field(1, crx_id)
    message = b"CRX3 SignedData\x00" + struct.pack("<I", len(signed)) + signed + archive
    signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(key)], input=message,
                               check=True, capture_output=True).stdout
    header = field(2, field(1, public) + field(2, signature)) + field(10000, signed)
    out.write_bytes(b"Cr24" + struct.pack("<II", 3, len(header)) + header + archive)
    return "".join(chr(97 + (b >> 4)) + chr(97 + (b & 15)) for b in crx_id)


def png_icon(size, rgb):
    row = b"\0" + bytes(rgb) * size
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(row * size)) + chunk(b"IEND", b""))


def https_fixture(workspace):
    """Loopback HTTPS for secure-context autofill (cards). The self-signed
    certificate is accepted only through --ignore-certificate-errors-spki-list
    for this run; nothing reaches the Keychain."""
    import base64, hashlib, ssl
    key, cert = workspace / "https-key.pem", workspace / "https-cert.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key),
                    "-out", str(cert), "-days", "2", "-subj", "/CN=127.0.0.1"], check=True, capture_output=True)
    public = subprocess.run(["openssl", "x509", "-in", str(cert), "-pubkey", "-noout"], check=True, capture_output=True).stdout
    der = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "DER"], input=public, check=True, capture_output=True).stdout
    spki = base64.b64encode(hashlib.sha256(der).digest()).decode()
    server = ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(cert), str(key))
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, spki


CLIENT_CERTS = SRC / "net/data/ssl/certificates"


class MutualTLS(BaseHTTPRequestHandler):
    """Loopback HTTPS that requires a client certificate chaining to
    net/data's C Root CA and echoes the presented leaf's CN."""
    served = []
    handshake_failures = 0

    def handle(self):
        import ssl
        self.request.settimeout(60)
        try:
            self.request.do_handshake()
        except (ssl.SSLError, OSError):
            MutualTLS.handshake_failures += 1  # Aborted selection or closed tab.
            return
        super().handle()

    def do_GET(self):
        subject = dict(item[0] for item in self.request.getpeercert()["subject"])
        cn = subject["commonName"]
        if self.path != "/favicon.ico":
            MutualTLS.served.append((self.headers.get("Host", ""), self.path, cn))
        body = f"<!doctype html><title>mtls:{cn}:{self.path}</title><p>{cn}".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def mtls_fixture(workspace):
    """Two loopback mutual-TLS ports (separate client-auth cache keys). The
    server certificate is accepted only by its per-run SPKI exception."""
    import base64, hashlib, ssl
    key, cert = workspace / "mtls-key.pem", workspace / "mtls-cert.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key),
                    "-out", str(cert), "-days", "2", "-subj", "/CN=127.0.0.1"], check=True, capture_output=True)
    public = subprocess.run(["openssl", "x509", "-in", str(cert), "-pubkey", "-noout"], check=True, capture_output=True).stdout
    der = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "DER"], input=public, check=True, capture_output=True).stdout
    spki = base64.b64encode(hashlib.sha256(der).digest()).decode()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(cert), str(key))
    context.verify_mode = ssl.CERT_REQUIRED
    context.load_verify_locations(str(CLIENT_CERTS / "client_root_ca.pem"))
    servers = []
    for _ in range(2):
        server = ThreadingHTTPServer(("127.0.0.1", 0), MutualTLS)
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        servers.append(server)
    fingerprints = {name: hashlib.sha256(subprocess.run(["openssl", "x509", "-in", str(CLIENT_CERTS / f"{name}.pem"), "-outform", "DER"],
                                                        check=True, capture_output=True).stdout).hexdigest().upper()
                    for name in ("client_1", "client_2")}
    return servers, spki, fingerprints


NETWORK_AUDIT = []
LOOPBACK = {"127.0.0.1", "localhost", "[::1]", "::1"}
# Wave 18f: test processes reach no outside service (Google or otherwise).
# Chromium's background services are switched off, and any remaining lookup
# of a non-loopback name fails locally instead of resolving.
# ABI 1.51 page_theme_color: a declared colour, none over a #1f2023 top bar,
# and a colour a script adds after the load (c_abi_theme_host.mm).
THEME_BAR = b'<body style="margin:0;height:3000px"><div style="height:60px;background:#1f2023"></div><p>theme fixture</p></body>'
THEME_PAGES = {
    "/theme-meta": b'<!doctype html><title>probe:meta</title><meta name="theme-color" content="#336699">' + THEME_BAR,
    "/theme-none": b'<!doctype html><title>probe:none</title>' + THEME_BAR,
    "/theme-script": b'<!doctype html><title>probe:script</title><script>setTimeout(()=>{const m=document.createElement("meta");'
                     b'm.name="theme-color";m.content="#00ff00";document.head.append(m)},300)</script>' + THEME_BAR,
}

NO_OUTSIDE_NETWORK = [
    "--disable-background-networking", "--disable-component-update",
    "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost",
]

# Chromium's IPv6 reachability probe (HostResolverManager::StartIPv6ReachabilityCheck) connect()s a
# UDP socket to [2001:4860:4860::8888]:443 before every host lookup, whatever the resolver rules.
# It sends nothing, but when the Mac has an IPv6 route the attempt leaves it, and a firewall such as
# Little Snitch asks about the newly built engine (2026-11-30 21:23; nobody may answer for the
# owner). Two guards (security PRE-tab-117-no-ipv6-probe.md):
# - before each kind, no IPv6 route to that address (`route -n get -inet6`): the attempt fails
#   inside the Mac (-109), as in every passing run. With a route the kind is not started;
# - tab/117's test switch turns the probe off on an engine that has it (kept only after
#   ReArcEngineAllowTestSwitches), and then the audit is strict: any outside destination fails.
IPV6_PROBE_ADDRESS = "2001:4860:4860::8888"
NO_IPV6_PROBE_SWITCH = "--rearc-test-no-ipv6-probe"


# no_ipv6_probe phases 2 and 3: a --disable-features naming the probe's feature, which the bridge
# removes from every launch (only the test switch turns the probe off), so the probe must still run.
# Every phase asks for the test switches: a launch without them has no resolver rules, and Chromium
# fetches clients2.google.com/time as it starts (seen 2026-11-30 21:54, the one time it was tried),
# so such a launch is never made.
NO_IPV6_PROBE_FEATURE_ARGS = {
    0: [], 1: [],
    2: ["--disable-features=ReArcIPv6ReachabilityProbe"],
    3: ["-disable-features=ReArcIPv6ReachabilityProbe<ReArcStudy"],
}


def probe_attempts(path):
    """The net errors of the reachability probe's UDP connects to the probe address (0 = connected)."""
    log = json.loads(path.read_text(errors="replace"))
    names = {v: k for k, v in log["constants"]["logEventTypes"].items()}
    connects = [e for e in log["events"] if names.get(e["type"]) == "UDP_CONNECT"]
    sockets = {e["source"]["id"] for e in connects if IPV6_PROBE_ADDRESS in e.get("params", {}).get("address", "")}
    # The connect's end event (phase 2) carries net_error when it failed.
    results = [e.get("params", {}).get("net_error", 0) for e in connects
               if e["source"]["id"] in sockets and e.get("phase") == 2]
    return sockets, results


# Chromium's own after-exit processes, which may outlive the host briefly (security PIN-159
# addendum 8): this run's crash handler, and its helper that deletes the code-sign clone at exit.
# Matched by executable path inside this run's engine copy, never by name.
FAST_QUIT_EXEMPT_UNTIL = 5.0


def fast_quit_exempt(workspace, executable, command):
    framework = workspace / "Chromium.app/Contents/Frameworks/Chromium Framework.framework"
    try:
        path = Path(executable).resolve()
    except OSError:
        return None
    if not path.is_relative_to(framework.resolve()):
        return None
    if path.name == "chrome_crashpad_handler" and path.parent.name == "Helpers":
        return "chrome_crashpad_handler"
    if (path.name == "Chromium Helper" and path.parent.name == "MacOS"
            and path.parent.parent.parent.name == "Chromium Helper.app"
            and re.search(r"(^| )--type=code-sign-clone-cleanup( |$)", command)):
        return "code-sign-clone-cleanup"
    return None


def check_fast_quit_left_nothing(workspace, profile, quit_at):
    """fast_quit's correctness, whatever its time bound (security PIN-159 addenda 5 and 8): 2 s after
    the host has returned, no process of this run's engine is left but the two exempt kinds, which
    must be gone by 5 s; and nothing in the profile is written after the quit."""
    def engine_processes():
        # By executable path, and also any process whose command line names this run's copy.
        listing = subprocess.run(["ps", "-ax", "-o", "pid=,comm="], capture_output=True, text=True).stdout
        roots = (str(workspace / "Chromium.app"), str((workspace / "Chromium.app").resolve()))
        named = set(subprocess.run(["pgrep", "-f", roots[0]], capture_output=True, text=True).stdout.split())
        found = {}
        for line in listing.splitlines():
            pid, _, executable = line.strip().partition(" ")
            if any(root in executable for root in roots) or pid in named:
                command = subprocess.run(["ps", "-o", "command=", "-p", pid], capture_output=True, text=True).stdout.strip()
                found[pid] = (executable.strip(), command)
        return found
    time.sleep(max(0.0, quit_at + 2 - time.time()))
    left = engine_processes()
    exempt, others = {}, {}
    for pid, (executable, command) in left.items():
        kind = fast_quit_exempt(workspace, executable, command)
        if kind:
            exempt[pid] = kind
        else:
            process_type = re.search(r"--type=([\w-]+)", command)
            others[pid] = f"{Path(executable).name} type={process_type.group(1) if process_type else '-'}"
    for pid, what in others.items():
        print(f"FAST QUIT left at 2 s: pid {pid} {what}", flush=True)
    gone = {}
    while exempt.keys() - gone.keys() and time.time() < quit_at + FAST_QUIT_EXEMPT_UNTIL:
        now = engine_processes()
        for pid in exempt.keys() - gone.keys():
            if pid not in now:
                gone[pid] = time.time() - quit_at
        time.sleep(0.1)
    for pid, kind in exempt.items():
        when = f"gone {gone[pid]:.1f} s after the host returned" if pid in gone else f"still there at {FAST_QUIT_EXEMPT_UNTIL:.0f} s"
        print(f"FAST QUIT exempt: pid {pid} {kind}, {when}", flush=True)
    late = [str(p.relative_to(profile)) for p in profile.rglob("*")
            if p.is_file() and not p.is_symlink() and p.stat().st_mtime > quit_at + 0.5]
    assert not others, f"fast_quit: engine processes left after the quit: {others} (profile files written after the quit: {late[:10]})"
    lingering = sorted(exempt.keys() - gone.keys())
    assert not lingering, f"fast_quit: exempt processes still there {FAST_QUIT_EXEMPT_UNTIL:.0f} s after the quit: {lingering}"
    assert not late, f"fast_quit: profile files written after the quit: {late[:10]}"
    print("FAST QUIT no engine process left (the crash handler and the code-sign clone cleanup gone within 5 s) "
          "and no profile write after the quit PASS", flush=True)


def check_no_ipv6_probe(phase, text, netlog):
    """Security PRE-tab-117 condition 6: with the switch no probe and no outside socket; without it
    the probe still runs (a -109 failure counts); a --disable-features naming the feature, in either
    switch form and with a trial suffix, changes nothing."""
    sockets, results = probe_attempts(netlog)
    dropped = f"ReArc engine: ignoring launch switch {NO_IPV6_PROBE_SWITCH}" in text
    if phase == 0:
        assert not sockets and not dropped, (sockets, dropped)
        print("With the allow and the switch: no probe socket, and no outside socket at all (strict audit) PASS", flush=True)
        return
    assert sockets, f"phase {phase}: no probe socket in {netlog}"
    assert not dropped, "the test switch was dropped although the host asked for test switches"
    if phase == 1:
        print(f"Without the switch the probe still runs: {len(sockets)} socket(s), results {sorted(set(results))} PASS", flush=True)
    else:
        assert "ReArc engine: ignoring disabled feature ReArcIPv6ReachabilityProbe" in text, "not removed"
        form = "--disable-features" if phase == 2 else "-disable-features with a trial suffix"
        print(f"{form} naming the feature loses it, and the probe runs (results {sorted(set(results))}) PASS", flush=True)


class LsofSample:
    """Security PRE-tab-117 condition 5, once per engine out dir with the full kind set
    (REARC_LSOF_SAMPLE=1): every 2 s, the internet sockets of every process run from this run's
    clone folder (`lsof -i -n -P`). The net log misses lookups through the system resolver and
    sockets outside the network service; this does not. Any socket to an address that is not
    loopback fails the run. A socket with no peer (a listener) is recorded and named; mDNS
    (port 5353) would be the only one allowed by name, and is reported if it appears."""

    def __init__(self, workspace):
        self.workspace, self.lines, self.samples, self.kind = str(workspace), {}, 0, ""
        self.stopping = threading.Event()
        self.thread = threading.Thread(target=self.run, daemon=True)

    def run(self):
        while not self.stopping.wait(2):
            pids = subprocess.run(["pgrep", "-f", self.workspace], capture_output=True, text=True).stdout.split()
            if not pids:
                continue
            out = subprocess.run(["lsof", "-i", "-n", "-P", "-a", "-p", ",".join(pids)], capture_output=True, text=True).stdout
            self.samples += 1
            for line in out.splitlines()[1:]:
                fields = line.split()
                if len(fields) >= 9:
                    # command, type, protocol, name ("a->b (STATE)"): pids and fds vary.
                    key = " ".join([fields[0], fields[4], fields[7], " ".join(fields[8:])])
                    self.lines.setdefault(key, set()).add(self.kind)

    @staticmethod
    def loopback(endpoint):
        host = endpoint.rsplit(":", 1)[0]
        return host.startswith("127.") or host in ("[::1]", "localhost")

    def report(self, out, kinds):
        outside, listeners = [], []
        for key, seen in sorted(self.lines.items()):
            name = key.split(" ", 3)[3]
            if "->" in name:
                local, peer = name.split(" ")[0].split("->")
                if not self.loopback(peer):
                    outside.append((key, sorted(seen)))
            elif not self.loopback(name.split(" ")[0]):
                listeners.append((key, sorted(seen)))
        binary = next((out / "Chromium.app/Contents/Frameworks").glob("Chromium Framework.framework/Versions/*/Chromium Framework"))
        stat = binary.stat()
        record = ENGINE / "lsof-sample.log"
        with record.open("w") as f:
            f.write(f"engine {out} framework size {stat.st_size} modified {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(stat.st_mtime))}\n")
            f.write(f"kinds {len(kinds)}: {' '.join(kinds)}\nsamples {self.samples} (every 2 s, lsof -i -n -P)\n")
            for key, seen in sorted(self.lines.items()):
                f.write(f"socket {key} | kinds {' '.join(seen)}\n")
            for key, seen in listeners:
                f.write(f"{'mDNS (named exception)' if ':5353' in key else 'NOT LOOPBACK, NO PEER'} {key} | kinds {' '.join(seen)}\n")
            for key, seen in outside:
                f.write(f"OUTSIDE {key} | kinds {' '.join(seen)}\n")
            verdict = "PASS" if not outside and all(":5353" in k for k, _ in listeners) else "FAIL"
            f.write(f"NO SOCKET EXCEPT LOOPBACK {verdict}\n")
        print(f"lsof sample: {self.samples} samples, {len(self.lines)} distinct sockets, {len(outside)} outside, "
              f"{len(listeners)} non-loopback listeners ({record}) {verdict}", flush=True)
        assert verdict == "PASS", f"lsof sample: {outside} {listeners}; {record}"


def engine_names(out, text):
    """True when the engine's framework holds `text` (read from the binary, not run)."""
    # A component (debug) build keeps the bridge in libchrome_dll.dylib, not in the framework binary.
    binaries = [*(out / "Chromium.app/Contents/Frameworks").glob("Chromium Framework.framework/Versions/*/Chromium Framework"),
                *[p for p in [out / "libchrome_dll.dylib"] if p.exists()]]
    for binary in binaries:
        with binary.open("rb") as f:
            tail = b""
            while chunk := f.read(1 << 24):
                if text.encode() in tail + chunk:
                    return True
                tail = chunk[-64:]
    return False


def engine_major(out):
    """The engine's Chromium major version, from its app's Info.plist (0 when unreadable)."""
    import plistlib
    try:
        with (out / "Chromium.app/Contents/Info.plist").open("rb") as f:
            return int(str(plistlib.load(f).get("CFBundleShortVersionString", "0")).split(".")[0])
    except (OSError, ValueError):
        return 0


def knows_no_ipv6_probe(out):
    """True when the engine has tab/117's switch."""
    return engine_names(out, NO_IPV6_PROBE_SWITCH[2:])


# Security INCIDENT-2026-11-30-test-launch-egress.md, required 2: with this set, an engine with
# tab/117 refuses to start, before anything runs, when it would drop a test switch the runner
# passed (a host without ReArcEngineAllowTestSwitches): no launch without resolver rules.
REQUIRE_TEST_SWITCHES_ENV = "REARC_TEST_REQUIRE_TEST_SWITCHES"
REFUSED_LINE = "ReArc engine: refusing to start: test switch(es) dropped"


def ipv6_probe_route():
    """The route the Mac has to the probe address, or None: checked before each kind and phase.
    `route` exits 0 with or without a route, so only its output counts: "not in table" is no route,
    anything else (a route, an error, no output) stops the run, as in
    shell/scripts/check-aim-eligibility-egress.sh (t3/no-aim-eligibility)."""
    result = subprocess.run(["route", "-n", "get", "-inet6", IPV6_PROBE_ADDRESS], capture_output=True, text=True)
    answer = result.stdout + result.stderr
    if "not in table" in answer:
        return None
    interface = next((line.split(":", 1)[1].strip() for line in result.stdout.splitlines() if "interface:" in line), None)
    return f"interface {interface}" if interface else f"no clear answer from route: {answer.strip()[:120] or 'nothing'}"


# Screen sharing (c_abi_display_capture_host.mm): one page for both sides. As the shared tab it
# counts what a share may not change (visibilitychange) and what it may (its size, its frames);
# as the asking tab it asks, plays the stream and counts the frames that arrive.
CAPTURE_PAGE = b"""<!doctype html><html><head><title>capture-ready</title></head>
<body style="margin:0;background:#2a6"><div id="box" style="width:50px;height:50px;background:#fff"></div>
<video id="v" muted autoplay playsinline style="width:200px"></video><script>
var changes = 0, raf = 0, ticks = 0, resizes = 0;
var share = {share: 'idle', frames: 0, audio: 0, surface: '', size: ''};
document.addEventListener('visibilitychange', function () { changes++; });
addEventListener('resize', function () { resizes++; });
(function frame() { raf++; requestAnimationFrame(frame); })();
setInterval(function () { ticks++; document.getElementById('box').style.marginLeft = (ticks % 20) * 5 + 'px'; }, 200);
function ask(audio) {
  share = {share: 'pending', frames: 0, audio: 0, surface: '', size: ''};
  navigator.mediaDevices.getDisplayMedia({video: true, audio: audio, selfBrowserSurface: 'include'}).then(function (stream) {
    var track = stream.getVideoTracks()[0], now = share;
    track.addEventListener('ended', function () { now.share = 'ended'; });
    now.audio = stream.getAudioTracks().length;
    now.surface = track.getSettings().displaySurface;
    document.getElementById('v').srcObject = stream;
    var reader = new MediaStreamTrackProcessor({track: track}).readable.getReader();
    (function pump() {
      reader.read().then(function (result) {
        if (result.done) return;
        now.frames++; now.size = result.value.displayWidth + 'x' + result.value.displayHeight;
        result.value.close(); pump();
      }, function () {});
    })();
    now.share = 'live';
  }, function (error) { share.share = 'error:' + error.name + ':' + error.message; });
  return true;
}
function state() {
  return Object.assign({w: innerWidth, h: innerHeight, dpr: devicePixelRatio, hidden: document.hidden,
                        visibility: document.visibilityState, changes: changes, raf: raf, ticks: ticks, resizes: resizes}, share);
}
</script></body></html>"""


# Dark mode for websites (c_abi_dark_mode_host.mm, tab/105): a page with no dark theme, one with
# its own dark scheme (declared, and styled by media query), and one that says "only light". Each
# tells the host what a page can tell: the CSS system colour Canvas as computed, whether
# (prefers-color-scheme: dark) matches, its body's computed background, and a token made once per
# document (the same token later: no reload). The title names the load (the query).
DARK_SCRIPT = b"""<script>document.title = 'dark-ready-' + location.search.slice(1);
var token = Math.random();
function rgb(colour) { return colour.match(/[\\d.]+/g).slice(0, 3).map(Math.round); }
function state() {
  return {prefersDark: matchMedia('(prefers-color-scheme: dark)').matches,
          canvas: rgb(getComputedStyle(document.getElementById('probe')).backgroundColor),
          body: rgb(getComputedStyle(document.body).backgroundColor), token: token};
}
</script>"""
DARK_BODY = (b'<body><div id="probe" style="position:absolute;left:-100px;width:1px;height:1px;background-color:Canvas"></div>'
             b'<p>dark mode fixture</p></body></html>')
DARK_PAGES = {
    "/dark-plain": b'<!doctype html><html><head><style>body{margin:0;background:#fff;color:#000}</style>' + DARK_SCRIPT + b'</head>' + DARK_BODY,
    "/dark-own": (b'<!doctype html><html><head><meta name="color-scheme" content="light dark">'
                  b'<style>body{margin:0;background:#fff;color:#000}@media (prefers-color-scheme: dark){body{background:#102030;color:#eee}}</style>'
                  + DARK_SCRIPT + b'</head>' + DARK_BODY),
    "/dark-only-light": (b'<!doctype html><html><head><meta name="color-scheme" content="only light">'
                         b'<style>body{margin:0;background:#fff;color:#000}</style>' + DARK_SCRIPT + b'</head>' + DARK_BODY),
}


# One site's cache or cookies (c_abi_site_data_host.mm, tab/123). The page sets no cookie on load (a
# reload after Clear Cookies would set it again); setCookie() does, once. state() says whether the
# page sees its cookie and reads /sd-cached twice: the fixture numbers each answer and lets the
# cache keep it for an hour, so the same number twice is a cache hit and a new number means the
# entry was cleared. Every page embeds a localhost frame (a third party on 127.0.0.1's pages): on
# "set" it sets a partitioned (CHIPS) cookie, kept under the page's site as top-level site, and it
# posts what it sees of its cookies at load and on "read" (security C1). The title names the load.
SITE_DATA_PAGE = b"""<!doctype html><html><head><script>document.title = 'sd-ready-' + location.search.slice(1);
let frameCookie = null;
addEventListener('message', e => { if (e.source === frames[0]) frameCookie = String(e.data); });
function setCookie() { document.cookie = 'sd=1; path=/; max-age=600'; return {set: true}; }
function read() { const x = new XMLHttpRequest(); x.open('GET', '/sd-cached', false); x.send(); return x.responseText; }
function state() { const serial = read(); return {cookie: document.cookie.split('; ').includes('sd=1'), serial: serial, again: read()}; }
function tellFrame(what) { frameCookie = null; frames[0].postMessage(what, '*'); return {sent: what}; }
function chipsState() { return {ready: frameCookie !== null, chips: (frameCookie || '').split('; ').includes('chips=1')}; }
</script></head><body><p>site data fixture</p>
<script>document.write('<iframe src="http://localhost:' + location.port + '/sd-frame"></iframe>');</script></body></html>"""
SITE_DATA_FRAME = b"""<!doctype html><html><head><script>
function tell() { parent.postMessage(document.cookie, '*'); }
addEventListener('message', e => {
  if (e.data === 'set') document.cookie = 'chips=1; Secure; SameSite=None; Partitioned; Path=/; Max-Age=600';
  tell();
});
addEventListener('load', tell);
</script></head><body>frame</body></html>"""
SITE_DATA_SERIAL = [0]

def quiet_local_state(user_data_dir):
    """Secure DNS (automatic mode) dials its resolver's IP literal (e.g. Google
    Public DNS), which resolver rules cannot map; every scratch profile is seeded
    with it off before its first start (as ChromiumLaunchArguments and
    check-aim-eligibility-egress.sh do). Called before every launch."""
    state = Path(user_data_dir) / "Local State"
    if not state.exists():
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text(json.dumps({"dns_over_https": {"mode": "off"}}))


# c_abi_external_extensions_host.mm: the extension the planted files name (never installed).
EX01_EXTENSION_ID = "b" * 32
# c_abi_initial_preferences_host.mm: the home page the planted file names.
IP01_MARKER = "http://127.0.0.1:9/planted-by-initial-preferences"

# c_abi_old_downloads_host.mm: when each seeded download started, in days before now, oldest first.
OLD_DOWNLOAD_DAYS = (200, 150, 100, 2, 1)


def old_download_guid(days):
    """A GUID of the form Chromium requires of a download (a debug engine stops on any other)."""
    return f"00000000-0000-4000-8000-{days:012d}"


def seed_old_downloads(history, folder):
    """Five finished downloads in a History DB the engine made: three that started more than 90
    days ago. Columns are read from the table, so a column Chromium adds gets its type's zero."""
    folder.mkdir(exist_ok=True)
    windows_epoch_us = 11644473600 * 1000000
    # closing(): a connection left open keeps its lock on the History DB (write-ahead log,
    # shared), and the engine, which opens it with an exclusive lock, then cannot open it: no
    # history at all, and Chromium's profile error. `with connection` only commits.
    with contextlib.closing(sqlite3.connect(history)) as db:
        assert db.execute("SELECT count(*) FROM downloads").fetchone()[0] == 0
        columns = [(row[1], (row[2] or "").upper()) for row in db.execute("PRAGMA table_info(downloads)")]
        for index, days in enumerate(OLD_DOWNLOAD_DAYS):
            start = int((time.time() - days * 86400) * 1000000) + windows_epoch_us
            path = str(folder / f"old-download-{days}.txt")
            values = {"id": index + 1, "guid": old_download_guid(days), "current_path": path, "target_path": path,
                      "start_time": start, "end_time": start + 1000000, "received_bytes": 10, "total_bytes": 10,
                      "state": 1,  # history::DownloadState::COMPLETE
                      "danger_type": 0, "interrupt_reason": 0, "opened": 0, "last_access_time": 0, "transient": 0,
                      "mime_type": "text/plain", "original_mime_type": "text/plain", "hash": b""}
            row = [values.get(name, b"" if kind == "BLOB" else 0 if "INT" in kind else "") for name, kind in columns]
            db.execute(f"INSERT INTO downloads ({','.join(name for name, _ in columns)}) VALUES ({','.join('?' * len(columns))})", row)
            db.execute("INSERT INTO downloads_url_chains (id, chain_index, url) VALUES (?, 0, ?)",
                       (index + 1, f"http://127.0.0.1:1/old-download-{days}.txt"))
        db.commit()


def scaled_timeout(seconds):
    """A kind's time limit, times REARC_TIMEOUT_SCALE (default 1): a debug engine is several times slower."""
    return str(int(float(seconds) * float(os.environ.get("REARC_TIMEOUT_SCALE", "1"))))


def merge_disabled_features(args):
    """Chromium reads only the last --disable-features; join them."""
    features = [a.split("=", 1)[1] for a in args if a.startswith("--disable-features=")]
    rest = [a for a in args if not a.startswith("--disable-features=")]
    return rest + ([f"--disable-features={','.join(features)}"] if features else [])


def ignored_test_switches(text):
    """Test switches the engine says it dropped. A release engine keeps them only after the
    host's ReArcEngineAllowTestSwitches; without it --host-resolver-rules is dropped and a host
    reaches the real network (security review MERGE-4c70b536..ced5841e, M-2)."""
    import re
    # The engine logs never-allowed switches the same way (--remote-debugging-port, which some
    # hosts pass and do without on a release engine); only the test set (ClassifyLaunchSwitch's
    # kTest) means the host forgot to ask.
    test_set = {"--load-extension", "--disable-extensions-except", "--host-resolver-rules",
                "--ignore-certificate-errors-spki-list", NO_IPV6_PROBE_SWITCH}
    return sorted(set(re.findall(r"ReArc engine: ignoring launch switch (\S+)", text)) & test_set)


def drops_test_switches(out):
    """True for an engine built with NDEBUG (is_debug=false): it drops the test switches,
    --host-resolver-rules among them, unless the host calls ReArcEngineAllowTestSwitches."""
    args = out / "args.gn"
    text = args.read_text(errors="replace") if args.exists() else ""
    import re
    return not re.search(r"^\s*is_debug\s*=\s*true\b", text, re.M)


def refuse_offline_unsafe_host(kind, source_text, out):
    """Before anything starts: on such an engine a host that does not ask for the test switches
    would run with the real network (security M-2), so it is refused, not run and audited."""
    if drops_test_switches(out) and "ReArcEngineAllowTestSwitches" not in source_text:
        raise SystemExit(f"{kind}: {out} is a release engine and c_abi_{kind}_host.mm does not call "
                         f"ReArcEngineAllowTestSwitches, so --host-resolver-rules would be dropped and the host "
                         f"could reach the outside network. Not run. Use a debug engine or add the call.")


# ---- no_suggest: the engine asks no search engine while the command bar is typed in ------------
NO_SUGGEST_COOKIE = "rearc_profile_cookie=1"
# Chromium's name for an omnibox suggest request (remote_suggestions_service.cc).
OMNIBOX_SUGGEST_ANNOTATION = "omnibox_suggest"


def annotation_hash(name):
    """net/traffic_annotation/network_traffic_annotation.h, COMPUTE_NETWORK_TRAFFIC_ANNOTATION_ID_HASH."""
    value = 0
    for character in name.encode():
        value = (value * 31 + character) % 138003713
    return value


def check_no_suggest(text, netlog, requests):
    """c_abi_no_suggest_host.mm typed "weather today" twice the way the shell's command bar asks
    the engine (history and classification for each keystroke), then made the one call the shell
    no longer makes. `requests` is the loopback suggest address's record: (ms, path, headers).

    While typing: the loopback suggest address got nothing, and the net log has no request, name
    lookup or connection for anything that is not loopback, and no omnibox suggest request at
    all. The control: the engine's own suggest then asks the loopback address, so the record and
    the net log would have shown a request while typing."""
    import re
    times = {(m[0], m[1]): int(m[2]) for m in re.findall(r"NOSUGGEST (\w+) (typing-start|typing-end) (\d+)", text)}
    control_start = int(re.search(r"NOSUGGEST control-start (\d+)", text).group(1))
    control = re.search(r"NOSUGGEST control-end (\d+) status=(\d+) matches=(\d+) remote=(\d)", text)
    assert control and set(times) == {(p, e) for p in ("default", "loopback") for e in ("typing-start", "typing-end")}, times
    windows = [(times[(p, "typing-start")], times[(p, "typing-end")], p) for p in ("default", "loopback")]
    provider = re.search(r"NOSUGGEST default provider name=(.*?) keyword=(\S*) search=(\S*) suggest=(\S*)", text)
    print(f"no_suggest: the profile's default search is {provider.group(1)}; the engine's own suggest address for it: "
          f"{provider.group(4) or '(none)'}", flush=True)

    # 1. The loopback suggest address: nothing before the control.
    early = [(at, path) for at, path, _ in requests if at < control_start]
    assert not early, f"the engine asked the suggest address while the command bar was typed in: {early}"

    # 2. The net log, in the two typing windows: nothing leaves, and no suggest request at all.
    raw = netlog.read_text(errors="replace")
    try:
        log = json.loads(raw)
    except ValueError:
        # The host left without an engine shutdown: the whole events of a log cut short.
        log = cut_netlog(raw)
    assert log, f"the net log can't be read: {netlog}"
    names = {v: k for k, v in log["constants"]["logEventTypes"].items()}
    offset = int(log["constants"]["timeTickOffset"])
    suggest_hash = annotation_hash(OMNIBOX_SUGGEST_ANNOTATION)
    suggest_events, typed_events, leaving = [], 0, []
    for event in log["events"]:
        at, params = int(event["time"]) + offset, event.get("params", {})
        if params.get("traffic_annotation") == suggest_hash:
            suggest_events.append(at)
        window = next((name for start, end, name in windows if start <= at <= end), None)
        if not window:
            continue
        typed_events += 1
        dumped = json.dumps(params)
        for host in set(re.findall(r'"(?:url|original_url)": ?"(?:https?|wss?|ftp)://([^/":?]+)', dumped)
                        + re.findall(r'"host": ?"(?:[a-z]+://)?([^"/:]+)', dumped)):
            if host not in LOOPBACK and not host.startswith("127."):
                leaving.append((window, names.get(event["type"]), host, dumped[:200]))
        assert "/complete/" not in dumped and "/suggest" not in dumped, (
            f"a suggest address in the net log while typing ({window}): {names.get(event['type'])} {dumped[:300]}")
    assert not leaving, f"the engine named an outside host while the command bar was typed in: {leaving[:5]}"
    assert not [at for at in suggest_events if at < control_start], (
        f"an omnibox suggest request before the control: {[at for at in suggest_events if at < control_start]}")
    print(f"no_suggest: typed {len('weather today')} keystrokes twice (history + classification each): no request to the "
          f"loopback suggest address, and in the net log's {typed_events} event(s) of the two typing windows "
          f"({len(log['events'])} in the whole log) no outside host, no suggest address and no omnibox suggest request PASS", flush=True)

    # 3. The control: the engine's own suggest does ask, so the record above would have shown it.
    late = [(path, headers) for at, path, headers in requests if at >= control_start]
    assert late and suggest_events and int(control.group(2)) == 0, (
        f"the control showed no suggest request (record {late}, net log {suggest_events}, status {control.group(2)}): "
        "the check can no longer tell an engine that asks from one that does not")
    # The net log's clock and the host's are one: the control's request is where the host made it.
    # Without this the typing windows could be looking at the wrong part of the log.
    control_end = int(control.group(1))
    assert all(control_start - 50 <= at <= control_end + 5000 for at in suggest_events), (
        f"the net log's omnibox suggest request(s) at {suggest_events} are not at the control ({control_start} to {control_end})")
    for path, headers in late:
        carried = {name: headers[name] for name in headers if name.lower() in ("cookie", "x-client-data")}
        print(f"no_suggest: control, the engine's own suggest (the call the shell no longer makes) asked {path} "
              f"with Cookie {headers.get('Cookie')!r}; headers {sorted(headers)}; {carried}", flush=True)
    cookie = any(NO_SUGGEST_COOKIE in headers.get("Cookie", "") for _, headers in late)
    print(f"no_suggest: control: the engine's own suggest request {'carried' if cookie else 'did not carry'} the profile's "
          f"cookie for the search engine's site (security MS-02); {len(late)} request(s), remote rows in the answer: "
          f"{control.group(4)} PASS", flush=True)


# ---- autofill_local and no_dns_probe: a shipped Darni's lists on the bridge's own tabs ----------
# Security EG-02 and EG-03 (security/RC-2026.1214-160-nightly.md, 2026-12-13).
AUTOFILL_SERVER_FEATURE = autofill_egress.FEATURE
# Two forms with no autocomplete attribute: the field types come from Chromium's local rules
# reading the labels and names. values() is what c_abi_autofill_local_host.mm asks.
AUTOFILL_LOCAL_PAGE = b"""<!doctype html><meta charset=utf-8><title>autofill-local</title><body>
<form id="a" action="/welcome" method="get">
<p><label for="fullname">Full name</label> <input id="fullname" name="fullname"></p>
<p><label for="address1">Street address</label> <input id="address1" name="address1"></p>
<p><label for="city">City</label> <input id="city" name="city"></p>
<p><label for="zip">ZIP code</label> <input id="zip" name="zip"></p>
<p><label for="email">Email</label> <input id="email" name="email"></p>
</form>
<form id="c" action="/welcome" method="get">
<p><label for="ccname">Name on card</label> <input id="ccname" name="ccname"></p>
<p><label for="ccnum">Card number</label> <input id="ccnum" name="ccnum"></p>
<p><label for="ccexp">Expiry date (MM/YY)</label> <input id="ccexp" name="ccexp"></p>
</form>
<script>
function joined(id) { return [...document.querySelectorAll('#' + id + ' input')].map(i => i.value).join('|'); }
function values() {
  return {address: joined('a'), card: joined('c'),
          addressFilled: !!document.getElementById('city').value, cardFilled: !!document.getElementById('ccnum').value,
          autofilled: document.querySelectorAll('#a input:-webkit-autofill').length};
}
function focusField(id) { const field = document.getElementById(id); field.focus(); return {focused: document.activeElement === field}; }
function submitAddress() { setTimeout(() => document.getElementById('a').requestSubmit(), 0); return {submitted: true}; }
</script></body>"""
# What a person saves in Settings: chrome://settings' own autofillPrivate, as c_abi_autofill_host.mm.
AUTOFILL_SEED_JS = """(async () => {
  const wait = async (ready, what) => {
    for (let i = 0; i < 100; ++i) { if (await ready()) return; await new Promise(r => setTimeout(r, 100)); }
    throw Error('timeout: ' + what);
  };
  await chrome.autofillPrivate.saveAddress({fields: [
    {type: 'NAME_FULL', value: 'Rearc Tester'}, {type: 'ADDRESS_HOME_STREET_ADDRESS', value: '1 Test Way'},
    {type: 'ADDRESS_HOME_CITY', value: 'Testville'}, {type: 'ADDRESS_HOME_STATE', value: 'CA'},
    {type: 'ADDRESS_HOME_ZIP', value: '94043'}, {type: 'ADDRESS_HOME_COUNTRY', value: 'US'},
    {type: 'EMAIL_ADDRESS', value: 'tester@example.com'}]});
  await chrome.autofillPrivate.saveCreditCard({name: 'Rearc Tester', cardNumber: '4111111111111111',
                                               expirationMonth: '12', expirationYear: '2031'});
  await wait(async () => (await chrome.autofillPrivate.getAddressList()).length === 1
                         && (await chrome.autofillPrivate.getCreditCardList()).length === 1, 'saved');
  return 'seeded';
})()"""


def shipped_list_switches(drop_disabled=(), add_disabled=()):
    """--enable-features and --disable-features as the shell passes them to ReArcEngineRun (the
    bridge adds its own two to the first), for the kinds that test a shipped Darni's lists.
    drop_disabled: what a control phase leaves on (each must be in the off list)."""
    enabled, disabled = engine_probe.launch_features.shell_feature_lists(engine_probe.launch_features.load())
    missing = [name for name in drop_disabled if name not in disabled]
    assert not missing, f"not in the shell's off list, so a control cannot leave them on: {missing}"
    off = [name for name in disabled if name not in drop_disabled] + [name for name in add_disabled if name not in disabled]
    return ["--enable-features=" + ",".join(enabled), "--disable-features=" + ",".join(off)]


def seed_autofill_profile(profile, workspace):
    """autofill_local: an address and a card in `profile` before the host starts, saved as a person
    saves them, through chrome://settings' own autofillPrivate. The host cannot do it: a release
    engine drops the debugging port (ReArcEngineRun) and the bridge evaluates no script in a
    WebUI page. So the out dir's own Chromium does, headless, on the kind's profile, with a
    shipped Darni's lists: a second QA copy (the first one's executable is the host), through
    the launcher. It opens chrome://settings only, so it asks for no name."""
    spec = importlib.util.spec_from_file_location("check_no_ai_components", ENGINE.parent / "shell/scripts/release/check-no-ai-components.py")
    devtools = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(devtools)
    folder = workspace / "autofill-local-seed"
    copy = engine_probe.qa_copy(OUT / "Chromium.app", folder, QA_NAME)
    quiet_local_state(profile)
    process = subprocess.Popen(
        engine_probe.command(copy, profile, ["--headless=new", "--no-first-run", "--remote-debugging-port=0",
                                             NO_OUTSIDE_NETWORK[-1], "about:blank"]),
        env=engine_probe.environment(folder), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        port_file = profile / "DevToolsActivePort"
        deadline = time.time() + 30
        while not (port_file.is_file() and len(port_file.read_text().split()) >= 2):
            assert process.poll() is None and time.time() < deadline, "autofill_local: the seeding engine did not start"
            time.sleep(0.1)
        port, path = port_file.read_text().split()[:2]
        tools = devtools.DevTools(f"ws://127.0.0.1:{port}{path}")
        seeded = tools.evaluate_in("chrome://settings/", AUTOFILL_SEED_JS, 3)
        assert seeded == "seeded", f"autofill_local: the address and the card were not saved: {seeded}"
    finally:
        # A terminate is Chromium's ordinary quit: what was saved is written before it leaves.
        process.terminate()
        try:
            process.wait(timeout=30)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
        engine_probe.cleanup(folder)
    with contextlib.closing(sqlite3.connect(f"file:{profile / 'Default/Web Data'}?mode=ro", uri=True)) as db:
        saved = (db.execute("SELECT count(*) FROM addresses").fetchone()[0], db.execute("SELECT count(*) FROM credit_cards").fetchone()[0])
    assert saved == (1, 1), f"autofill_local: the profile holds {saved[0]} address(es) and {saved[1]} card(s) after the seeding, not one of each"
    # The seeding engine's port file must not be taken for the host's.
    (profile / "DevToolsActivePort").unlink(missing_ok=True)
    print("autofill_local: an address and a card saved through chrome://settings (autofillPrivate) before the host", flush=True)


def read_netlog(path):
    """(constants, events) of a net log, whole or cut short."""
    text = path.read_text(errors="replace")
    try:
        log = json.loads(text)
    except ValueError:
        log = cut_netlog(text)
    assert log, f"the net log can't be read: {path}"
    return log["constants"], log["events"]


def check_autofill_local(phase, text, netlog):
    """c_abi_autofill_local_host.mm filled an address form and a card form from the saved data and
    submitted the address form. Phase 0, a shipped Darni's lists: the net log holds no request to
    Google's Autofill server. Phase 1, the control with AutofillServerCommunication left on: the
    queries and the uploads after the submit are there, failed at the name lookup, so the first
    result means something."""
    assert "AUTOFILL_LOCAL PASS" in text, "the host did not finish"
    constants, events = read_netlog(netlog)
    off = re.search(r"--disable-features=(\S*)", str(constants.get("clientInfo", {}).get("command_line", "")))
    off_names = off.group(1).split(",") if off else []
    requests = autofill_egress.autofill_server_requests(constants, events)
    raw = netlog.read_text(errors="replace").count(autofill_egress.SERVER_HOST)
    by_annotation = {name: [r for r in requests if r["annotation"] == name] for name in autofill_egress.ANNOTATIONS}
    counts = ", ".join(f"{len(found)} {name}" for name, found in by_annotation.items())
    if phase == 0:
        assert AUTOFILL_SERVER_FEATURE in off_names, f"the launch does not turn {AUTOFILL_SERVER_FEATURE} off: {off_names}"
        assert not requests and not raw, f"autofill_local: the engine asked the Autofill server with the feature off: {requests[:5]}"
        print(f"autofill_local: with a shipped Darni's off list, {AUTOFILL_SERVER_FEATURE} in it, the address and the card were "
              f"filled from the Mac's own data, the form was submitted, and the net log holds no request to "
              f"{autofill_egress.SERVER_HOST} ({counts}) PASS", flush=True)
        return
    assert AUTOFILL_SERVER_FEATURE not in off_names, "the control launch still turns the feature off"
    queries = by_annotation["autofill_query"]
    assert queries, "autofill_local: the control made no query to the Autofill server: the check cannot tell on from off"
    assert by_annotation["autofill_upload"], ("autofill_local: the control uploaded nothing after the submit: the check cannot "
                                              "tell an upload that is off from one that never happens")
    not_refused = [r for r in requests if autofill_egress.SERVER_HOST not in r["url"] or r["error"] != -105]
    assert not not_refused, f"autofill_local: a request of the control did not fail at the name lookup: {not_refused[:5]}"
    print(f"autofill_local: control, the same run with {AUTOFILL_SERVER_FEATURE} left on: the bridge's tab asked "
          f"{autofill_egress.SERVER_HOST} ({counts}; the uploads follow the submit), every one failed with "
          f"ERR_NAME_NOT_RESOLVED; the fill was the same PASS", flush=True)


def check_no_dns_probe(text, netlog):
    """c_abi_no_dns_probe_host.mm failed three loads on names the resolver rules refuse (a page,
    its reload, a new tab) and waited after each. The net log must show those failures and
    nothing of Chromium's DNS probe: no lookup or DNS query for google.com, no DNS query at all,
    no socket to port 53 or to Google's resolvers (security EG-03)."""
    assert "NO_DNS_PROBE PASS" in text, "the host did not finish"
    constants, events = read_netlog(netlog)
    refused = [r for r in autofill_egress.url_requests(constants, events) if "darni-no-such-host.test" in r["url"]]
    failed = [r for r in refused if r["error"] == -105]
    assert len(failed) >= 3 and len(failed) == len(refused), f"no_dns_probe: the refused loads are not all in the net log: {refused}"
    assert "NO_DNS_PROBE 3 error page(s) committed" in text, "the host did not see three error pages"
    signs = autofill_egress.dns_probe_signs(constants, events)
    assert not signs, f"no_dns_probe: a bridge tab ran Chromium's DNS probe, or a name was asked outside the rules: {signs}"
    print(f"no_dns_probe: three error pages in bridge tabs (a page, its reload, a new tab), each followed by five seconds; "
          f"the net log has their {len(failed)} requests, every one failed with ERR_NAME_NOT_RESOLVED, and no lookup or DNS "
          f"query for {autofill_egress.DNS_PROBE_NAME}, no DNS query at all, no socket to port 53 or to "
          f"{' or '.join(autofill_egress.DNS_PROBE_SERVERS)} PASS", flush=True)


def cut_netlog(text):
    """The constants and the whole events of a net log that does not parse because its end is
    missing; None when its first line is not the constants."""
    lines = text.split("\n")
    if not lines[0].startswith('{"constants":') or not lines[0].rstrip().endswith(","):
        return None
    try:
        constants = json.loads(lines[0].rstrip()[len('{"constants":'):-1])
    except ValueError:
        return None
    events = []
    for line in lines[1:]:
        line = line.strip().rstrip(",")
        if line.endswith("]") and not line.endswith("[]"):
            line = line[:-1]  # the last event carries the list's end
        if not line.startswith("{"):
            continue
        try:
            events.append(json.loads(line))
        except ValueError:
            pass  # the event the cut went through
    return {"constants": constants, "events": events} if isinstance(constants, dict) and "logEventTypes" in constants else None


def wait_for_netlog(path, seconds=10):
    """After a host that left without an engine shutdown: gives the network service up to
    `seconds` to finish its net log (it ends the file when the browser process is gone)."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        try:
            json.loads(path.read_text(errors="replace"))
            return True
        except (OSError, ValueError):
            time.sleep(0.25)
    return False


def outside_connects(path, strict=False):
    """Non-loopback peers a net log shows traffic to (should be none): any TCP
    connect attempt, and UDP sockets that sent bytes. A bare UDP connect()
    sends nothing; HostResolver's IPv6 reachability probe makes one."""
    import re
    text = path.read_text(errors="replace") if path.exists() else ""
    def outside(address):
        return not (address.startswith("127.") or address.startswith("[::1]") or address.startswith("::1"))
    try:
        log = json.loads(text)
    except ValueError:
        # A log that was cut short: the host left without an engine shutdown (a release engine
        # with --load-extension, REARC_OTR_SKIP_SHUTDOWN) and the network service was still
        # writing. Its events are one a line: the same rule for those that are there. Seen
        # 2026-11-30: the reachability probe's bare UDP connect failed a passing otr_visibility.
        log = cut_netlog(text)
        if not log:
            return sorted({a for a in re.findall(r'"params":\{"address":"([^"]+)"', text) if outside(a)} or {"<unparsable net log>"})
    names = {v: k for k, v in log["constants"]["logEventTypes"].items()}
    peers, sent, tcp = {}, set(), set()
    for event in log["events"]:
        name, source, params = names.get(event["type"]), event["source"]["id"], event.get("params", {})
        if name in ("TCP_CONNECT_ATTEMPT", "SOCKET_CONNECT", "UDP_CONNECT") and "address" in params:
            peers.setdefault(source, set()).add(params["address"])
            if name == "TCP_CONNECT_ATTEMPT":
                tcp.add(source)
        elif name == "UDP_BYTES_SENT":
            sent.add(source)
            if "address" in params:
                peers.setdefault(source, set()).add(params["address"])
    # strict (an engine with tab/117's switch): any attempt counts, a UDP connect that sent nothing
    # or failed included, since no test may make one at all.
    return sorted({a for source, addresses in peers.items() if strict or source in tcp or source in sent
                   for a in addresses if outside(a)})


def outside_connect_details(path, addresses):
    """For a failed audit: each event of every socket that touched one of `addresses`, so a
    one-off failure can be read after the run. The usual case is not secure DNS (tests start
    with it off, quiet_local_state) but HostResolver's IPv6 reachability probe, which connects
    a UDP socket to 2001:4860:4860::8888:443 and normally sends nothing."""
    try:
        log = json.loads(path.read_text(errors="replace"))
    except (OSError, ValueError):
        return ["<unparsable net log>"]
    names = {v: k for k, v in log["constants"]["logEventTypes"].items()}
    types = {v: k for k, v in log["constants"]["logSourceType"].items()}
    sources = {e["source"]["id"] for e in log["events"] if any(a in json.dumps(e.get("params", {})) for a in addresses)}
    parents = {e["params"]["source_dependency"]["id"] for e in log["events"]
               if e["source"]["id"] in sources and "source_dependency" in e.get("params", {})}
    return [f'{e["source"]["id"]} {types.get(e["source"]["type"])} {names.get(e["type"])} {json.dumps(e.get("params", {}))[:160]}'
            for e in log["events"] if e["source"]["id"] in sources | parents]


def audit_netlog(path, label):
    """Every non-loopback host a process's net log names (URL requests,
    sockets and DNS), so fixtures can prove they reach no outside service."""
    import re
    text = path.read_text(errors="replace") if path.exists() else ""
    hosts = set(re.findall(r'"(?:url|original_url)":"(?:https?|wss?|ftp)://([^/":?]+)', text))
    hosts |= set(re.findall(r'"host":"(?:[a-z]+://)?([^"/:]+)', text))
    hosts = {h for h in hosts if h not in LOOPBACK and not h.startswith("127.")}
    NETWORK_AUDIT.append((label, sorted(hosts)))
    return hosts


# What a page can tell of the boosts applied to it (c_abi_boost_markers_host.mm, tab/111, security
# FP-01). Everything here is the page's own world, from its first script: a MutationObserver on the
# whole document, the colours as computed when its own DOMContentLoaded listener runs, and look(),
# which the host calls. look() searches every element, the document's HTML, the window's own
# property names and the observer's record for the engine's names (in any case) and for the boost
# IDs the host passes. The names are put together at run time, so the page's own source has none.
BOOST_MARKERS_PAGE = b"""<!doctype html><html><head><title>fp01</title><script>
const bad=new RegExp(['re','arc'].join('')+'|'+['dar','ni'].join(''),'i');
const seen=[],shows=[],token=Math.random();let atDCL=null;
function attrs(el){return Array.from(el.attributes).map(a=>a.name+'='+a.value).join(',');}
new MutationObserver(records=>{for(const r of records){
 if(r.type==='attributes')seen.push('attr '+r.target.nodeName+' '+r.attributeName+' '+r.oldValue+'>'+r.target.getAttribute(r.attributeName));
 else if(r.type==='characterData')seen.push('text '+(r.target.parentNode?r.target.parentNode.nodeName:''));
 else{
  for(const n of r.addedNodes)seen.push('add '+n.nodeName+(n.nodeType===1?' ['+attrs(n)+'] id='+n.id:''));
  for(const n of r.removedNodes)seen.push('del '+n.nodeName);
 }
}}).observe(document,{subtree:true,childList:true,attributes:true,attributeOldValue:true,characterData:true});
document.addEventListener('DOMContentLoaded',()=>{
 atDCL=getComputedStyle(document.getElementById('p')).color+'|'+document.querySelectorAll('style').length;
});
addEventListener('pageshow',e=>shows.push(e.persisted));
function look(ids){
 const html=document.documentElement.outerHTML,found=[];
 for(const el of document.querySelectorAll('*')){
  for(const a of el.attributes)if(bad.test(a.name)||bad.test(a.value))found.push(el.nodeName+' '+a.name+'='+a.value);
  if(bad.test(el.id))found.push(el.nodeName+' id='+el.id);
 }
 if(bad.test(html))found.push('the HTML');
 for(const id of ids)if(html.includes(id))found.push('the HTML has '+id);
 const styles=Array.from(document.querySelectorAll('style')),keep=window.keep||[];
 return {token,path:location.pathname,found,
  globals:Object.getOwnPropertyNames(window).filter(n=>bad.test(n)),
  adopted:document.adoptedStyleSheets.length,
  styles:styles.map(s=>s.textContent),
  attributes:styles.map(s=>s.attributes.length+(s.id?1:0)+(s.className?1:0)).join(','),
  named:styles.filter(s=>s.attributes.length).map(s=>attrs(s)+'|'+s.textContent),
  parents:styles.map(s=>s.parentNode.nodeName).join(','),
  p:getComputedStyle(document.getElementById('p')).color,
  d:getComputedStyle(document.getElementById('d')).backgroundColor,
  seenBad:seen.filter(s=>bad.test(s)||ids.some(id=>s.includes(id))),seen:seen.length,
  atDCL,shows:shows.join(','),nav:performance.getEntriesByType('navigation')[0].type,
  kept:keep.map(n=>n.isConnected).join(','),same:keep.map(n=>styles.indexOf(n)).join(',')};
}
</script></head><body><p id="p">text</p><div id="d">box</div><a href="https://example.com/peek">link</a></body></html>"""

# Tab freezing (c_abi_freeze_host.mm, tab/103). The page counts its own timer ticks and the
# longest gap between two of them, says each tick in its title (the host hears a title change
# without asking the page anything: a script of the host's would thaw it), and counts the page
# lifecycle events. arm() is the page that asks for things from a timer; ask() shares a tab.
# The person's Sleep (c_abi_freeze_now_host.mm, tab/106) uses the same page: lock() holds a Web
# Lock for a while, soundFor() is heard for a while and then stops.
FREEZE_PAGE = b"""<!doctype html><html><head><title>freeze-ready</title></head>
<body style="margin:0;background:#26a"><div id="box" style="width:50px;height:50px;background:#fff"></div>
<video id="v" muted autoplay playsinline style="width:200px"></video><script>
var boot = Math.random().toString(36).slice(2), ticks = 0, last = performance.now(), maxGap = 0;
var freezes = 0, resumes = 0, changes = 0, audio = null;
var share = {share: 'idle', frames: 0};
var armed = {armed: false, fired: false, late: 0, opened: 'idle', activation: 'idle', notification: 'idle', alerted: false}, popup = null;
document.addEventListener('freeze', function () { freezes++; });
document.addEventListener('resume', function () { resumes++; });
document.addEventListener('visibilitychange', function () { changes++; });
setInterval(function () {
  var now = performance.now();
  if (now - last > maxGap) maxGap = now - last;
  last = now; ticks++;
  document.getElementById('box').style.marginLeft = (ticks % 20) * 5 + 'px';
  document.title = 'tick ' + ticks;
}, 250);
function state() {
  return {boot: boot, ticks: ticks, maxGap: Math.round(maxGap), freezes: freezes, resumes: resumes, changes: changes,
          hidden: document.hidden, wasDiscarded: !!document.wasDiscarded, sound: audio ? audio.state : 'none',
          share: share.share, frames: share.frames, armed: armed, popupClosed: popup ? popup.closed : null};
}
function mark() { maxGap = 0; last = performance.now(); return state(); }
function sound() {
  audio = new AudioContext();
  var o = audio.createOscillator(), g = audio.createGain();
  g.gain.value = 0.05; o.connect(g); g.connect(audio.destination); o.start();
  return audio.state;
}
var locked = 'idle';
function lock(ms) {
  locked = 'asking';
  navigator.locks.request('freeze-now', function () {
    locked = 'held';
    return new Promise(function (done) { setTimeout(function () { locked = 'released'; done(); }, ms); });
  });
  return true;
}
function lockState() { return locked; }
function soundFor(ms) {
  var state = sound();
  setTimeout(function () { audio.close(); }, ms);
  return state;
}
function guard() { window.onbeforeunload = function (e) { e.preventDefault(); return 'unsaved'; }; return true; }
function ask() {
  share = {share: 'pending', frames: 0};
  navigator.mediaDevices.getDisplayMedia({video: true, audio: false}).then(function (stream) {
    var track = stream.getVideoTracks()[0], now = share;
    track.addEventListener('ended', function () { now.share = 'ended'; });
    document.getElementById('v').srcObject = stream;
    var reader = new MediaStreamTrackProcessor({track: track}).readable.getReader();
    (function pump() {
      reader.read().then(function (result) {
        if (result.done) return;
        now.frames++; result.value.close(); pump();
      }, function () {});
    })();
    now.share = 'live';
  }, function (error) { share.share = 'error:' + error.name + ':' + error.message; });
  return true;
}
// Everything a page could want the browser to do for it, asked from a timer.
function arm(ms) {
  var at = performance.now();
  armed.armed = true;
  setTimeout(function () {
    armed.fired = true; armed.late = Math.round(performance.now() - at - ms);
    armed.activation = navigator.userActivation.isActive;
    try { popup = window.open('/visit-a'); } catch (e) { armed.opened = 'error:' + e.name; }
    if (armed.opened === 'idle') armed.opened = !!popup;
    try {
      armed.notification = 'asked';
      Notification.requestPermission().then(function (p) { armed.notification = p; }, function (e) { armed.notification = 'error:' + e.name; });
    } catch (e) { armed.notification = 'error:' + e.name; }
    var a = document.createElement('a'); a.href = '/download/small'; a.download = ''; document.body.appendChild(a); a.click();
    alert('asked from a timer'); armed.alerted = true;
  }, ms);
  return true;
}
</script></body></html>"""


def main():
    build_gate()
    strict_audit = knows_no_ipv6_probe(OUT)
    # Security PIN-159 addendum 5: detection fails closed. Every 159 engine of this line has
    # tab/117; one where it can't be found in any engine binary is not run with a weaker audit.
    if engine_major(OUT) >= 159 and not strict_audit:
        raise SystemExit(f"{OUT} is a Chromium {engine_major(OUT)} engine, but tab/117's "
                         f"{NO_IPV6_PROBE_SWITCH} is in none of its binaries (the framework, libchrome_dll.dylib). "
                         "Not run: the strict audit can't be trusted to be on.")
    if drops_test_switches(OUT) and not engine_names(OUT, REQUIRE_TEST_SWITCHES_ENV):
        print(f"{OUT} has no {REQUIRE_TEST_SWITCHES_ENV} refusal (before tab/117): a host is refused only by its "
              "source (refuse_offline_unsafe_host)", flush=True)
    route_skips = []
    # Keep physical helper bundles/Info.plists (qa_copy clones, never links). A symlinked
    # Frameworks directory prevents sandboxed NSBundle metadata discovery in this native harness.
    workspace, app, executable = qa_engine("c-abi")
    server = ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    lsof = LsofSample(workspace) if os.environ.get("REARC_LSOF_SAMPLE") == "1" else None
    ran_kinds = []
    if lsof:
        lsof.thread.start()
    try:
        for kind in (sys.argv[1:] or ("launch", "devtools", "client_certificates", "links", "interstitials", "auth", "save", "leak", "autofill", "extensions", "pip", "pip_embedded", "perf", "drops", "print", "fullscreen", "search", "history", "danger", "discard", "passwords", "context", "permissions", "files", "dialogs", "helpers", "find", "downloads", "webui", "migration", "shutdown", "shutdown_veto", "fast_quit", "core", "services", "urls", "eval", "scheme_return", "profiles", "containers", "identity", "zoom", "messages", "branding", "theme", "display_capture", "dark_mode", "freeze", "freeze_now", "local_passkeys", "native_messaging", "safe_browsing_state", "old_downloads", "initial_preferences", "external_extensions", "otr_actions", "otr_visibility", "boost_markers", "debugger_sessions", "agent_compat", "extension_tab_groups", "pending_address", "no_ipv6_probe", "no_suggest", "site_data", "autofill_local", "no_dns_probe", "discard_asking")):
            if lsof:
                lsof.kind = kind
            ran_kinds.append(kind)
            Fixture.suggest_probe = kind == "no_suggest"
            Fixture.site_data_requests = [] if kind == "site_data" else None
            Fixture.discard_asking_beacons = {}
            Fixture.suggest_requests = []
            # Security (PRE-tab-117): no IPv6 route to the probe address, or the kind is not started.
            route = ipv6_probe_route()
            if route:
                print(f"{kind}: NOT STARTED: the Mac has an IPv6 route to {IPV6_PROBE_ADDRESS} ({route}); Chromium's "
                      "IPv6 reachability probe would leave the Mac. Rerun when `route -n get -inet6 "
                      f"{IPV6_PROBE_ADDRESS}` says \"not in table\".", flush=True)
                route_skips.append(kind)
                continue
            if kind == "no_ipv6_probe" and not strict_audit:
                print(f"{kind}: skipped: {OUT} has no {NO_IPV6_PROBE_SWITCH} (tab/117)", flush=True)
                continue
            refusal = owner_away_refusal(kind)
            if refusal:
                print(f"{kind} NOT RUN: it may make its host the active app, and the owner may be at the Mac: {refusal}", flush=True)
                raise SystemExit(f"{kind} refused: run it while the owner is away (security PIN-159 addendum 6)")
            source = ENGINE / f"tests/c_abi_{kind}_host.mm"
            refuse_offline_unsafe_host(kind, source.read_text(errors="replace"), OUT)
            # No host shows a Dock tile or becomes the active app, since a person may be typing
            # in another app while it runs:
            # - the copy checks in with LaunchServices as background-only from its first instant
            #   (a host's TransformProcessType comes after the check-in; a regular app showed a
            #   tile until then, 2026-12-01). Not LSUIElement: Chromium reads that as "I am a
            #   helper" and looks for its framework three folders too high;
            # - with REARC_HOST_REFUSES_ACTIVATION, c_abi_no_activation.mm makes the host
            #   background-only before AppKit finishes launching (the window server once activated
            #   a host with no activation call in it) and refuses every activation call (Chromium
            #   activates the app on some paths).
            # Only a run with the screen token may opt out (REARC_TEST_ON_SCREEN=1), for the kinds
            # that need a window on screen (fullscreen, perf).
            off_screen = os.environ.get("REARC_TEST_ON_SCREEN") != "1"
            info = str(app / "Contents/Info.plist")
            if off_screen:
                subprocess.run(["plutil", "-replace", "LSBackgroundOnly", "-bool", "true", info], check=True)
            else:
                subprocess.run(["plutil", "-remove", "LSBackgroundOnly", info], capture_output=True)
            subprocess.run([
                "xcrun", "clang++", "-std=c++20", "-fobjc-arc", f"-I{BRIDGE}",
                # c_abi_no_activation.mm keeps an off-screen host inactive (see above);
                # c_abi_private_pasteboard.mm keeps the engine's clipboard off the person's, with
                # the shell's one stand-in (shell/Sources/PasteboardStandIn, included as source).
                f"-I{ENGINE.parent / 'shell/Sources/PasteboardStandIn/include'}",
                str(source), str(ENGINE / "tests/c_abi_no_activation.mm"),
                str(ENGINE / "tests/c_abi_private_pasteboard.mm"), "-framework", "AppKit", "-framework", "QuartzCore", "-framework", "ImageIO", f"-F{OUT}", "-framework",
                "Chromium Framework", f"-Wl,-rpath,{OUT}", "-o", str(executable),
            ], check=True)
            build_gate()
            profile = workspace / f"profile-{kind}"
            env = host_environment(workspace, REARC_TEST_PORT=str(server.server_port), **{REQUIRE_TEST_SWITCHES_ENV: "1"})
            if off_screen:
                env["REARC_HOST_REFUSES_ACTIVATION"] = "1"
            else:
                # With the screen token the host's window must be key in the active app.
                env["REARC_HOST_ACTIVATES"] = "1"
            if kind in ("files", "context", "drops"):
                files = (workspace / f"files-{kind}").resolve()
                (files / "folder/sub").mkdir(parents=True, exist_ok=True)
                for name in ("a.txt", "b.txt", "folder/sub/c.txt"):
                    (files / name).write_text(name)
                (files / "folder/escape").symlink_to(files / "a.txt")
                if kind == "drops":
                    (files / "pixel.png").write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(b"\0\x11\x22\x33")) + chunk(b"IEND", b""))
                env["REARC_FILES_DIR"] = str(files)
            if kind in ("autofill", "save", "interstitials", "autofill_local"):
                https, spki = https_fixture(workspace)
                env["REARC_TEST_HTTPS_PORT"] = str(https.server_port)
                env["REARC_TEST_SPKI"] = spki
            if kind == "client_certificates":
                mtls, spki, fingerprints = mtls_fixture(workspace)
                env["REARC_TEST_MTLS_PORTS"] = ",".join(str(m.server_port) for m in mtls)
                env["REARC_TEST_SPKI"] = spki
                env["REARC_CLIENT_FP_A"], env["REARC_CLIENT_FP_D"] = fingerprints["client_1"], fingerprints["client_2"]
            if kind in ("extensions", "otr_actions"):
                # otr_actions (a private window's toolbar): the same popup and onClicked fixtures.
                fixtures = write_extensions((workspace / f"{kind}-fixtures").resolve())
                env["REARC_EXTENSION_DIRS"] = ",".join(str(f) for f in fixtures)
                env["REARC_DROP_CRX"] = os.environ["REARC_DROP_CRX"]
                env["REARC_DROP_CRX_ID"] = os.environ["REARC_DROP_CRX_ID"]
                if kind == "otr_actions" and drops_test_switches(OUT):
                    # A release engine with --load-extension ends ReArcEngineShutdown in Chromium's
                    # teardown watchdog (exit code 2), whatever the host did before it.
                    env["REARC_OTR_SKIP_SHUTDOWN"] = "1"
            if kind == "no_suggest" and drops_test_switches(OUT):
                # A release engine ends ReArcEngineShutdown in Chromium's teardown watchdog after
                # this host's calls (seen 2026-12-05, three runs): the host leaves without it.
                env["REARC_NO_SUGGEST_SKIP_SHUTDOWN"] = "1"
            if kind == "autofill_local" and drops_test_switches(OUT):
                # The same watchdog after this host's steps (seen 2026-12-13, Chromium 160).
                env["REARC_AUTOFILL_LOCAL_SKIP_SHUTDOWN"] = "1"
            if kind == "agent_compat":
                # What an agent extension can do with Darni's windows (agent integration step 1).
                # REARC_AGENT_VARIANT=openai: the calls of OpenAI's ChatGPT extension instead of Claude's.
                writer = write_agent_compat_openai_extension if os.environ.get("REARC_AGENT_VARIANT") == "openai" else write_agent_compat_extension
                fixtures = writer((workspace / f"{kind}-fixtures").resolve())
                env["REARC_AGENT_VARIANT"] = os.environ.get("REARC_AGENT_VARIANT", "claude")
                env["REARC_EXTENSION_DIRS"] = ",".join(str(f) for f in fixtures)
                if drops_test_switches(OUT):
                    # A release engine with --load-extension ends ReArcEngineShutdown in Chromium's
                    # teardown watchdog.
                    env["REARC_AGENT_SKIP_SHUTDOWN"] = "1"
            if kind == "extension_tab_groups":
                # Extension tab groups told to the host (tab/116): two fixtures.
                fixtures = write_group_extensions((workspace / f"{kind}-fixtures").resolve())
                env["REARC_EXTENSION_DIRS"] = ",".join(str(f) for f in fixtures)
                if drops_test_switches(OUT):
                    env["REARC_GRP_SKIP_SHUTDOWN"] = "1"
            if kind == "debugger_sessions":
                # Debugger sessions told to the host (tab/112, DB-01): two fixtures.
                fixtures = write_debugger_session_extensions((workspace / f"{kind}-fixtures").resolve())
                env["REARC_EXTENSION_DIRS"] = ",".join(str(f) for f in fixtures)
                if drops_test_switches(OUT):
                    env["REARC_DBG_SKIP_SHUTDOWN"] = "1"
            if kind == "otr_visibility":
                # What extensions see of a private window (security PW-T1): two watchers.
                fixtures = write_watcher_extensions((workspace / f"{kind}-fixtures").resolve())
                env["REARC_EXTENSION_DIRS"] = ",".join(str(f) for f in fixtures)
                if drops_test_switches(OUT):
                    env["REARC_OTR_SKIP_SHUTDOWN"] = "1"
            if kind in ("downloads", "danger", "extensions", "freeze"):
                downloads = (workspace / f"downloads-{kind}").resolve()
                downloads.mkdir(exist_ok=True)
                env["REARC_DOWNLOAD_DIR"] = str(downloads)
            if kind == "initial_preferences":
                # Security IP-01: a scratch home with the per-user initial preferences file an
                # unbundled host would look for (product folder "Chromium"). Never the real home.
                fake_home = (workspace / "initial-preferences-home").resolve()
                planted = fake_home / "Library/Application Support/Chromium/Chromium Initial Preferences"
                planted.parent.mkdir(parents=True, exist_ok=True)
                planted.write_text(json.dumps({
                    "homepage": IP01_MARKER, "homepage_is_newtabpage": False,
                    "safebrowsing": {"enabled": False},
                    "session": {"restore_on_startup": 4, "startup_urls": [IP01_MARKER]},
                    "distribution": {"skip_first_run_ui": True}}))
                env["CFFIXED_USER_HOME"] = str(fake_home)
                env["REARC_IP_PLANTED_FILE"] = str(planted)
            if kind == "external_extensions":
                # Security EX-01 (tab/109): what an installer would put into Google Chrome's
                # system folder, in a stand-in for it. Nothing is written under /Library.
                fake_system = (workspace / "external-extensions-system").resolve()
                fake_system.mkdir(exist_ok=True)
                entry = {"external_update_url": "http://127.0.0.1:9/planted-external-extension"}
                (fake_system / f"{EX01_EXTENSION_ID}.json").write_text(json.dumps(entry))
                (fake_system / "external_extensions.json").write_text(json.dumps({EX01_EXTENSION_ID: entry}))
                env["REARC_EX_FAKE_SYSTEM_DIR"] = str(fake_system)
                env["REARC_EX_USER_DATA_DIR"] = str(profile)
            if kind == "native_messaging":
                # Security NM-01 (tab/107): a manifest only in the stand-in for the system folder
                # and one only in the user folder. Nothing is written under /Library.
                fake_system = (workspace / "native-messaging-system").resolve()
                fake_system.mkdir(exist_ok=True)
                (profile / "NativeMessagingHosts").mkdir(parents=True, exist_ok=True)
                env["REARC_NM_FAKE_SYSTEM_DIR"] = str(fake_system)
                env["REARC_NM_SYSTEM_HOST"], env["REARC_NM_USER_HOST"] = "com.darni.test.system_only", "com.darni.test.user_host"
                for folder, name in ((fake_system, env["REARC_NM_SYSTEM_HOST"]), (profile / "NativeMessagingHosts", env["REARC_NM_USER_HOST"])):
                    (folder / f"{name}.json").write_text(json.dumps({
                        "name": name, "description": "Darni engine test, never launched", "path": "/usr/bin/false",
                        "type": "stdio", "allowed_origins": ["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"]}))
            phases = range(4) if kind == "no_ipv6_probe" else range(4) if kind == "devtools" else range(3) if kind == "shutdown" else range(2) if kind in ("fast_quit", "discard", "profiles", "containers", "zoom", "migration", "leak", "old_downloads", "autofill_local") else range(1)
            for phase in phases:
                # The route guard again before each later phase: a route can appear mid-kind.
                if phase and (route := ipv6_probe_route()):
                    print(f"{kind} phase={phase}: NOT STARTED: the Mac has an IPv6 route to {IPV6_PROBE_ADDRESS} ({route})", flush=True)
                    route_skips.append(f"{kind}:{phase}")
                    break
                if kind == "devtools":
                    env["REARC_DEVTOOLS_MODE"] = str(phase)
                if kind == "discard":
                    if phase: env["REARC_DISCARD_DISABLED"] = "1"
                    else: env.pop("REARC_DISCARD_DISABLED", None)
                if kind == "shutdown":
                    env["REARC_SHUTDOWN_MODE"] = str(phase)
                elif kind == "fast_quit":
                    env["REARC_FAST_QUIT_MODE"] = str(phase)
                    # Security PIN-159 addendum 5: a debug engine gets 10 s; the 1 s bound counts on release only.
                    env["REARC_FAST_QUIT_BOUND_MS"] = "1000" if drops_test_switches(OUT) else "10000"
                elif kind == "autofill_local":
                    # The two phases differ in the launch's off list only (below). The address and
                    # the card are saved before the first one.
                    if not phase:
                        seed_autofill_profile(profile, workspace)
                elif phase and kind != "discard":
                    env["REARC_CONTAINER_SECOND" if kind == "containers" else "REARC_MIGRATION_SECOND" if kind == "migration" else "REARC_PROFILE_SECOND" if kind == "profiles" else "REARC_LEAK_SECOND" if kind == "leak" else "REARC_OLD_DOWNLOADS_SECOND" if kind == "old_downloads" else "REARC_ZOOM_SECOND"] = "1"
                if kind == "old_downloads" and phase:
                    seed_old_downloads(profile / "Default/History", workspace / "old-downloads")
                if kind == "migration" and phase:
                    (profile / "alias").symlink_to("Default", target_is_directory=True)
                suffix = "-disabled" if kind == "discard" and phase else "-control" if kind == "autofill_local" and phase else f"-mode{phase}" if kind in ("shutdown", "devtools", "no_ipv6_probe") else '-reopen' if phase else ''
                log = ENGINE / f"runtime-abi-{kind}{suffix}.log"
                netlog = workspace / f"netlog-{kind}{suffix}.json"
                quiet_local_state(profile)
                with log.open("wb") as output:
                    result = subprocess.run(host_command(app, profile, timeout=scaled_timeout("300" if kind in ("freeze", "freeze_now") else "120" if kind in ("devtools", "client_certificates", "links", "interstitials", "auth", "save", "leak", "autofill", "extensions", "pip", "pip_embedded", "perf", "drops", "print", "fullscreen", "search", "helpers", "webui", "urls", "profiles", "migration", "dialogs", "files", "permissions", "context", "passwords", "display_capture", "dark_mode", "otr_actions", "otr_visibility", "boost_markers", "debugger_sessions", "agent_compat", "extension_tab_groups", "pending_address", "no_suggest", "site_data", "autofill_local", "no_dns_probe", "discard_asking") else "45"), switches=[
                        f"--log-net-log={netlog}",
                        "--enable-logging=stderr",  # so an ignored test switch shows in the log (below)
                        # Chromium's "Your profile could not be opened correctly" is a modal alert on
                        # the screen that stops the host until its timeout. Without it the host's own
                        # assertions report what the profile lost.
                        "--noerrdialogs",
                        *NO_OUTSIDE_NETWORK,
                        *([NO_IPV6_PROBE_SWITCH] if strict_audit and (kind != "no_ipv6_probe" or phase == 0) else []),
                        *(NO_IPV6_PROBE_FEATURE_ARGS[phase] if kind == "no_ipv6_probe" else []),
                        *(["--process-per-site", *(["--disable-features=WebContentsDiscard"] if phase else [])] if kind == "discard" else []),
                        *(["--safebrowsing-manual-download-blacklist=" + hashlib.sha256(b"a" * 65536).hexdigest()] if kind == "danger" else []),
                        *(["--remote-debugging-port=0", "--enable-logging=stderr", "--vmodule=close_controller=1,rearc_keep_alive=1,keep_alive_registry=1,devtools_ui_bindings=1"] if kind in ("display_capture", "devtools", "webui", "helpers", "permissions", "passwords", "fullscreen", "pip", "extensions", "autofill", "leak", "save", "interstitials") else []),
                        *(["--disable-backgrounding-occluded-windows"] if kind in ("freeze", "freeze_now", "display_capture", "dark_mode", "theme", "devtools", "helpers", "permissions", "passwords", "fullscreen", "pip", "pip_embedded", "perf", "extensions", "otr_actions", "otr_visibility", "boost_markers", "debugger_sessions", "agent_compat", "extension_tab_groups", "pending_address", "autofill", "leak", "save", "interstitials", "site_data", "autofill_local", "no_dns_probe", "discard_asking") else []),
                        *(["--use-fake-device-for-media-stream"] if kind == "permissions" else []),
                        # Chromium's own parameters: a tab hidden a second ago may be frozen (a release
                        # keeps five minutes). The sound of the page that must not be frozen goes to a
                        # fake output stream, not --mute-audio (see freeze_now below), so Chromium's own
                        # audible and recently-audible reasons are exercised too.
                        *(["--enable-features=CPUMeasurementInFreezingPolicy:freezing_visible_protection_time/1s/freezing_audio_protection_time/1s",
                           "--disable-audio-output", "--autoplay-policy=no-user-gesture-required"] if kind == "freeze" else []),
                        # The person's Sleep (tab/106) is tested at the release times: no protection
                        # time is shortened, so Chromium waits its five minutes after a tab was last
                        # visible or heard. The sound goes to a fake output stream, no device: not
                        # --mute-audio, which zeroes the samples before Chromium measures them, so a
                        # page would never be audible (or recently audible) to its freezing policy.
                        *(["--disable-audio-output", "--autoplay-policy=no-user-gesture-required"] if kind == "freeze_now" else []),
                        *(["--autoplay-policy=no-user-gesture-required"] if kind in ("pip", "pip_embedded") else []),
                        # The bridge logs every activation it ignores (ReArcTabDelegate::ActivateContents);
                        # the count says whether the page's own focus() of steps 7 and 8 reached it.
                        *(["--vmodule=tab_delegate=1"] if kind == "pip_embedded" else []),
                        # The discard ask's answers and replies (discard_adapter.cc), for the record.
                        *(["--vmodule=discard_adapter=1,close_controller=1"] if kind == "discard_asking" else []),
                        # Chromium's testing configuration turns this on; named here so the run does
                        # not depend on that (c_abi_old_downloads_host.mm).
                        *(["--enable-features=RemoveOldDownloadsFromHistory"] if kind == "old_downloads" and phase else []),
                        # The stand-in for Chromium's system-wide native messaging folder, and two
                        # switches of Chromium 159 a release engine must drop (tab/078).
                        # Dropped by a release engine (tab/078). A debug engine passes every switch
                        # through and would read the planted file, so it is not given the switch.
                        *(["--force-first-run"] if kind == "initial_preferences" and drops_test_switches(OUT) else []),
                        *([f"--rearc-test-system-external-extensions-dir={env['REARC_EX_FAKE_SYSTEM_DIR']}"] if kind == "external_extensions" else []),
                        *([f"--rearc-test-system-native-messaging-dir={env['REARC_NM_FAKE_SYSTEM_DIR']}",
                           "--use-fake-native-screen-capture-picker", "--use-fake-dmserver"] if kind == "native_messaging" else []),
                        *([f"--mark_as_phishing=http://127.0.0.1:{server.server_port}/phishing-a,http://localhost:{server.server_port}/phishing-b"] if kind == "interstitials" else []),
                        # The locked test session never makes the window key; Chromium
                        # shows suggestions only for a focused view (test switch only).
                        *(["--ignore-certificate-errors-spki-list=" + env["REARC_TEST_SPKI"],
                           "--disable-features=RWHVMacHasFocusReturnsFalseForNonKeyWindow"] if kind in ("autofill", "save") else []),
                        # A shipped Darni's own feature lists (the harness's other kinds run the bridge
                        # as built). autofill_local: its control phase leaves the Autofill server on;
                        # the focus feature is off as in the self-test's launch, since the window is
                        # never key. no_dns_probe: the lists as they are.
                        *(["--ignore-certificate-errors-spki-list=" + env["REARC_TEST_SPKI"],
                           *shipped_list_switches(drop_disabled=[AUTOFILL_SERVER_FEATURE] if phase else [],
                                                  add_disabled=["RWHVMacHasFocusReturnsFalseForNonKeyWindow"])]
                          if kind == "autofill_local" else []),
                        *(shipped_list_switches() if kind == "no_dns_probe" else []),
                        # Test-only memory ClientCertStore (debug builds only, also
                        # requires the mock keychain); no Keychain identity lookup.
                        *(["--ignore-certificate-errors-spki-list=" + env["REARC_TEST_SPKI"],
                           f"--rearc-test-client-cert-dir={CLIENT_CERTS}", "--enable-logging=stderr"] if kind == "client_certificates" else []),
                        *(["--load-extension=" + env["REARC_EXTENSION_DIRS"],
                           f"--apps-gallery-url=http://localhost:{server.server_port}/",
                           f"--apps-gallery-update-url=http://localhost:{server.server_port}/webstore/extension.crx"] if kind in ("extensions", "otr_actions") else []),
                        *(["--load-extension=" + env["REARC_EXTENSION_DIRS"]] if kind == "otr_visibility" else []),
                        *(["--load-extension=" + env["REARC_EXTENSION_DIRS"]] if kind == "agent_compat" else []),
                        *(["--load-extension=" + env["REARC_EXTENSION_DIRS"]] if kind == "extension_tab_groups" else []),
                        # tab/112: Chrome's switch that hides its own warning must hide nothing from the host.
                        *(["--load-extension=" + env["REARC_EXTENSION_DIRS"], "--silent-debugger-extension-api"]
                          if kind == "debugger_sessions" else []),
                    ]), stdout=output, stderr=subprocess.STDOUT, env=env)
                quit_at = time.time()
                for block in activation_events(log.read_text(errors="replace")):
                    ACTIVATION_EVENTS.append((f"{kind}{suffix}", block))
                    print(f"{kind}{suffix}: {block.splitlines()[0]} (stack in the activation summary)", flush=True)
                assert REFUSED_LINE not in log.read_text(errors="replace"), (
                    f"{kind}: the engine refused to start: it would have dropped a test switch (the host did not "
                    f"call ReArcEngineAllowTestSwitches first); nothing ran; {log}")
                ignored = ignored_test_switches(log.read_text(errors="replace"))
                assert not ignored, (f"{kind}: the engine ignored test switch(es) {ignored}; the host must call "
                                     f"ReArcEngineAllowTestSwitches, or it may reach the outside network; {log}")
                assert result.returncode == 0, f"{kind}: rc={result.returncode}; {log}"
                print(f"{kind} phase={phase} PASS ({log})", flush=True)
                if kind == "pip_embedded":
                    # Steps 7 and 8 begin where the host enters picture-in-picture for them. An
                    # activation the bridge logs before that is step 4's own "back to tab" (on
                    # Chromium 160 it comes before the exit and is logged as it arrives).
                    text = log.read_text(errors="replace")
                    page_steps = text.partition("PIP step=7 phase=0")[2]
                    reached = page_steps.count("ActivateContents ignored")
                    print("pip_embedded: in the page's own steps (7 and 8) "
                          + (f"{reached} activation(s) reached the bridge and were ignored" if reached else
                             "no activation reached the bridge: Blink did not pass the page's focus() on "
                             "(an evaluation carries no user activation)")
                          + f"; {text.count('ActivateContents ignored') - reached} before them", flush=True)
                if kind == "site_data":
                    # Security C5: the clears and the connection call ask nothing of their own. Every
                    # request is one of the pages' own loads (the page, its frame, the numbered file,
                    # the icon a page asks for), from the two fixture hosts.
                    import re as _re
                    own = _re.compile(r"^/(sd-page\?\d+|sd-frame|sd-cached|favicon\.ico)$")
                    hosts = {f"127.0.0.1:{server.server_port}", f"localhost:{server.server_port}"}
                    other = [(path, host) for path, host in Fixture.site_data_requests if not own.match(path) or host not in hosts]
                    assert not other, f"site_data: requests that are not the pages' own: {other[:10]}"
                    cached = sum(1 for path, _ in Fixture.site_data_requests if path == "/sd-cached")
                    print(f"site_data: {len(Fixture.site_data_requests)} fixture request(s), all the pages' own "
                          f"({cached} of the numbered file); no request of the engine's own PASS", flush=True)
                if (env.get("REARC_OTR_SKIP_SHUTDOWN") or env.get("REARC_NO_SUGGEST_SKIP_SHUTDOWN")
                        or env.get("REARC_AUTOFILL_LOCAL_SKIP_SHUTDOWN")) and not wait_for_netlog(netlog):
                    print(f"{kind}: the net log was not finished within 10 s; its whole events are audited", flush=True)
                outside = audit_netlog(netlog, f"{kind}{suffix}")
                # no_ipv6_probe phases 1 to 3 show the probe on purpose (checked below): the usual rule.
                connects = outside_connects(netlog, strict=strict_audit and (kind != "no_ipv6_probe" or phase == 0))
                if connects:
                    print(f"{kind}: outside connects {connects}; the sockets' events:", *outside_connect_details(netlog, connects), sep="\n  ")
                assert netlog.exists() and not connects, (kind, connects, netlog)
                if kind == "no_ipv6_probe":
                    check_no_ipv6_probe(phase, log.read_text(errors="replace"), netlog)
                if kind == "no_suggest":
                    check_no_suggest(log.read_text(errors="replace"), netlog, list(Fixture.suggest_requests))
                if kind == "autofill_local":
                    check_autofill_local(phase, log.read_text(errors="replace"), netlog)
                if kind == "no_dns_probe":
                    check_no_dns_probe(log.read_text(errors="replace"), netlog)
                if kind == "fast_quit":
                    check_fast_quit_left_nothing(workspace, profile, quit_at)
                if kind == "leak":
                    leak = "passwordsleakcheck" in (netlog.read_text(errors="replace") if netlog.exists() else "")
                    print(f"leak phase={phase} leak-check request attempted={leak}", flush=True)
                    if phase:
                        assert not leak, "leak check attempted with password_leak_detection off"
                        print("No leak-check request with leak detection off PASS", flush=True)
            if kind == "old_downloads":
                with contextlib.closing(sqlite3.connect(f"file:{profile / 'Default/History'}?mode=ro", uri=True)) as db:
                    kept = [row[0] for row in db.execute("SELECT guid FROM downloads ORDER BY start_time")]
                assert kept == [old_download_guid(days) for days in OLD_DOWNLOAD_DAYS], kept
                print(f"History DB still holds all {len(kept)} downloads, the three older than 90 days among them PASS", flush=True)
            if kind == "initial_preferences":
                preferences = (profile / "Default/Preferences").read_text(errors="replace")
                assert IP01_MARKER not in preferences, "the planted initial preferences reached the profile"
                assert json.loads(preferences).get("safebrowsing", {}).get("enabled") is not False, "Safe Browsing was turned off by the planted file"
                assert not (profile / "First Run").exists(), "a first run was recorded"
                if drops_test_switches(OUT):
                    assert "ReArc engine: ignoring launch switch --force-first-run" in log.read_text(errors="replace")
                print("A planted initial preferences file reached nothing in the new profile"
                      + (", and --force-first-run was dropped" if drops_test_switches(OUT) else "") + " PASS", flush=True)
            if kind == "external_extensions":
                assert not (profile / "NoSystemExternalExtensions").exists(), "the engine made the folder it points the system provider at"
                for name in ("Preferences", "Secure Preferences"):
                    stored = profile / "Default" / name
                    assert EX01_EXTENSION_ID not in (stored.read_text(errors="replace") if stored.exists() else ""), f"{name} names the planted extension"
                print("The profile holds nothing of the extension planted in the stand-in system folder PASS", flush=True)
            if kind == "native_messaging" and drops_test_switches(OUT):
                dropped = set(re.findall(r"ReArc engine: ignoring launch switch (\S+)", log.read_text(errors="replace")))
                assert {"--use-fake-native-screen-capture-picker", "--use-fake-dmserver"} <= dropped, dropped
                print("A release engine drops --use-fake-native-screen-capture-picker and --use-fake-dmserver PASS", flush=True)
            if kind == "links":
                print("Link HTTP Referer headers", Fixture.link_referrers, flush=True)
                assert len(Fixture.link_referrers) == 6, Fixture.link_referrers
                expected_referrer = f"http://127.0.0.1:{server.server_port}/link-open"
                assert Fixture.link_referrers[:5] == [expected_referrer] * 5 and Fixture.link_referrers[5] == "", Fixture.link_referrers
                print("Five Chromium referrers and noreferrer suppression verified on HTTP server PASS", flush=True)
            if kind == "client_certificates":
                for mtls_server in mtls:  # Keep the shared fixture `server` intact.
                    mtls_server.shutdown()
                    mtls_server.server_close()
                text = log.read_text(errors="replace")
                print("Mutual TLS requests served", MutualTLS.served, "aborted handshakes", MutualTLS.handshake_failures, flush=True)
                served = [(path, cn) for _, path, cn in MutualTLS.served]
                assert served == [("/select", "Client Cert D"), ("/cached", "Client Cert D"),
                                  ("/after-acquire", "Client Cert A"), ("/after-sign", "Client Cert A")], served
                assert '"net_error":-110' in netlog.read_text(errors="replace"), "no ERR_SSL_CLIENT_AUTH_CERT_NEEDED abort"
                assert "TEST CLIENT CERT memory store (no Keychain)" in text and "TEST CLIENT CERT acquiring private key" in text
                closing = text.index("CLIENTCERT closing during signing")
                started = text.rfind("TEST CLIENT CERT signing started", 0, closing)
                assert started >= 0, "signing not in flight at close"
                assert text.find("TEST CLIENT CERT signing resumed", started) > closing, "signing finished before close"
                print("Server saw only selected identities; memory store, delayed acquisition and close-during-signing ordering PASS", flush=True)
            if kind == "search":
                queries = list(Fixture.suggest_queries)
                print("Suggest requests", queries, flush=True)
                assert any(q.startswith("visit") for q in queries), queries
                assert not any("privateonly" in q for q in queries), queries
                print("Regular remote suggest observed; no OTR suggest request PASS", flush=True)
            if kind == "danger":
                assert [(p.name, p.stat().st_size) for p in downloads.iterdir()] == [("rearc-danger-keep.sh", 65536)]
                print("Kept file present; discarded temporary/final files absent PASS", flush=True)
            if kind == "passwords":
                with sqlite3.connect(f"file:{profile / 'Default/Login Data'}?mode=ro", uri=True) as db:
                    saved = db.execute("SELECT username_value, date_created, date_password_modified, length(password_value), blacklisted_by_user FROM logins").fetchall()
                credentials = [r for r in saved if not r[4]]
                assert len(credentials) == 1 and credentials[0][0] == 'wave18c-saved', saved
                assert credentials[0][2] > credentials[0][1] and credentials[0][3] > 0, saved
                assert sum(bool(r[4]) for r in saved) == 1, saved
                print('Password save/update timestamp + never blocklist, dismissed credentials absent PASS', flush=True)
            if kind == "permissions":
                exceptions = json.loads((profile / 'Default/Preferences').read_text())['profile']['content_settings']['exceptions']
                for name, setting in (('notifications',1),('midi_sysex',2),('media_stream_camera',2),('media_stream_mic',2)):
                    assert any(v.get('setting') == setting for k,v in exceptions.get(name,{}).items() if str(server.server_port) in k), (name,exceptions.get(name))
                assert not any(str(server.server_port) in k for name in ('clipboard','geolocation','geolocation_with_options') for k in exceptions.get(name,{})), exceptions
                print('Durable notification/MIDI/media prefs present; transient clipboard/geolocation prefs absent PASS', flush=True)
            if kind == "helpers":
                base = f"http://127.0.0.1:{server.server_port}"
                with sqlite3.connect(f"file:{profile / 'Default/History'}?mode=ro", uri=True) as db:
                    rows = dict(db.execute("SELECT url, title FROM urls WHERE url LIKE ?", (base + "/visit-%",)).fetchall())
                assert rows == {base + "/visit-a": "ReArc visit A", base + "/visit-b": "ReArc visit B"}, rows
                with sqlite3.connect(f"file:{profile / 'Default/Login Data'}?mode=ro", uri=True) as db:
                    used = db.execute("SELECT times_used, date_last_used FROM logins WHERE username_value='rearc-w18b'").fetchall()
                assert len(used) == 1 and used[0][0] >= 1 and used[0][1] > 0, used
                print(f"History rows {sorted(rows)} and Login Data times_used={used[0][0]} PASS", flush=True)
            if kind == "profiles":
                # Named OTR contexts share their original's GetPath, but storage
                # must remain memory-only. Search all persistent profile files.
                for item in profile.rglob("*"):
                    if item.is_file():
                        assert b"PRIVATE-ONLY-W14" not in item.read_bytes(), item
                        if item.name == "Cookies":
                            with sqlite3.connect(f"file:{item}?mode=ro", uri=True) as db:
                                assert db.execute("SELECT count(*) FROM cookies WHERE name='private'").fetchone()[0] == 0, item
                print("OTR disk marker and persisted private-cookie rows absent PASS", flush=True)
        wave = os.environ.get("REARC_WAVE_LABEL", "w18h")
        kinds_label = "-".join(sys.argv[1:]) if len(sys.argv[1:]) <= 3 else f"{len(sys.argv[1:])}-kinds-{hashlib.sha256(' '.join(sys.argv[1:]).encode()).hexdigest()[:8]}"
        audit_name = f"network-audit-{wave}.log" if not sys.argv[1:] else f"network-audit-{wave}-{kinds_label}.log"
        with (ENGINE / audit_name).open("w") as audit:
            for label, hosts in NETWORK_AUDIT:
                audit.write(f"{label}: {' '.join(hosts) if hosts else 'loopback only'}\n")
            audit.write(f"NO OUTSIDE CONNECT PASS: {len(NETWORK_AUDIT)} processes, every TCP/UDP connect to loopback"
                        + (" (strict: tab/117's switch on, any attempt counted)" if strict_audit else
                           f" (no IPv6 route to {IPV6_PROBE_ADDRESS} before each kind)") + "\n")
        print(f"Network audit: {sum(1 for _, h in NETWORK_AUDIT if h)} of {len(NETWORK_AUDIT)} processes looked up outside names, "
              f"none connected outside (engine/{audit_name})", flush=True)
        if lsof:
            lsof.stopping.set()
            lsof.thread.join()
            lsof.report(OUT, ran_kinds)
    finally:
        print_activation_summary()
        if lsof:
            lsof.stopping.set()
        server.shutdown()
        server.server_close()
    engine_probe.cleanup(workspace, keep=True)  # LaunchServices and the QA defaults domain; the files stay
    print(f"Native app and profiles retained at {workspace}", flush=True)
    if route_skips:
        raise SystemExit(f"NOT STARTED (IPv6 route to {IPV6_PROBE_ADDRESS}): {' '.join(route_skips)}")


if __name__ == "__main__":
    main()
