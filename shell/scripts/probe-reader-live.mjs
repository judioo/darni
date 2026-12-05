// The reader on live pages, with nothing on screen: what it shows before and after it asks a
// page to load its own lazy article pictures. Run through probe-reader-live.sh.
//
// It starts a QA copy of the engine out dir's Chromium through the shared launcher (engine_probe.py
// exec: mock keychain, basic password store, scratch profile and home, the shipped feature lists)
// headless on a scratch profile, opens each page, and,
// over the DevTools protocol, does what the engine bridge does for ReArcTabEvaluateScript with
// world 0 (an isolated world of the page) and what ReaderCenter does on the person's opening:
// reads the article (before), asks for the lazy pictures and looks every 100 ms until they have
// arrived or three seconds have passed, and reads the article again (after). It also lists the
// requests the page made in that time, and in an idle stretch of the same length just before
// (the control: analytics and ad pings a page sends anyway).
//
// This visits public sites from this Mac, as any browser would, with an empty profile.
//
// usage: node probe-reader-live.mjs --engine-probe <engine_probe.py> --app <QA copy> --scripts <dir> --profile <dir> --out <dir>
//        [--count <articles per site>] <guardian|npr|hakai|https://…>...

import { spawn } from "node:child_process";
import { readFileSync, writeFileSync, existsSync, mkdirSync } from "node:fs";
import { join } from "node:path";

const argv = process.argv.slice(2), args = {}, sites = [];
for (let i = 0; i < argv.length; i++) {
  if (argv[i].startsWith("--")) args[argv[i].slice(2)] = argv[++i]; else sites.push(argv[i]);
}
for (const name of ["engine-probe", "app", "scripts", "profile", "out"]) {
  if (!args[name]) { console.error(`missing --${name}`); process.exit(2); }
}
const script = (name) => readFileSync(join(args.scripts, name), "utf8");
const extraction = script("extraction.js"), lazyPictures = script("lazy-pictures.js");
const lazyWaiting = script("lazy-waiting.js"), lazyWaitingLast = script("lazy-waiting-last.js");
const waitMS = JSON.parse(script("lazy.json")).waitMS;
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
// A site's front page and what an article's address looks like there.
const SITES = {
  guardian: { front: "https://www.theguardian.com/international",
              link: /^https:\/\/www\.theguardian\.com\/[a-z-]+(\/[a-z-]+)*\/20\d\d\/[a-z]{3}\/\d\d\/[a-z0-9-]+$/, skip: /\/(live|video|audio|gallery|crosswords|picture)\// },
  npr: { front: "https://www.npr.org/sections/news/", link: /^https:\/\/www\.npr\.org\/20\d\d\/\d\d\/\d\d\/[a-z0-9-]+\/[a-z0-9-]+$/, skip: /\/live-updates\// },
  hakai: { front: "https://hakaimagazine.com/features/", link: /^https:\/\/hakaimagazine\.com\/features\/[a-z0-9-]+\/$/, skip: /^$/ },
};

mkdirSync(args.profile, { recursive: true });
mkdirSync(args.out, { recursive: true });
// The launcher refuses an app that is not a QA copy and becomes the engine (exec), so `browser` is the engine.
const browser = spawn("python3", ["-I", args["engine-probe"], "exec", "--app", args.app, "--profile", args.profile,
  // The launcher's route guard is on by default; this probe visits public sites by design.
  "--allows-network", "live pages by design: the reader on public sites, run only with the owner's knowledge", "--",
  "--headless=new", "--no-first-run", "--no-default-browser-check",
  "--remote-debugging-port=0", "--remote-allow-origins=*", "--window-size=1280,900",
  "--disable-background-networking", "--disable-component-update", "--disable-sync", "about:blank",
], { stdio: ["ignore", "ignore", "pipe"] });
// The engine's own log is dropped; a refusal of the launcher's is shown.
browser.stderr.on("data", (chunk) => {
  for (const line of chunk.toString("utf8").split("\n")) if (line.startsWith("engine_probe:")) console.error(line);
});
let exitCode = 1;
try {
  const portFile = join(args.profile, "DevToolsActivePort");
  for (let i = 0; i < 300 && !existsSync(portFile); i++) await sleep(100);
  if (!existsSync(portFile)) throw new Error("Chromium did not open its DevTools port");
  const port = readFileSync(portFile, "utf8").split("\n")[0].trim();
  const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  console.log(`engine: ${version.Browser}`);
  let targets = [];
  for (let i = 0; i < 50 && !targets.some((t) => t.type === "page"); i++) {
    targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
    await sleep(100);
  }
  const socket = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = reject; });
  let nextID = 1;
  const pending = new Map();
  let onRequest = null;
  socket.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      const { resolve, reject } = pending.get(message.id);
      pending.delete(message.id);
      return message.error ? reject(new Error(JSON.stringify(message.error))) : resolve(message.result);
    }
    if (message.method === "Network.requestWillBeSent" && onRequest) onRequest(message.params);
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    const id = nextID++;
    pending.set(id, { resolve, reject });
    socket.send(JSON.stringify({ id, method, params }));
  });
  await send("Page.enable");
  await send("Runtime.enable");
  await send("Network.enable");
  // Sites serve a headless browser other pages; this is the same engine with its ordinary name.
  await send("Emulation.setUserAgentOverride", { userAgent: version["User-Agent"].replace("HeadlessChrome", "Chrome") });

  async function load(url, settleMS) {
    await Promise.race([send("Page.navigate", { url }), sleep(20000)]);
    for (let i = 0; i < 150; i++) {
      const state = await send("Runtime.evaluate", { expression: "document.readyState", returnByValue: true }).catch(() => null);
      if (state?.result?.value === "complete") break;
      await sleep(200);
    }
    await sleep(settleMS);
  }
  async function isolated(expression) {
    const tree = await send("Page.getFrameTree");
    const world = await send("Page.createIsolatedWorld", { frameId: tree.frameTree.frame.id, worldName: "rearc.boost.check.reader" });
    const result = await send("Runtime.evaluate", { expression, contextId: world.executionContextId, returnByValue: true, awaitPromise: true });
    if (result.exceptionDetails) throw new Error("the script threw: " + JSON.stringify(result.exceptionDetails).slice(0, 400));
    return result.result.value;
  }
  const page = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true })).result.value;
  // The page's images: how many are lazy, and how many of those have no picture yet.
  const census = `JSON.stringify((function () {
    var all = document.images, o = {images: all.length, lazy: 0, lazyWaiting: 0, scriptLoaders: 0};
    for (var i = 0; i < all.length; i++) {
      var e = all[i];
      if (e.hasAttribute("data-src") || e.hasAttribute("data-srcset") || e.hasAttribute("data-lazy-src")) o.scriptLoaders++;
      if ((e.getAttribute("loading") || "").toLowerCase() === "lazy") { o.lazy++; if (!e.complete) o.lazyWaiting++; }
    }
    return o; })())`;
  const describe = (request) => `${request.type} ${request.request.url.slice(0, 100)}`;

  const results = [];
  for (const site of sites) {
    let urls = [site];
    if (SITES[site]) {
      await load(SITES[site].front, 2500);
      const links = JSON.parse(await page(`JSON.stringify(Array.prototype.map.call(document.querySelectorAll("a[href]"), function (a) { return a.href.split("#")[0].split("?")[0]; }))`));
      urls = [...new Set(links.filter((link) => SITES[site].link.test(link) && !SITES[site].skip.test(link)))].slice(0, Number(args.count ?? 2));
    } else if (!site.startsWith("https://")) {
      throw new Error(`${site} is not a site this knows, nor an https address`);
    }
    for (const url of urls) {
      const label = `${SITES[site] ? site : "page"}-${results.length}`;
      await load(url, 4000);
      const before = JSON.parse(await page(census));
      writeFileSync(join(args.out, `${label}-before.json`), JSON.stringify({ url, answer: await isolated(extraction) }));
      // The control: the page left alone for as long as the reader may wait.
      const idle = [];
      onRequest = (request) => idle.push(describe(request));
      await sleep(waitMS);
      const during = [];
      onRequest = (request) => during.push(describe(request));
      const started = Date.now();
      const asked = JSON.parse(await isolated(lazyPictures)).asked;
      let waiting = asked, looks = 0;
      while (waiting > 0) {
        await sleep(100);
        const last = Date.now() - started >= waitMS;
        waiting = JSON.parse(await isolated(last ? lazyWaitingLast : lazyWaiting)).waiting;
        looks += 1;
        if (last) break;
      }
      const waitedMS = Date.now() - started;
      await sleep(300);
      onRequest = null;
      writeFileSync(join(args.out, `${label}-after.json`), JSON.stringify({ url, answer: await isolated(extraction) }));
      const result = {
        label, url, images: before, asked, waitedMS, leftWaiting: waiting, looks,
        requestsWhileWaiting: { pictures: during.filter((r) => r.startsWith("Image ")).length, other: during.filter((r) => !r.startsWith("Image ")) },
        requestsWhileIdle: idle,
      };
      results.push(result);
      console.log(`${label} ${url}`);
      console.log(`  page: ${before.images} images, ${before.lazy} lazy, ${before.lazyWaiting} of them not loaded; ${before.scriptLoaders} with a script loader's data-src`);
      console.log(`  asked for ${asked}; waited ${waitedMS} ms in ${looks} looks; ${waiting} had not arrived`);
      console.log(`  requests while waiting: ${result.requestsWhileWaiting.pictures} pictures, other: ${JSON.stringify(result.requestsWhileWaiting.other)}`);
      console.log(`  requests in ${waitMS} ms idle before (the control): ${JSON.stringify(idle)}`);
    }
  }
  writeFileSync(join(args.out, "results.json"), JSON.stringify(results, null, 1));
  socket.close();
  exitCode = 0;
} catch (error) {
  console.log(`FAIL ${error.message}`);
} finally {
  browser.kill("SIGTERM");
}
process.exit(exitCode);
