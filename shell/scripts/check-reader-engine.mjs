// The reader view's page scripts in a real Chromium, with nothing on screen
// (docs/FEATURE-SPECS/READER-VIEW.md §10). Run through check-reader-engine.sh.
//
// It serves the reader fixture's pages on 127.0.0.1, starts a QA copy of the
// engine out dir's Chromium through the shared launcher (engine_probe.py exec:
// mock keychain, basic password store, scratch profile and home, the shipped
// feature lists) headless on a profile that can reach loopback only,
// and, over the DevTools protocol, does what the engine bridge does for
// ReArcTabEvaluateScript with world 0: evaluates the script in an isolated
// world of the page. It checks the answers, that the page's own world and
// document are untouched, and writes the raw answers for the Swift side to
// sanitise (ReaderEngineAnswerTests). On the lazy articles it does the
// reader's lazy pictures step as ReaderCenter does and checks, by the server's
// request log and the page's own MutationObserver, what was asked for, by
// whom, and what the page could see of it. On the photo pages (modelled on
// three sites whose lead photos Readability leaves out) it checks that the
// photos are put back, that a label for screen readers alone is not, that the
// page saw nothing change, and that the lazy step asks for a put-back photo's
// picture.
//
// usage: node check-reader-engine.mjs --engine-probe <engine_probe.py> --app <QA copy> --fixtures <dir>
//        --profile <dir> --out <dir>

import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { readFileSync, writeFileSync, existsSync, mkdirSync } from "node:fs";
import { join } from "node:path";

const args = Object.fromEntries(process.argv.slice(2).reduce((pairs, value, index, all) => {
  if (value.startsWith("--")) pairs.push([value.slice(2), all[index + 1]]);
  return pairs;
}, []));
for (const name of ["engine-probe", "app", "fixtures", "profile", "out"]) {
  if (!args[name]) { console.error(`missing --${name}`); process.exit(2); }
}
const fixture = (name) => readFileSync(join(args.fixtures, name));
const pages = { "/reader/article": "article.html", "/reader/plain": "plain.html", "/reader/hostile": "hostile.html",
                "/reader/picture-article": "picture-article.html", "/reader/lazy-many": "lazy-many.html" };
const facts = JSON.parse(fixture("lazy.json").toString("utf8"));
// Every request under /reader/lazy/, with the headers that say who asked.
const lazyRequests = [];
const lazyCount = (path) => lazyRequests.filter((r) => r.path === path).length;
const pictureRequests = {};
const photoRequests = {};
const beacons = {};
let failures = 0;
function check(ok, what) {
  // A check's text can quote what a page answered: one line each, no control characters.
  const line = String(what).replace(/[\u0000-\u001f\u007f\u2028\u2029]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`);
  console.log(`${ok ? "PASS" : "FAIL"} ${line}`);
  if (!ok) failures += 1;
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const server = createServer((request, response) => {
  const url = new URL(request.url, "http://127.0.0.1");
  if (url.pathname === "/reader/beacon") {
    const id = url.searchParams.get("id") ?? "unnamed";
    beacons[id] = (beacons[id] ?? 0) + 1;
    response.writeHead(200, { "Content-Type": "image/gif", "Cache-Control": "no-store" });
    return response.end(Buffer.from("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7", "base64"));
  }
  if (url.pathname.startsWith("/reader/lazy/")) {
    lazyRequests.push({ path: url.pathname, host: request.headers.host, referer: request.headers.referer, cookie: request.headers.cookie });
    if (url.pathname.endsWith(".png")) {
      response.writeHead(200, { "Content-Type": "image/png", "Cache-Control": "no-store" });
      return response.end(fixture("picture.png"));
    }
    response.writeHead(200, { "Content-Type": url.pathname.endsWith("/frame") ? "text/html" : "application/octet-stream", "Cache-Control": "no-store" });
    return response.end(url.pathname.endsWith("/frame") ? "<!doctype html><title>frame</title><p>A frame.</p>" : "");
  }
  if (url.pathname === "/reader/lazy-article") {
    // The page gives its visitor a cookie: a request that carries it came from the tab.
    response.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "Set-Cookie": "reader_tab=1; Path=/" });
    return response.end(fixture("lazy-article.html").toString("utf8").replaceAll(facts.otherHostPlaceholder, `localhost:${server.address().port}`));
  }
  // The <picture> article's images, counted: the check below says which were asked for.
  const pictureArticleImage = url.pathname.startsWith("/reader/picture-") && url.pathname.endsWith(".png");
  if (pictureArticleImage) pictureRequests[url.pathname] = (pictureRequests[url.pathname] ?? 0) + 1;
  if (url.pathname === "/reader/picture.png" || pictureArticleImage) {
    response.writeHead(200, { "Content-Type": "image/png", "Cache-Control": "no-store" });
    return response.end(fixture("picture.png"));
  }
  if (pages[url.pathname]) {
    response.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
    return response.end(fixture(pages[url.pathname]));
  }
  // The photo pages and their pictures (ReaderPhotoFixture), written under photos/ at their own paths.
  if (/^\/reader\/photos?\/[A-Za-z0-9-]+(\.png)?$/.test(url.pathname) && existsSync(join(args.fixtures, "photos", url.pathname))) {
    if (url.pathname.endsWith(".png")) photoRequests[url.pathname] = (photoRequests[url.pathname] ?? 0) + 1;
    response.writeHead(200, { "Content-Type": url.pathname.endsWith(".png") ? "image/png" : "text/html; charset=utf-8", "Cache-Control": "no-store" });
    return response.end(fixture(join("photos", url.pathname)));
  }
  response.writeHead(404, { "Content-Type": "text/plain" });
  response.end("not found");
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const base = `http://127.0.0.1:${server.address().port}`;

mkdirSync(args.profile, { recursive: true });
mkdirSync(args.out, { recursive: true });
// The launcher refuses an app that is not a QA copy and becomes the engine (exec), so `browser` is the engine.
const browser = spawn("python3", ["-I", args["engine-probe"], "exec", "--app", args.app, "--profile", args.profile, "--",
  "--headless=new", "--no-first-run", "--no-default-browser-check",
  "--remote-debugging-port=0", "--remote-allow-origins=*", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost",
  // The photo pages are judged as laid out (a photo is large on the page): a window's size, as a tab has.
  "--window-size=1280,900",
  "--disable-background-networking", "--disable-component-update", "--disable-sync",
  // Security DM-01 (TopChromeWebUISharedRenderer off, else tab/105 stops a 159 engine on a CHECK) comes
  // with the shipped off list the launcher passes (ChromiumLaunchArguments.disabledEngineFeatureNames).
  "about:blank",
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
  const waiters = [];
  socket.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      const { resolve, reject } = pending.get(message.id);
      pending.delete(message.id);
      return message.error ? reject(new Error(JSON.stringify(message.error))) : resolve(message.result);
    }
    for (const waiter of [...waiters]) {
      if (waiter.method === message.method) { waiters.splice(waiters.indexOf(waiter), 1); waiter.resolve(message.params); }
    }
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    const id = nextID++;
    pending.set(id, { resolve, reject });
    socket.send(JSON.stringify({ id, method, params }));
  });
  const event = (method) => new Promise((resolve) => waiters.push({ method, resolve }));
  await send("Page.enable");
  await send("Runtime.enable");

  async function load(path) {
    const loaded = event("Page.loadEventFired");
    await send("Page.navigate", { url: base + path });
    await loaded;
    await sleep(700);
  }
  // As the bridge does: an isolated world of the main frame, evaluated by context id.
  async function isolated(expression) {
    const tree = await send("Page.getFrameTree");
    const world = await send("Page.createIsolatedWorld", { frameId: tree.frameTree.frame.id, worldName: "rearc.boost.check.reader" });
    const result = await send("Runtime.evaluate", { expression, contextId: world.executionContextId, returnByValue: true, awaitPromise: true });
    if (result.exceptionDetails) throw new Error("the script threw: " + JSON.stringify(result.exceptionDetails).slice(0, 600));
    return result.result.value;
  }
  async function page(expression) {
    const result = await send("Runtime.evaluate", { expression, returnByValue: true });
    return result.result.value;
  }
  const detection = fixture("detection.js").toString("utf8");
  const extraction = fixture("extraction.js").toString("utf8");
  const names = (node, into = new Set()) => {
    if (node && typeof node === "object") { into.add((node.ns ? "foreign " : "") + node.t); (node.c ?? []).forEach((c) => names(c, into)); }
    return into;
  };

  await load("/reader/article");
  const before = await page("document.documentElement.outerHTML");
  check(JSON.parse(await isolated(detection)).article === true, "the article is judged an article");
  const articleText = await isolated(extraction);
  check(typeof articleText === "string", "the extraction script answers with text");
  const article = JSON.parse(articleText);
  check(article.ok === true && article.title === "The Keeper of Skerry Light" && article.byline === "Marit Halvorsen" && article.siteName === "The Coastal Review",
        `title, byline and site: ${article.title} / ${article.byline} / ${article.siteName}`);
  const found = names(article.content);
  check(["p", "h2", "blockquote", "ul", "li", "table", "tr", "td", "pre", "code", "figure", "img", "figcaption", "a"].every((n) => found.has(n)),
        `the article's structure came across: ${[...found].sort().join(" ")}`);
  check(Array.isArray(article.loaded) && article.loaded.includes(base + "/reader/picture.png"), `the page's loaded picture is listed: ${JSON.stringify(article.loaded)}`);
  check(await page("typeof Readability + '/' + typeof isProbablyReaderable + '/' + typeof walk + '/' + typeof module") === "undefined/undefined/undefined/undefined",
        "nothing of the scripts is in the page's own world");
  check(await page("document.documentElement.outerHTML") === before, "the page's document is unchanged");
  writeFileSync(join(args.out, "article.json"), JSON.stringify({ url: base + "/reader/article", answer: articleText }));

  await load("/reader/plain");
  check(JSON.parse(await isolated(detection)).article === false, "the page that is no article is judged not one");

  await load("/reader/hostile");
  check((beacons["body-script"] ?? 0) > 0 && (beacons["img-onerror"] ?? 0) > 0 && (beacons["body-onload"] ?? 0) > 0,
        `the hostile page's payloads are live in the page itself: ${JSON.stringify(beacons)}`);
  const settled = JSON.stringify(beacons);
  const hostileText = await isolated(extraction);
  const hostile = JSON.parse(hostileText);
  check(hostile.ok === true && JSON.stringify(hostile.content).includes("harbour-text-survives"), "the hostile article is extracted");
  await sleep(1200);
  check(JSON.stringify(beacons) === settled, "extraction made the page ask for nothing (the copy of the document loads and runs nothing)");
  writeFileSync(join(args.out, "hostile.json"), JSON.stringify({ url: base + "/reader/hostile", answer: hostileText }));
  // A <picture>: the page shows its second <source>; the first and the <img>'s own src are never loaded.
  await load("/reader/picture-article");
  const pictureText = await isolated(extraction);
  const pictured = JSON.parse(pictureText);
  const shownImages = [];
  const findImages = (node) => {
    if (node && typeof node === "object") { if (node.t === "img") shownImages.push(node); (node.c ?? []).forEach(findImages); }
  };
  findImages(pictured.content);
  check(pictured.ok === true && shownImages.length === 1 && typeof shownImages[0].cs === "string"
        && shownImages[0].cs.startsWith(base + "/reader/picture-shown.png") && pictured.loaded.includes(shownImages[0].cs),
        `the <picture>'s image carries the URL the page showed: ${JSON.stringify(shownImages)} loaded ${JSON.stringify(pictured.loaded)}`);
  check(!pictureRequests["/reader/picture-unused-source.png"] && !pictureRequests["/reader/picture-fallback.png"],
        `the page asked for no other source: ${JSON.stringify(pictureRequests)}`);
  writeFileSync(join(args.out, "picture.json"), JSON.stringify({ url: base + "/reader/picture-article", answer: pictureText }));

  // The page's own lazy pictures (security/MERGE-7e6ad206..4283bc78.md, "Pre-read"). What the
  // reader does on the person's opening, as ReaderCenter.loadLazyPictures does it: ask, then look
  // every 100 ms until the pictures have arrived, for the wait at most.
  const lazyPictures = fixture("lazy-pictures.js").toString("utf8");
  const lazyWaiting = fixture("lazy-waiting.js").toString("utf8");
  const lazyWaitingLast = fixture("lazy-waiting-last.js").toString("utf8");
  async function askForLazyPictures() {
    const started = Date.now();
    const asked = JSON.parse(await isolated(lazyPictures)).asked;
    let waiting = asked, looks = 0;
    while (waiting > 0) {
      await sleep(100);
      const last = Date.now() - started >= facts.waitMS;
      waiting = JSON.parse(await isolated(last ? lazyWaitingLast : lazyWaiting)).waiting;
      looks += 1;
      if (last) break;
    }
    return { asked, waiting, looks, ms: Date.now() - started };
  }
  const otherHost = `localhost:${server.address().port}`;
  const lazyURL = `/reader/lazy-article?other=${otherHost}`;
  const loadingAttributes = `JSON.stringify(Array.prototype.map.call(document.querySelectorAll("[loading]"), function (e) { return e.id + "=" + e.getAttribute("loading"); }))`;

  await load(lazyURL);
  await sleep(800);
  check(lazyRequests.length === 0, `the control: the page kept every lazy picture for later (asked for: ${JSON.stringify(lazyRequests.map((r) => r.path))})`);
  check(JSON.parse(await isolated(detection)).article === true && lazyRequests.length === 0 && (await page("window.lazySeen.length")) === 0,
        "asking whether the page is an article loads none of them and changes nothing a site can see");
  const lazyBeforeText = await isolated(extraction);
  check(lazyRequests.length === 0, "nor does reading the article");
  writeFileSync(join(args.out, "lazy-before.json"), JSON.stringify({ url: base + lazyURL, answer: lazyBeforeText }));
  const lazyHTML = await page("document.documentElement.outerHTML");
  const lazyLoading = await page(loadingAttributes);

  const first = await askForLazyPictures();
  check(first.asked === 4 && first.waiting === 0, `the page was asked for its 4 lazy article pictures and they arrived: ${JSON.stringify(first)}`);
  check(first.ms < facts.waitMS, `the reader did not wait the whole ${facts.waitMS} ms for them (${first.ms} ms)`);
  await sleep(600);
  const askedPaths = [...facts.asked, facts.other];
  check(askedPaths.every((path) => lazyCount(path) === 1), `each was asked for once: ${JSON.stringify(lazyRequests.map((r) => r.path))}`);
  check(facts.never.every((path) => lazyCount(path) === 0),
        `nothing else was: no picture outside the article, no data-src address, no frame, video, sound or background (${JSON.stringify(facts.never.filter((path) => lazyCount(path) > 0))})`);
  check(lazyRequests.length === askedPaths.length, `${lazyRequests.length} requests in all under /reader/lazy/`);
  check(lazyRequests.every((r) => typeof r.referer === "string" && r.referer.startsWith(base)),
        `every request is the tab's own, with the page as its referrer: ${JSON.stringify(lazyRequests.map((r) => r.referer))}`);
  check(lazyRequests.filter((r) => r.host.startsWith("127.0.0.1")).every((r) => (r.cookie ?? "").includes("reader_tab=1")),
        "and with the page's cookie");
  check(await page("document.documentElement.outerHTML") === lazyHTML && await page(loadingAttributes) === lazyLoading,
        `the page's document is as it was, every loading attribute too: ${lazyLoading}`);
  const seen = await page("JSON.stringify(window.lazySeen)");
  const expectedSeen = ["lazy-src:loading:lazy>lazy", "lazy-src:loading:eager>lazy", "lazy-srcset:loading:LAZY>LAZY", "lazy-srcset:loading:eager>LAZY",
                        "lazy-picture:loading:lazy>lazy", "lazy-picture:loading:eager>lazy", "lazy-other:loading:lazy>lazy", "lazy-other:loading:eager>lazy"];
  check(JSON.stringify(JSON.parse(seen).sort()) === JSON.stringify([...expectedSeen].sort()),
        `a site that watches its attributes sees loading change twice on each of the four, and nothing else: ${seen}`);
  check(await page(`typeof Readability + '/' + typeof ${facts.name} + '/' + typeof module`) === "undefined/undefined/undefined",
        "nothing of the scripts is in the page's own world");
  check(await isolated(`typeof globalThis.${facts.name}`) === "undefined", "the reader's world dropped its list of pictures once they had arrived");
  const again = await askForLazyPictures();
  check(again.asked === 0 && lazyRequests.length === askedPaths.length, `asked again, the page has nothing left to ask for: ${JSON.stringify(again)}`);
  writeFileSync(join(args.out, "lazy-after.json"), JSON.stringify({ url: base + lazyURL, answer: await isolated(extraction) }));

  // A blocked host stays blocked: the request is the tab's, so what blocks the tab blocks it.
  // (Here the DevTools protocol blocks the host; the shell's own blocker is the self-test's.)
  lazyRequests.length = 0;
  await send("Network.enable");
  await send("Network.setBlockedURLs", { urls: [`*localhost:${server.address().port}*`] });
  await load(lazyURL);
  await sleep(800);
  const blocked = await askForLazyPictures();
  // (Blocked here, the picture has already failed in the page, so it is not among those asked for: 3.
  // A blocker that only acts once the request starts would let it be asked for, 4, and stop it then.)
  check((blocked.asked === 3 || blocked.asked === 4) && blocked.waiting === 0 && blocked.ms < facts.waitMS,
        `with the other host blocked, the blocked picture is not waited for: ${JSON.stringify(blocked)}`);
  await sleep(600);
  check(lazyCount(facts.other) === 0 && facts.asked.every((path) => lazyCount(path) === 1),
        `the blocked host was never asked; the other three were: ${JSON.stringify(lazyRequests.map((r) => r.path))}`);
  writeFileSync(join(args.out, "lazy-blocked.json"), JSON.stringify({ url: base + lazyURL, answer: await isolated(extraction) }));
  await send("Network.setBlockedURLs", { urls: [] });
  await send("Network.disable");

  // More lazy pictures than one opening asks for.
  lazyRequests.length = 0;
  await load("/reader/lazy-many");
  await sleep(800);
  check(lazyRequests.length === 0, "the control: the page of many kept all its pictures for later");
  const many = await askForLazyPictures();
  await sleep(600);
  check(many.asked === facts.cap && many.waiting === 0, `of ${facts.manyCount} lazy pictures ${facts.cap} were asked for: ${JSON.stringify(many)}`);
  check(facts.many.slice(0, facts.cap).every((path) => lazyCount(path) === 1) && facts.many.slice(facts.cap).every((path) => lazyCount(path) === 0)
        && lazyRequests.length === facts.cap, `the first ${facts.cap}, once each, and none of the rest (${lazyRequests.length} requests)`);
  writeFileSync(join(args.out, "lazy-many.json"), JSON.stringify({ url: base + "/reader/lazy-many", answer: await isolated(extraction) }));

  // The article's photos Readability leaves out, and text for screen readers alone (ReaderScripts.reading).
  // Each page is first read by Readability alone, as the reader read it before: the control.
  const images = (node, into = []) => {
    if (node && typeof node === "object") { if (node.t === "img") into.push(node); (node.c ?? []).forEach((c) => images(c, into)); }
    return into;
  };
  const flat = (node) => typeof node === "string" ? node : node && typeof node === "object" ? (node.c ?? []).map(flat).join(" ") : "";
  const control = fixture("readability-alone.js").toString("utf8");
  const watch = `window.photoSeen = []; new MutationObserver(function (records) { records.forEach(function (r) { window.photoSeen.push(r.type + ":" + (r.attributeName || r.target.nodeName)); }); })
    .observe(document, {attributes: true, childList: true, characterData: true, subtree: true}); true`;
  async function photoPage(name, lead) {
    await load(`/reader/photos/${name}`);
    for (let i = 0; lead && i < 50 && !(await page(`Array.prototype.some.call(document.images, function (i) { return i.complete && i.naturalWidth > 1 && i.currentSrc.indexOf(${JSON.stringify(lead)}) >= 0; })`)); i++) await sleep(100);
    const alone = JSON.parse(await isolated(control));
    const html = await page("document.documentElement.outerHTML");
    await page(watch);
    const asked = JSON.stringify(photoRequests);
    const text = await isolated(extraction);
    const read = JSON.parse(text);
    check(read.ok === true, `${name}: the article is extracted`);
    check(await page("document.documentElement.outerHTML") === html && await page("JSON.stringify(window.photoSeen)") === "[]" && JSON.stringify(photoRequests) === asked,
          `${name}: the page's document is unchanged, its observer saw nothing, and nothing was asked for`);
    writeFileSync(join(args.out, `photo-${name}.json`), JSON.stringify({ url: `${base}/reader/photos/${name}`, answer: text }));
    return { alone, read, shown: images(read.content).filter((i) => read.loaded.includes(i.cs)).map((i) => new URL(i.cs).pathname) };
  }
  const lead = await photoPage("lead-beside", "/reader/photo/lead-");
  check(!lead.alone.pictures.some((p) => p.includes("/reader/photo/lead-")), `lead-beside: Readability alone leaves the lead photo out (the control): ${JSON.stringify(lead.alone.pictures)}`);
  check(lead.shown.length === 2 && lead.shown[0].startsWith("/reader/photo/lead-") && lead.shown[1].startsWith("/reader/photo/stream-"),
        `lead-beside: the lead photo is put back, first: ${JSON.stringify(lead.shown)}`);
  const wide = await photoPage("wide-figures", "/reader/photo/inset-");
  check(!wide.alone.pictures.some((p) => p.includes("/reader/photo/wide-")) && wide.alone.text.includes("Press enter or click"),
        `wide-figures: Readability alone leaves the wide photos out and keeps the zoom control's label (the control): ${JSON.stringify(wide.alone.pictures)}`);
  check(JSON.stringify(wide.shown.filter((p) => !p.includes("avatar")).map((p) => p.split("/").pop().split("-").slice(0, 2).join("-")))
        === JSON.stringify(["wide-first", "wide-second", "inset-700x880.png"]), `wide-figures: the wide photos are put back in their places: ${JSON.stringify(wide.shown)}`);
  check(images(wide.read.content).some((i) => (i.a?.src ?? "").includes("/reader/photo/wide-lazy-") && !i.cs) && !photoRequests["/reader/photo/wide-lazy-1000x760.png"],
        "wide-figures: the photo the page had not loaded is in the article without a shown address, and was not asked for");
  check(!flat(wide.read.content).includes("Press enter") && !flat(wide.read.content).includes("full size"), "wide-figures: the zoom control's label for screen readers is not in the article");
  // The person's opening: the put-back photo's lazy picture is asked for with the article's, by the tab.
  const wideLazy = await askForLazyPictures();
  await sleep(400);
  check(wideLazy.asked === 1 && wideLazy.waiting === 0 && photoRequests["/reader/photo/wide-lazy-1000x760.png"] === 1,
        `wide-figures: the lazy step asks for the put-back photo's picture, once: ${JSON.stringify(wideLazy)}`);
  const wideAfter = await isolated(extraction);
  check(images(JSON.parse(wideAfter).content).some((i) => (i.cs ?? "").includes("/reader/photo/wide-lazy-")), "wide-figures: it is then one the page showed");
  writeFileSync(join(args.out, "photo-wide-figures-after.json"), JSON.stringify({ url: `${base}/reader/photos/wide-figures`, answer: wideAfter }));
  const banner = await photoPage("banner-class", "/reader/photo/cover-1280");
  check(!banner.alone.pictures.some((p) => p.includes("/reader/photo/cover-")), `banner-class: Readability alone leaves the photo out (the control): ${JSON.stringify(banner.alone.pictures)}`);
  check(banner.shown.some((p) => p.startsWith("/reader/photo/cover-1280")) && !photoRequests["/reader/photo/cover-full-2048x1365.png"],
        `banner-class: the photo is put back, and the file it links to is not asked for: ${JSON.stringify(banner.shown)}`);
  const others = await photoPage("not-the-articles", "/reader/photo/not-after-");
  check(images(others.read.content).length === 0, `not-the-articles: no picture that is not the article's is put back: ${JSON.stringify(images(others.read.content).map((i) => i.a?.src))}`);
  const declared = await photoPage("declared-lead", "/reader/photo/hero-");
  check(declared.alone.pictures.length === 0 && declared.shown.length === 1 && declared.shown[0].startsWith("/reader/photo/hero-"),
        `declared-lead: the lead the page names in og:image is put back: ${JSON.stringify(declared.shown)}`);
  const labels = await photoPage("screen-reader-text", null);
  const labelText = flat(labels.read.content);
  check(["clipped-rect", "clipped-path", "one-pixel", "far-left", "far-above"].every((l) => labels.alone.text.includes(l) && !labelText.includes(l))
        && labelText.includes("seen-by-everyone") && labelText.includes("folded-away-text"),
        "screen-reader-text: every label kept for screen readers alone is left out, and text the page shows or folds away stays");
  // A magazine's feature: headings written for the outline, which the style sheet hides.
  const outline = await photoPage("outline-headings", "/reader/photo/lead-");
  const outlineText = flat(outline.read.content);
  const unseen = ["Authored by", "Article body copy", "Pushed off the page", "Hidden by the sheet", "Without a size", "In a hidden wrapper", "A role of heading"];
  check(["Authored by", "Article body copy"].every((h) => outline.alone.text.includes(h)),
        `outline-headings: Readability alone keeps the headings the page hides (the control): ${JSON.stringify(outline.alone.text.slice(0, 200))}`);
  check(unseen.every((h) => !outlineText.includes(h)), `outline-headings: no heading the page hides is in the article: ${JSON.stringify(unseen.filter((h) => outlineText.includes(h)))}`);
  check(["The last miller", "See-through until scrolled to", "Folded away with its text"].every((h) => outlineText.includes(h)),
        "outline-headings: a heading the page shows, or folds away with its text, stays");

  socket.close();
  exitCode = failures === 0 ? 0 : 1;
} catch (error) {
  console.log(`FAIL ${error.message}`);
} finally {
  browser.kill("SIGTERM");
  server.close();
}
console.log(failures === 0 && exitCode === 0 ? "check-reader-engine: all passed" : "check-reader-engine: FAILED");
process.exit(exitCode);
