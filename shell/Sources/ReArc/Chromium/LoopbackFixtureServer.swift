#if REARC_CHROMIUM
import AppKit
import Foundation
import Network

/// Minimal loopback HTTP/1.1 server (127.0.0.1 only) for the self-test's
/// fixture pages and the bench's page set (`ChromiumBench`): the bench adds
/// its routes and a suggest delay through `configure`, and turns request
/// logging off.
final class LoopbackFixtureServer {
    /// Extra routes (path without query -> body and content type), the
    /// request log switch and the suggest endpoint's delay. Read on the
    /// fixture queue, so behind a lock.
    struct Settings {
        var routes: (String) -> (body: Data, type: String)? = { _ in nil }
        var logsRequests = true
        var suggestDelay: TimeInterval = 0
    }
    private static let settingsLock = NSLock()
    nonisolated(unsafe) private static var storedSettings = Settings()
    static var settings: Settings { settingsLock.withLock { storedSettings } }
    static func configure(_ change: (inout Settings) -> Void) { settingsLock.withLock { change(&storedSettings) } }
    private static func log(_ line: @autoclosure () -> String) {
        guard settings.logsRequests else { return }
        print(line())
        fflush(stdout)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "net.rearc.selftest.fixture")

    static let pages: [String: String] = [
        "/search": "<!doctype html><html><head><title>search results</title></head><body>search</body></html>",
        "/a": """
        <!doctype html><html><head><title>\(ChromiumSelfTest.titleA)</title><link rel="icon" href="/favicon.png"></head>
        <body style="margin:0;background:#2a6;font:32px -apple-system"><h1>ReArc selftest page A</h1>
        <p><a href="/boost">boost page</a></p></body></html>
        """,
        // Dark mode for websites (self-test step "dark mode", engine patch tab/105): a page with
        // no dark theme. It says what a page can tell: the CSS system colour Canvas as computed
        // (dark only while the engine darkens the page), whether (prefers-color-scheme: dark)
        // matches, a token made once per document (the same later: no reload), and its query.
        "/dark": """
        <!doctype html><html><head><title>dark-ready</title><style>body{margin:0;background:#fff;color:#000}</style></head>
        <body><div id="probe" style="position:absolute;left:-100px;width:1px;height:1px;background-color:Canvas"></div>
        <p>A page with no dark theme.</p><script>
        window.darkToken = String(Math.random()).slice(2);
        function darkState() {
          var c = getComputedStyle(document.getElementById('probe')).backgroundColor.match(/[\\d.]+/g).slice(0, 3).map(Number);
          return (c[0] + c[1] + c[2] < 200 ? 'dark' : 'light') + ':' + matchMedia('(prefers-color-scheme: dark)').matches
            + ':' + window.darkToken + ':' + location.search;
        }
        </script></body></html>
        """,
        "/boost": """
        <!doctype html><html><head><title>boost-pending</title><script>
        function check(n) {
          var css = getComputedStyle(document.body).backgroundColor;
          var js = document.documentElement.dataset.boostRan;
          var world = typeof rearcBoostSecret === 'undefined' ? 'isolated' : 'leaked';
          if (js === 'js' && css === 'rgb(1, 2, 3)') { document.title = 'boost-ok:' + js + ':' + css + ':' + world; return; }
          if (n > 200) { document.title = 'boost-fail:' + js + ':' + css + ':' + world; return; }
          setTimeout(function () { check(n + 1); }, 25);
        }
        window.addEventListener('load', function () { check(0); });
        </script></head><body style="font:32px -apple-system"><h1>ReArc selftest boost page</h1></body></html>
        """,
        // Title = navigation type and a per-tab load count, so reloads are observable.
        "/nav": """
        <!doctype html><html><head><title>nav-pending</title><script>
        var n = Number(sessionStorage.getItem('rearcNav') || '0') + 1;
        sessionStorage.setItem('rearcNav', String(n));
        document.title = 'nav:' + performance.getEntriesByType('navigation')[0].type + ':' + n;
        </script></head><body style="font:32px -apple-system"><h1>ReArc selftest navigation page</h1></body></html>
        """,
        // History swipe edges: a 4×2 grid of fixed cells, each probed at its centre
        // (ChromiumSelfTest.historySwipeChecks). Cells, row by row: plain text; a custom
        // element with an open shadow root (YouTube, GitHub); a scroller at its start
        // inside a shadow root; a scroller in its middle; a non-scrolling element with
        // overscroll-behavior-x: contain; a scroller at its start with contain; an iframe;
        // a scroller at its end.
        "/swipe-edges": """
        <!doctype html><html><head><title>swipe-edges</title><style>
        html, body { margin: 0; height: 100%; overflow: hidden; font: 16px -apple-system; }
        .cell { position: fixed; width: 25vw; height: 50vh; box-sizing: border-box; }
        .scroller { overflow-x: auto; overflow-y: hidden; white-space: nowrap; }
        .wide { display: inline-block; width: 300vw; height: 100%; background: linear-gradient(90deg, #ddd, #889); }
        </style></head><body>
        <div class="cell" style="left: 0; top: 0">plain text</div>
        <x-card class="cell" id="custom" style="left: 25vw; top: 0"></x-card>
        <x-carousel class="cell" id="shadowScroller" style="left: 50vw; top: 0"></x-carousel>
        <div class="cell scroller" id="middle" style="left: 75vw; top: 0"><span class="wide"></span></div>
        <div class="cell" style="left: 0; top: 50vh; overscroll-behavior-x: contain">contained, no scroller</div>
        <div class="cell scroller" style="left: 25vw; top: 50vh; overscroll-behavior-x: contain"><span class="wide"></span></div>
        <iframe class="cell" style="left: 50vw; top: 50vh; border: 0" srcdoc="<p>frame</p>"></iframe>
        <div class="cell scroller" id="end" style="left: 75vw; top: 50vh"><span class="wide"></span></div>
        <script>
        customElements.define('x-card', class extends HTMLElement {
          constructor() { super(); this.attachShadow({mode: 'open'}).innerHTML = '<div style="height:100%"><slot></slot>card</div>'; }
        });
        customElements.define('x-carousel', class extends HTMLElement {
          constructor() { super(); this.attachShadow({mode: 'open'}).innerHTML =
            '<div style="height:100%;overflow-x:auto;white-space:nowrap"><span style="display:inline-block;width:300vw;height:100%"></span></div>'; }
        });
        const middle = document.getElementById('middle'); middle.scrollLeft = (middle.scrollWidth - middle.clientWidth) / 2;
        const end = document.getElementById('end'); end.scrollLeft = end.scrollWidth;
        document.title = 'swipe-edges-ready';
        </script></body></html>
        """,
        // History swipe pages: YouTube-like, the whole page is custom elements with shadow roots.
        "/swipe-a": """
        <!doctype html><html><head><title>swipe-a</title></head><body style="margin:0;font:32px -apple-system">
        <x-app style="display:block;height:100vh"></x-app><script>
        customElements.define('x-app', class extends HTMLElement {
          constructor() { super(); this.attachShadow({mode: 'open'}).innerHTML = '<x-feed style="display:block;height:100vh">page A</x-feed>'; }
        });
        </script></body></html>
        """,
        // The debugger marker step (DB-01): a tab in a space not on screen and a private tab, each a
        // plain page an extension can attach to (an unserved address showed Chromium's error page,
        // which no debugger may attach to; 159 run 7, 2026-12-01).
        "/dbgsel-hidden": """
        <!doctype html><html><head><title>dbgsel-hidden</title></head><body>debugger target in another space</body></html>
        """,
        "/dbgsel-private": """
        <!doctype html><html><head><title>dbgsel-private</title></head><body>debugger target in a private window</body></html>
        """,
        "/swipe-b": """
        <!doctype html><html><head><title>swipe-b</title></head><body style="margin:0;font:32px -apple-system">
        <x-app style="display:block;height:100vh"></x-app><script>
        customElements.define('x-app', class extends HTMLElement {
          constructor() { super(); this.attachShadow({mode: 'open'}).innerHTML = '<x-feed style="display:block;height:100vh">page B</x-feed>'; }
        });
        </script></body></html>
        """,
        // A button that asks for element fullscreen (needs the click's user activation).
        "/fullscreen": """
        <!doctype html><html><head><title>fs-ready</title></head><body style="margin:0;font:24px -apple-system">
        <button id="go" style="position:absolute;left:0;top:0;width:400px;height:300px">fullscreen</button><script>
        document.getElementById('go').onclick = function () {
          document.documentElement.requestFullscreen().then(function () { document.title = 'fs-on'; },
                                                          function () { document.title = 'fs-denied'; });
        };
        document.addEventListener('fullscreenchange', function () {
          if (!document.fullscreenElement) document.title = 'fs-off';
        });
        </script></body></html>
        """,
        // Tab freezing: a page that counts its own timer and says each tick in its title, so the
        // self-test hears a running page without asking it anything (a script of the shell's thaws
        // a frozen page). sleepState(): "<boot id>:<ticks>:<longest gap between ticks, ms>:<freeze
        // events>:<resume events>:<document.hidden>:<document.wasDiscarded>"; sleepMark() starts
        // the gap again.
        "/sleep": """
        <!doctype html><html><head><title>sleep 0</title></head><body style="margin:0;font:24px -apple-system">sleep<script>
        var boot = Math.random().toString(36).slice(2), ticks = 0, gap = 0, freezes = 0, resumes = 0, last = performance.now();
        document.addEventListener('freeze', function () { freezes++; });
        document.addEventListener('resume', function () { resumes++; });
        setInterval(function () {
          var now = performance.now();
          if (now - last > gap) gap = now - last;
          last = now; ticks++; document.title = 'sleep ' + ticks;
        }, 250);
        function sleepMark() { gap = 0; last = performance.now(); return boot; }
        function sleepState() {
          return [boot, ticks, Math.round(gap), freezes, resumes, document.hidden, !!document.wasDiscarded].join(':');
        }
        </script></body></html>
        """,
        // A button that asks to share a tab, a window or the screen with its sound (getDisplayMedia
        // needs the click's user activation). window.shareState: idle, pending, live:<surface>:<audio
        // tracks>, ended, error:<name>; window.shareFrames counts the shared picture's frames as they
        // reach the page (a track processor: it does not depend on this page drawing the video).
        // selfBrowserSurface 'include': Chromium leaves the asking tab out of the list by default, and the
        // self-test shares that tab too.
        "/share": """
        <!doctype html><html><head><title>share-ready</title></head><body style="margin:0;font:24px -apple-system">
        <button id="go" style="position:absolute;left:0;top:0;width:400px;height:300px">share</button><script>
        window.shareState = 'idle'; window.shareFrames = 0;
        function ask() {
          window.shareState = 'pending'; window.shareFrames = 0;
          navigator.mediaDevices.getDisplayMedia({video: true, audio: true, selfBrowserSurface: 'include'}).then(function (stream) {
            window.shareStream = stream;
            var track = stream.getVideoTracks()[0];
            track.addEventListener('ended', function () { window.shareState = 'ended'; });
            var video = document.createElement('video');
            video.muted = true; video.srcObject = stream;
            video.play();
            var reader = new MediaStreamTrackProcessor({track: track}).readable.getReader();
            (function next() {
              reader.read().then(function (result) {
                if (result.done) return;
                result.value.close(); window.shareFrames++; next();
              }, function () {});
            })();
            window.shareState = 'live:' + track.getSettings().displaySurface + ':' + stream.getAudioTracks().length;
          }, function (error) { window.shareState = 'error:' + error.name; });
        }
        document.getElementById('go').onclick = ask;
        </script></body></html>
        """,
        // Three printed pages; the title records beforeprint/afterprint around window.print().
        "/print": """
        <!doctype html><html><head><title>print-ready</title><style>div{height:900px;break-after:page}</style></head>
        <body style="font:24px -apple-system"><div>page one</div><div>page two</div><div>page three</div><script>
        addEventListener('beforeprint', function () { document.title = 'beforeprint'; });
        addEventListener('afterprint', function () { document.title += '+afterprint'; });
        </script></body></html>
        """,
        // A drop target covering the page that logs every dragenter and drop.
        "/drop": """
        <!doctype html><html><head><title>drop-ready</title></head><body style="margin:0;height:100vh"><script>
        window.log = [];
        ['dragenter', 'dragover'].forEach(function (t) {
          document.addEventListener(t, function (e) {
            e.preventDefault();
            if (t === 'dragenter') log.push('enter:' + Array.prototype.slice.call(e.dataTransfer.types).join(','));
          });
        });
        document.addEventListener('drop', function (e) {
          e.preventDefault();
          var d = e.dataTransfer, files = Array.prototype.slice.call(d.files);
          var entry = 'drop|text=' + d.getData('text/plain') + '|uri=' + d.getData('text/uri-list')
            + '|files=' + files.map(function (f) { return f.name + ':' + f.size; }).join(';');
          if (!files[0]) { log.push(entry + '|content='); return; }
          files[0].text().then(function (c) { log.push(entry + '|content=' + c.slice(0, 40)); });
        });
        </script></body></html>
        """,
        // Sidebar players (owner report on 2103): a plain <audio> element playing a tone
        // made in the page, 8 s long (under 5 s the engine treats a sound as one-shot) and
        // looped. It tells navigator.mediaSession nothing unless ?named=1, which names a
        // track and an artist. The tone is quiet, -54 dBFS, since the self-test runs on the
        // owner's Mac, and above the -72 dBFS the engine calls audible. Title: audio-loading,
        // then <as>-playing or <as>-err:<why>, where ?as= names the page (default audio), so
        // two tabs of it have different titles. ?post=1 also posts the title to the parent
        // frame. window.audioStop() pauses it.
        "/audio": """
        <!doctype html><html><head><title>audio-loading</title></head><body><audio id="a" loop></audio><script>
        var query = new URLSearchParams(location.search), name = query.get('as') || 'audio';
        var rate = 8000, n = rate * 8, buf = new ArrayBuffer(44 + n * 2), d = new DataView(buf);
        function str(o, s) { for (var i = 0; i < s.length; i++) d.setUint8(o + i, s.charCodeAt(i)); }
        str(0, 'RIFF'); d.setUint32(4, 36 + n * 2, true); str(8, 'WAVEfmt '); d.setUint32(16, 16, true);
        d.setUint16(20, 1, true); d.setUint16(22, 1, true); d.setUint32(24, rate, true); d.setUint32(28, rate * 2, true);
        d.setUint16(32, 2, true); d.setUint16(34, 16, true); str(36, 'data'); d.setUint32(40, n * 2, true);
        for (var i = 0; i < n; i++) d.setInt16(44 + i * 2, Math.round(65 * Math.sin(2 * Math.PI * 220 * i / rate)), true);
        var a = document.getElementById('a');
        a.src = URL.createObjectURL(new Blob([buf], { type: 'audio/wav' }));
        if (query.get('named') === '1') {
          navigator.mediaSession.metadata = new MediaMetadata({ title: 'Fixture track', artist: 'Fixture artist' });
        }
        window.audioStop = function () { a.pause(); };
        function report(state) {
          document.title = name + '-' + state;
          if (query.get('post') === '1') parent.postMessage(document.title, '*');
        }
        a.play().then(function () { report('playing'); }, function (e) { report('err:' + e.name); });
        </script></body></html>
        """,
        // Sidebar players: /audio in a frame of another origin (localhost, where this page
        // is 127.0.0.1), as a shop's embedded player is. Title: frame-loading, then
        // frame-<the frame's own title>, which the frame posts.
        "/audio-frame": """
        <!doctype html><html><head><title>frame-loading</title></head><body><script>
        window.addEventListener('message', function (e) {
          if (typeof e.data === 'string' && e.data.indexOf('audio-') === 0) document.title = 'frame-' + e.data;
        });
        var f = document.createElement('iframe');
        f.allow = 'autoplay';
        f.src = location.protocol + '//localhost:' + location.port + '/audio?post=1';
        document.body.appendChild(f);
        </script></body></html>
        """,
        // Sidebar players: sound from Web Audio alone, with no media element. Chromium 159
        // makes it a media session all the same. As quiet as /audio. Title: webaudio-loading,
        // then webaudio-playing or webaudio-err:<why>. window.audioStop() ends the sound.
        "/audio-web": """
        <!doctype html><html><head><title>webaudio-loading</title></head><body><script>
        var ac = new AudioContext(), osc = ac.createOscillator(), gain = ac.createGain();
        osc.frequency.value = 220; gain.gain.value = 0.002;
        osc.connect(gain); gain.connect(ac.destination); osc.start();
        window.audioStop = function () { gain.gain.value = 0; };
        ac.resume().then(function () {
          document.title = ac.state === 'running' ? 'webaudio-playing' : 'webaudio-err:' + ac.state;
        }, function (e) { document.title = 'webaudio-err:' + e.name; });
        </script></body></html>
        """,
        // A playing video with an audio track. A MediaRecorder WebM of a canvas and a
        // silent oscillator is a normal player (Chromium offers browser-initiated PiP
        // for it, never for a MediaStream). Autoplay is allowed by a self-test switch.
        "/pip": """
        <!doctype html><html><head><title>pip-loading</title></head><body style="margin:0">
        <video id="v" playsinline style="width:400px;height:300px"></video><script>
        var v = document.getElementById('v');
        var c = document.createElement('canvas'); c.width = 320; c.height = 180;
        var g = c.getContext('2d'), n = 0;
        setInterval(function () { g.fillStyle = 'hsl(' + (n++ * 10 % 360) + ',80%,50%)'; g.fillRect(0, 0, 320, 180); }, 50);
        var stream = c.captureStream(20), ac = new AudioContext(), osc = ac.createOscillator();
        var dest = ac.createMediaStreamDestination(), gain = ac.createGain();
        gain.gain.value = 0; osc.connect(gain); gain.connect(dest); osc.start();
        stream.addTrack(dest.stream.getAudioTracks()[0]);
        var parts = [], rec = new MediaRecorder(stream, { mimeType: 'video/webm;codecs=vp8,opus' });
        rec.ondataavailable = function (e) { parts.push(e.data); };
        rec.onstop = function () {
          v.loop = true;
          v.src = URL.createObjectURL(new Blob(parts, { type: 'video/webm' }));
          v.play().then(function () { document.title = 'pip-playing'; }, function (e) { document.title = 'pip-err:' + e.name; });
        };
        // Frames presented to the video's compositor (PiP surface included), for wave 32.
        window.rvfc = 0;
        if (v.requestVideoFrameCallback) {
          var counted = function () { window.rvfc++; v.requestVideoFrameCallback(counted); };
          v.requestVideoFrameCallback(counted);
        }
        v.addEventListener('enterpictureinpicture', function () { document.title = 'pip-in'; });
        v.addEventListener('leavepictureinpicture', function () { document.title = 'pip-out'; });
        rec.start(); setTimeout(function () { rec.stop(); }, 2500);
        </script></body></html>
        """,
        // The /pip player the way YouTube plays in ReArc: VP9 at 1280x720 through
        // Media Source Extensions, which VideoToolbox decodes in hardware on
        // Apple silicon (written when no engine had H.264, so YouTube sent VP9
        // or AV1; release engines have it since media/001, which /codecs
        // covers). /pip's 320x180 VP8 blob is always decoded in software.
        // `window.hw` is MediaCapabilities' powerEfficient for it.
        "/pip-mse": """
        <!doctype html><html><head><title>pip-loading</title></head><body style="margin:0">
        <video id="v" playsinline style="width:640px;height:360px"></video><script>
        var v = document.getElementById('v'), W = 1280, H = 720;
        var c = document.createElement('canvas'); c.width = W; c.height = H;
        var g = c.getContext('2d'), n = 0;
        setInterval(function () {
          g.fillStyle = 'hsl(' + (n * 10 % 360) + ',80%,50%)'; g.fillRect(0, 0, W, H);
          g.fillStyle = '#fff'; g.fillRect((n * 23) % W, 0, 80, H); n++;
        }, 50);
        var type = 'video/webm; codecs="vp9,opus"';
        window.hw = 'unknown';
        if (navigator.mediaCapabilities) {
          navigator.mediaCapabilities.decodingInfo({ type: 'media-source', video: { contentType: 'video/webm; codecs="vp09.00.31.08"',
            width: W, height: H, bitrate: 4000000, framerate: 20 } })
            .then(function (r) { window.hw = r.supported ? (r.powerEfficient ? 'hardware' : 'software') : 'unsupported'; });
        }
        var stream = c.captureStream(20), ac = new AudioContext(), osc = ac.createOscillator();
        var dest = ac.createMediaStreamDestination(), gain = ac.createGain();
        gain.gain.value = 0; osc.connect(gain); gain.connect(dest); osc.start();
        stream.addTrack(dest.stream.getAudioTracks()[0]);
        var parts = [], rec = new MediaRecorder(stream, { mimeType: 'video/webm;codecs=vp9,opus', videoBitsPerSecond: 4000000 });
        rec.ondataavailable = function (e) { parts.push(e.data); };
        rec.onstop = function () {
          if (!window.MediaSource || !MediaSource.isTypeSupported(type)) { document.title = 'pip-err:no-mse-vp9'; return; }
          var ms = new MediaSource();
          ms.addEventListener('sourceopen', function () {
            var sb = ms.addSourceBuffer(type);
            sb.addEventListener('updateend', function () {
              if (ms.readyState === 'open') ms.endOfStream();
              v.loop = true;
              v.play().then(function () { document.title = 'pip-playing'; }, function (e) { document.title = 'pip-err:' + e.name; });
            }, { once: true });
            new Blob(parts, { type: 'video/webm' }).arrayBuffer().then(function (b) { sb.appendBuffer(b); });
          }, { once: true });
          v.src = URL.createObjectURL(ms);
        };
        window.rvfc = 0;
        if (v.requestVideoFrameCallback) {
          var counted = function () { window.rvfc++; v.requestVideoFrameCallback(counted); };
          v.requestVideoFrameCallback(counted);
        }
        v.addEventListener('enterpictureinpicture', function () { document.title = 'pip-in'; });
        v.addEventListener('leavepictureinpicture', function () { document.title = 'pip-out'; });
        rec.start(); setTimeout(function () { rec.stop(); }, 3000);
        </script></body></html>
        """,
        // Prerendering (security AA-01): a speculation rule prerenders
        // /prerender-to, and #go navigates there. The target's title says
        // whether it was shown by activating that prerender.
        "/prerender-from": """
        <!doctype html><html><head><title>prerender-from</title>
        <script type="speculationrules">{"prerender":[{"source":"list","urls":["/prerender-to"]}]}</script>
        </head><body><a id="go" href="/prerender-to">next</a></body></html>
        """,
        "/prerender-to": """
        <!doctype html><html><head><title>prerender-loading</title><script>
        if (document.prerendering) {
          document.addEventListener('prerenderingchange', function () { document.title = 'prerender-activated'; }, { once: true });
        } else {
          document.title = 'prerender-loaded-normally';
        }
        </script></head><body>prerender target</body></html>
        """,
        // H.264/AAC through the platform decoders (media/001): the page records
        // its own MP4 (canvas + oscillator), then plays it with src= and through
        // MediaSource, then a copy overwritten after its first 2 KB (the header). Results in
        // window.codecs; the title ends "codecs-done" or "codecs-err:<why>".
        "/codecs": """
        <!doctype html><html><head><title>codecs-loading</title></head><body style="margin:0">
        <video id="v" muted playsinline style="width:320px;height:180px"></video><script>
        var v = document.getElementById('v'), W = 320, H = 180, out = window.codecs = {};
        var c = document.createElement('canvas'); c.width = W; c.height = H;
        var g = c.getContext('2d'), n = 0;
        var tick = setInterval(function () {
          g.fillStyle = 'hsl(' + (n * 15 % 360) + ',80%,50%)'; g.fillRect(0, 0, W, H);
          g.fillStyle = '#fff'; g.fillRect((n * 11) % W, 0, 20, H); n++;
        }, 40);
        var mimes = ['video/mp4;codecs=avc1.42E01E,mp4a.40.2', 'video/mp4;codecs=avc1,mp4a.40.2', 'video/mp4;codecs=avc1'];
        var mime = window.MediaRecorder && mimes.find(function (m) { return MediaRecorder.isTypeSupported(m); });
        if (!mime) { document.title = 'codecs-err:no-mp4-recorder'; }
        else {
          out.mime = mime;
          var stream = c.captureStream(25), ac = new AudioContext(), osc = ac.createOscillator();
          var dest = ac.createMediaStreamDestination(), gain = ac.createGain();
          gain.gain.value = 0; osc.connect(gain); gain.connect(dest); osc.start();
          stream.addTrack(dest.stream.getAudioTracks()[0]);
          var parts = [], rec = new MediaRecorder(stream, { mimeType: mime, videoBitsPerSecond: 800000 });
          rec.ondataavailable = function (e) { parts.push(e.data); };
          rec.onstop = function () { clearInterval(tick); new Blob(parts, { type: 'video/mp4' }).arrayBuffer().then(run); };
          rec.start(250); setTimeout(function () { rec.stop(); }, 2000);
        }
        // Resolves 'ok' once 5 frames are presented (and audio decoded when the clip has it).
        function play(src, audio) {
          return new Promise(function (done) {
            var frames = 0, settled = false;
            function finish(r) { if (!settled) { settled = true; v.pause(); done(r); } }
            v.onerror = function () { finish('error:' + (v.error ? v.error.code : '?')); };
            var count = function () {
              frames++;
              var heard = !audio || (v.webkitAudioDecodedByteCount || 0) > 0;
              if (frames >= 5 && heard) finish('ok'); else v.requestVideoFrameCallback(count);
            };
            v.requestVideoFrameCallback(count);
            setTimeout(function () { finish('timeout:frames=' + frames + ',audio=' + (v.webkitAudioDecodedByteCount || 0)); }, 6000);
            v.src = src;
            v.play().catch(function (e) { finish('play:' + e.name); });
          });
        }
        function mse(bytes, type) {
          if (!MediaSource.isTypeSupported(type)) return Promise.resolve('unsupported:' + type);
          var ms = new MediaSource(), url = URL.createObjectURL(ms);
          ms.addEventListener('sourceopen', function () {
            var sb = ms.addSourceBuffer(type);
            sb.addEventListener('updateend', function () { if (ms.readyState === 'open') ms.endOfStream(); }, { once: true });
            sb.appendBuffer(bytes);
          }, { once: true });
          return play(url, out.audio);
        }
        function run(bytes) {
          out.bytes = bytes.byteLength;
          out.audio = mime.indexOf('mp4a') >= 0;
          play(URL.createObjectURL(new Blob([bytes], { type: 'video/mp4' })), out.audio).then(function (r) {
            out.src = r;
            return mse(bytes, out.audio ? 'video/mp4; codecs="avc1.42E01E,mp4a.40.2"' : 'video/mp4; codecs="avc1.42E01E"');
          }).then(function (r) {
            out.mse = r;
            var bad = new Uint8Array(bytes.slice(0));
            for (var i = Math.min(2048, bad.length >> 2); i < bad.length; i += 7) bad[i] = 0xFF;
            return play(URL.createObjectURL(new Blob([bad], { type: 'video/mp4' })), false);
          }).then(function (r) {
            out.damaged = r;
            document.title = 'codecs-done';
          });
        }
        </script></body></html>
        """,
        // Four case-insensitive "needle"s, two of them lowercase.
        "/find": """
        <!doctype html><html><head><title>find</title></head><body style="font:24px -apple-system">
        <p>needle in a haystack</p><p>Needle</p><p>NEEDLE</p><p>another needle</p></body></html>
        """,
        // JavaScript dialogs, run from a timer so the evaluation that starts one returns first.
        "/dialogs": """
        <!doctype html><html><head><title>dialogs</title><script>
        function run(kind) {
          setTimeout(function () {
            var r;
            if (kind === 'alert') { alert('hello from ReArc'); r = 'done'; }
            else if (kind === 'confirm') { r = confirm('Proceed?'); }
            else { r = prompt('Name?', 'default name'); }
            document.title = kind + ':' + r;
          }, 0);
          return true;
        }
        </script></head><body style="margin:0;font:28px -apple-system">
        <a id="link" href="/a" style="display:block;padding:40px">context menu link</a>
        <p id="plain" style="padding:40px;height:300px">plain page text</p></body></html>
        """,
        // tenor's page (2026-11-13): a GIF from another origin inside a link to another site.
        // localhost is another origin than 127.0.0.1; if it does not load, the same origin's copy does.
        "/linked-image": """
        <!doctype html><html><head><title>linked-image</title></head><body style="margin:0">
        <a id="linked" href="/a" style="display:block;padding:40px"><img id="gif" width="200" height="200" alt="gif"></a>
        <script>
        var gif = document.getElementById('gif');
        gif.onerror = function () { gif.onerror = null; gif.src = '/image/tenor.gif'; };
        gif.src = location.protocol + '//localhost:' + location.port + '/image/tenor.gif';
        </script></body></html>
        """,
        // Wave 30: records every keydown; ?block=1 calls preventDefault on each (a page that takes every shortcut).
        "/keys": """
        <!doctype html><html><head><title>keys</title><script>
        window.rearcKeys = [];
        document.addEventListener('keydown', function (e) {
          window.rearcKeys.push((e.metaKey ? 'M' : '') + (e.ctrlKey ? 'C' : '') + (e.altKey ? 'A' : '') + (e.shiftKey ? 'S' : '')
            + ':' + e.key.toLowerCase());
          if (location.search.indexOf('block=1') >= 0) e.preventDefault();
        }, true);
        </script></head><body style="margin:0;height:100vh;font:28px -apple-system"><p style="padding:40px">keys page</p></body></html>
        """,
        // Wave 26: a target=_blank link for ⌥⌘-click to Little Arc.
        "/links": """
        <!doctype html><html><head><title>links</title></head><body style="margin:0;font:28px -apple-system">
        <a id="blank" target="_blank" href="/a" style="display:block;padding:40px">new window link</a>
        <a id="plain" href="/a" style="display:block;padding:40px">ordinary link</a></body></html>
        """,
        "/leave": """
        <!doctype html><html><head><title>leave</title><script>
        window.addEventListener('beforeunload', function (e) { e.preventDefault(); e.returnValue = ''; return ''; });
        </script></head><body style="margin:0;height:100vh;font:28px -apple-system"><p style="padding:40px">unsaved changes</p></body></html>
        """,
        // A file input covering the page, so any click opens the chooser.
        "/upload": """
        <!doctype html><html><head><title>upload</title></head><body style="margin:0">
        <input id="f" type="file" multiple accept=".txt,text/plain"
          style="position:fixed;left:0;top:0;width:100%;height:100%;opacity:0.01">
        <script>
        var f = document.getElementById('f');
        f.addEventListener('change', function () {
          var names = Array.prototype.map.call(f.files, function (x) { return x.name; }).sort();
          document.title = f.webkitdirectory ? 'folder:' + names.length : 'files:' + names.join(',');
        });
        f.addEventListener('cancel', function () { document.title = 'files:cancel'; });
        function folder() { f.multiple = false; f.webkitdirectory = true; return true; }
        </script></body></html>
        """,
        "/permissions": """
        <!doctype html><html><head><title>permissions</title><script>
        function notify() {
          Notification.requestPermission().then(function (r) { document.title = 'notify:' + r; });
          return true;
        }
        function geo() {
          navigator.geolocation.getCurrentPosition(
            function () { document.title = 'geo:ok'; },
            function (e) { document.title = 'geo:' + e.code; });
          return true;
        }
        </script></head><body style="font:28px -apple-system">permissions</body></html>
        """,
        "/login": """
        <!doctype html><html><head><title>login</title></head><body style="margin:0;font:24px -apple-system">
        <form action="/login-done" method="get" style="padding:40px">
        <input id="user" name="user" autocomplete="username" style="font-size:24px;width:400px"><br><br>
        <input id="pass" name="pass" type="password" autocomplete="current-password" style="font-size:24px;width:400px"><br><br>
        <button id="go" type="submit" style="font-size:24px">Sign in</button></form></body></html>
        """,
        // Wave 27: a datalist field (suggestions without saved data) and an address form.
        "/autofill": """
        <!doctype html><html><head><title>autofill</title></head><body style="margin:0;font:20px -apple-system">
        <div style="padding:30px"><input id="dl" list="opts" autocomplete="off" style="font-size:20px;width:320px">
        <datalist id="opts"><option value="rearc-option-one"><option value="rearc-option-two"></datalist></div>
        <form action="/autofill-done" method="get" style="padding:30px">
        <input id="name" name="name" autocomplete="name" style="font-size:20px;width:320px"><br>
        <input id="street" name="street" autocomplete="address-line1" style="font-size:20px;width:320px"><br>
        <input id="city" name="city" autocomplete="address-level2" style="font-size:20px;width:320px"><br>
        <input id="state" name="state" autocomplete="address-level1" style="font-size:20px;width:320px"><br>
        <input id="zip" name="zip" autocomplete="postal-code" style="font-size:20px;width:320px"><br>
        <button id="save" type="submit" style="font-size:20px">Save</button></form></body></html>
        """,
        "/autofill-done": """
        <!doctype html><html><head><title>autofill-done</title></head><body>saved</body></html>
        """,
        "/login-done": """
        <!doctype html><html><head><title>signed-in</title></head><body>signed in</body></html>
        """,
        // Held back (see `respond`) so a load is still in flight when the test stops it.
        "/slow": """
        <!doctype html><html><head><title>slow-loaded</title></head><body>slow</body></html>
        """,
        // Draws at once and keeps loading: its picture is the held-back /slow (the Peek's cover).
        "/peek-paint": """
        <!doctype html><html><head><title>peek-paint</title></head>
        <body><h1>painted</h1><img src="/slow" width="1" height="1" alt=""></body></html>
        """,
        // Built-in blocking: asks a tracker's and an ad server's host for a script each.
        SelfTestBlockingFixture.pagePath: SelfTestBlockingFixture.pageHTML,
        // The blocked list: asks names that are not one site, or more sites than a list holds, for blocked paths.
        SelfTestBlockingFixture.listPagePath: SelfTestBlockingFixture.listPageHTML,
        // A frame on a blocked host that asks its own host: what Allow must cover.
        SelfTestBlockingFixture.framePagePath: SelfTestBlockingFixture.framePageHTML,
        SelfTestBlockingFixture.frameInnerPath: SelfTestBlockingFixture.frameInnerHTML,
    ]

    // MARK: The blocking fixture's two scripts

    /// How often each of the blocking fixture's scripts was asked for, by
    /// the page load (`run`) that asked. Written on the fixture queue.
    private static let blockingLock = NSLock()
    nonisolated(unsafe) private static var blockingFetchCounts: [Int: (tracker: Int, ad: Int)] = [:]

    /// What the server was asked for in page load `run`. A request the
    /// engine blocked never arrives, so 0 is "not fetched" on the server's word.
    static func blockingFetches(run: Int) -> (tracker: Int, ad: Int) {
        blockingLock.withLock { blockingFetchCounts[run] ?? (0, 0) }
    }

    /// The script for a request to one of the two paths, counted; the
    /// blocked list page's pixel or tag, should the engine let one through;
    /// nil for any other path.
    private static func blockingScript(_ pathAndQuery: String) -> (body: Data, type: String)? {
        let script = (Data("window.rearcBlockingFixture = (window.rearcBlockingFixture || 0) + 1;\n".utf8), "text/javascript; charset=utf-8")
        if let isTag = SelfTestBlockingFixture.listRequestIsTag(pathAndQuery) { return isTag ? script : (linkedGIF, "image/gif") }
        guard let request = SelfTestBlockingFixture.scriptRequest(pathAndQuery) else { return nil }
        blockingLock.withLock {
            var counts = blockingFetchCounts[request.run] ?? (0, 0)
            if request.isTracker { counts.tracker += 1 } else { counts.ad += 1 }
            blockingFetchCounts[request.run] = counts
        }
        return script
    }

    /// 16x16 PNG served at /favicon.png (same bytes as engine/tests/run_c_abi.py's fixture).
    static let faviconPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGMQVDImCTGMahjVMHw1AAAaNGYB4V8qqwAAAABJRU5ErkJggg=="
    )!
    /// 1x1 GIF89a served at /image/tenor.gif (the page image Save Image As saves).
    static let linkedGIF = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!
    static let slowResponseDelay: TimeInterval = 6
    static let smallDownloadSize = 64 * 1024
    /// 1 MiB, 16 KiB every 100 ms: long enough to pause, resume and cancel mid-transfer.
    static let trickleDownloadSize = 1024 * 1024
    static let trickleChunk = 16 * 1024

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            begin { continuation.resume(with: $0) }
        }
    }

    /// For a caller with no run loop to await on (the bench's early window,
    /// inside ReArcEngineRun). The listener reports on its own queue.
    func startBlocking(timeout: TimeInterval = 5) throws -> UInt16 {
        let done = DispatchSemaphore(value: 0)
        let result = LockedResult()
        begin { result.set($0); done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success, let port = result.get() else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "loopback listener not ready in \(timeout) s"])
        }
        return try port.get()
    }

    private final class LockedResult: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<UInt16, Error>?
        func set(_ result: Result<UInt16, Error>) { lock.withLock { value = result } }
        func get() -> Result<UInt16, Error>? { lock.withLock { value } }
    }

    private func begin(_ completion: @escaping (Result<UInt16, Error>) -> Void) {
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready:
                listener.stateUpdateHandler = nil
                completion(.success(listener.port?.rawValue ?? 0))
            case .failed(let error):
                listener.stateUpdateHandler = nil
                completion(.failure(error))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.serve(connection)
        }
        listener.start(queue: queue)
    }

    /// Reads until the end of the request head; preconnected sockets may idle or close without one.
    private static func serve(_ connection: NWConnection, buffered: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var request = buffered
            if let data { request.append(data) }
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if buffered.isEmpty, !request.isEmpty {
                    let prefix = request.prefix(16).map { String(format: "%02x", $0) }.joined()
                    print("[fixture] partial/non-HTTP bytes (\(request.count)): \(prefix)")
                    fflush(stdout)
                }
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    serve(connection, buffered: request)
                }
                return
            }
            let head = String(decoding: request, as: UTF8.self)
            let path = head.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) ?? "/"
            respond(connection, path: path, head: head)
        }
    }

    /// Wave 27 HTTP auth: Basic, realm "rearc-selftest", user rearc / local-secret.
    static let authCredentials = (username: "rearc", password: "local-secret")
    static let authRealm = "rearc-selftest"

    private static func authenticate(_ connection: NWConnection, path: String, head: String) {
        let expected = "Basic " + Data("\(authCredentials.username):\(authCredentials.password)".utf8).base64EncodedString()
        let sent = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("authorization:") }
            .map { $0.dropFirst("authorization:".count).trimmingCharacters(in: .whitespaces) }
        let ok = sent == expected
        print("[fixture] GET \(path) -> \(ok ? 200 : 401) (basic auth\(sent == nil ? "" : ", credentials sent"))")
        fflush(stdout)
        let body = Data((ok ? "<!doctype html><title>auth-ok</title>signed in" : "<!doctype html><title>auth-denied</title>denied").utf8)
        let head = "HTTP/1.1 \(ok ? "200 OK" : "401 Unauthorized")\r\n"
            + (ok ? "" : "WWW-Authenticate: Basic realm=\"\(authRealm)\"\r\n")
            + "Content-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func respond(_ connection: NWConnection, path: String, head: String) {
        if path.hasPrefix("/auth/") {
            return authenticate(connection, path: path, head: head)
        }
        if path.hasPrefix("/download/") {
            return download(connection, name: String(path.dropFirst("/download/".count)))
        }
        let isIcon = path.hasPrefix("/favicon")
        // Form submissions carry a query; pages are keyed by path.
        let route = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        if route == "/suggest" {
            return suggest(connection, path: path)
        }
        // A load that redirects and ends with no page (the self-test's PendingLoadTracker step).
        if route == "/redirect/no-content" { return plain(connection, path: path, status: "302 Found", headers: "Location: /no-content\r\n") }
        if route == "/redirect/download" {
            return plain(connection, path: path, status: "302 Found", headers: "Location: /download/rearc-redirected.bin\r\n")
        }
        if route == "/no-content" { return plain(connection, path: path, status: "204 No Content", headers: "") }
        // The site data step: an answer the HTTP cache keeps, numbered by request.
        if route == siteDataCachedPath { return cachedSerial(connection, path: path) }
        let extra = route == "/image/tenor.gif" ? (body: linkedGIF, type: "image/gif") : blockingScript(path) ?? SelfTestReaderFixture.response(forPathAndQuery: path)
            ?? SelfTestClosedTabFixture.response(forPath: route) ?? SelfTestTabUnloadFixture.response(forPath: route)
            ?? settings.routes(route)
        let body = isIcon || extra != nil ? nil : pages[route]
        let found = isIcon || body != nil || extra != nil
        log("[fixture] GET \(path) -> \(found ? 200 : 404)")
        let payload = extra?.body ?? (isIcon ? faviconPNG : Data((body ?? "not found").utf8))
        let type = extra?.type ?? (isIcon ? "image/png" : "text/html; charset=utf-8")
        let head = "HTTP/1.1 \(found ? "200 OK" : "404 Not Found")\r\n"
            + "Content-Type: \(type)\r\nContent-Length: \(payload.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        let send = {
            connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
        // "/slow" with a query too: each run of the incoming-link step asks for its own address.
        if route == "/slow" {
            DispatchQueue.global().asyncAfter(deadline: .now() + slowResponseDelay, execute: send)
        } else {
            send()
        }
    }

    /// The site data step's cacheable resource (`ChromiumSelfTest.siteDataChecks`).
    static let siteDataCachedPath = "/site-data/cached"
    private static let siteDataLock = NSLock()
    private static var siteDataSerial = 0

    /// A body that says which request this was, with a lifetime: a page that reads the same
    /// number twice read the HTTP cache the second time, and a new number means the entry was gone.
    private static func cachedSerial(_ connection: NWConnection, path: String) {
        let serial = siteDataLock.withLock { () -> Int in
            siteDataSerial += 1
            return siteDataSerial
        }
        log("[fixture] GET \(path) -> 200 (cacheable, serial \(serial))")
        let body = Data("serial-\(serial)".utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: public, max-age=3600\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// A response with no body: a redirect or a 204.
    private static func plain(_ connection: NWConnection, path: String, status: String, headers: String) {
        log("[fixture] GET \(path) -> \(status)")
        let head = "HTTP/1.1 \(status)\r\n\(headers)Content-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    /// OpenSearch suggestions for the self-test's loopback search provider.
    private static func suggest(_ connection: NWConnection, path: String) {
        // Form encoding: '+' is a space. Chromium drops a response whose echoed query differs.
        let raw = URLComponents(string: path)?.percentEncodedQueryItems?.first { $0.name == "q" }?.value ?? ""
        let terms = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
        suggestLock.withLock { recordedSuggestQueries.append(terms) }
        let body = (try? JSONSerialization.data(withJSONObject: [terms, ["\(terms) suggestion one", "\(terms) suggestion two"]])) ?? Data()
        log("[fixture] GET \(path) -> 200 (suggest)")
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        let send = { connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() }) }
        let delay = settings.suggestDelay
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: send) } else { send() }
    }

    /// Terms the suggest endpoint was asked for (written on the fixture queue).
    private static let suggestLock = NSLock()
    private static var recordedSuggestQueries: [String] = []
    static var suggestQueries: [String] { suggestLock.withLock { recordedSuggestQueries } }

    /// Attachments: `rearc-small.bin` in one write, `rearc-trickle.bin` in timed chunks.
    private static func download(_ connection: NWConnection, name: String) {
        let trickle = name.contains("trickle")
        // Inert bytes that the self-test's manual hash blocklist marks dangerous.
        let danger = name.contains("danger")
        let size = trickle ? trickleDownloadSize : danger ? ChromiumLaunchArguments.selfTestDangerousDownloadSize : smallDownloadSize
        print("[fixture] GET /download/\(name) -> 200 (\(size) bytes\(trickle ? ", trickled" : ""))")
        fflush(stdout)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\n"
            + "Content-Disposition: attachment; filename=\"\(name)\"\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        guard trickle else {
            connection.send(content: Data(head.utf8) + Data(repeating: danger ? 0x61 : 0x52, count: size), completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        func sendChunk(_ offset: Int) {
            guard offset < size else { return connection.cancel() }
            let count = min(trickleChunk, size - offset)
            connection.send(content: Data(repeating: 0x54, count: count), completion: .contentProcessed { error in
                // A cancelled download closes the socket; stop sending then.
                guard error == nil else { return connection.cancel() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { sendChunk(offset + count) }
            })
        }
        sendChunk(0)
    }
}
#endif
