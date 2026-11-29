// Screenshots of the bundled world map with Flyoff's style, rendered by
// MapLibre GL JS in headless Chromium (Playwright). GL JS stands in for
// MapLibre Native: a good check of the style and data, not proof of the app.
//
// Usage: node tools/basemap/preview/render.js [output dir]
//   Default output dir: tools/basemap/preview/screenshots
//   Needs Node and the `playwright` package with Chromium (not a repo dependency).
//
// The page may only reach this script's local server and cdn.jsdelivr.net
// (for the pinned GL JS and pmtiles scripts); every other request is
// blocked and reported, so the map is shown to need no other network.
//
// Corridor mode (Milestone 4): node tools/basemap/preview/render.js --corridor [output dir]
//   Default output dir: tools/basemap/preview/screenshots/corridor
//   Draws style/corridor.json over the world map along a London-New York strip
//   (175 km each side of the great circle), with the route line the app draws,
//   and the same views without the corridor (*-world.png) to compare.
//   Corridor tiles come from OpenFreeMap (tiles.openfreemap.org), but only
//   the ones prepareCorridor() lists as downloaded: requests for others fail,
//   as offline in the app.
//   Tiles are cached in ~/.cache/flyoff/corridor-tiles, fetched at most 4 at a
//   time with a User-Agent naming Flyoff, and only for the views rendered.
//
// Theme mode (Milestone 6): node tools/basemap/preview/render.js --dark [output dir]
//   Default output dir: tools/basemap/preview/screenshots/dark
//   Renders each THEME_VIEWS view in the light and the dark ("cockpit") theme
//   (<name>-light.png, <name>-dark.png) and both side by side (compare-<name>.png),
//   with the LHR-JFK route, a flown track and the location dots. The z8 views
//   draw the downloaded corridor as in corridor mode (same tiles and cache).
//   Then measures the main labels' contrast in each screenshot (contrast.json):
//   each label's pixels (those that change when it alone is hidden) against what
//   is under them, as WCAG contrast ratios; see measureContrast().
'use strict';

const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { chromium } = require('playwright');
const corridor = require('./corridor');

const ASSETS = path.resolve(__dirname, '../../../app/src/main/assets');
const PAGE = path.join(__dirname, 'index.html');
const CORRIDOR = process.argv.includes('--corridor');
const DARK = process.argv.includes('--dark');
// --only=a,b renders just the named views (corridor mode), e.g. while changing the style.
const ONLY = process.argv.find((a) => a.startsWith('--only='))?.slice('--only='.length).split(',');
const OUT = path.resolve(process.argv.slice(2).find((a) => !a.startsWith('--'))
  || path.join(__dirname, 'screenshots', CORRIDOR ? 'corridor' : DARK ? 'dark' : ''));

const VIEWS = [
  { name: 'world-z1', lng: 0, lat: 20, zoom: 1 },
  { name: 'north-atlantic-z3', lng: -40, lat: 52, zoom: 3 },
  { name: 'europe-z4', lng: 12, lat: 50, zoom: 4 },
  { name: 'india-z5', lng: 79, lat: 22, zoom: 5 },
  // Past the data's zoom 5: overzoomed tiles and the smaller cities.
  { name: 'uk-z6', lng: -3, lat: 54, zoom: 6 },
  { name: 'uk-z8', lng: -2, lat: 53, zoom: 8 },
];

// LHR to JFK. Each view is rendered with the corridor and without it (-world).
const ROUTE = { from: [-0.4543, 51.47], to: [-73.7781, 40.6413], halfWidthMeters: 175000 };
const CORRIDOR_MINZOOM = 6;
const CORRIDOR_VIEWS = [
  { name: 'uk-z6', lng: -3.5, lat: 53.6, zoom: 6 },
  { name: 'uk-z7', lng: -1.2, lat: 51.8, zoom: 7 },
  { name: 'uk-z8', lng: -0.6, lat: 51.6, zoom: 8 },
  // The optional detailed download: zoom-9 tiles, shown at zoom 9.
  { name: 'uk-z9', lng: -0.45, lat: 51.5, zoom: 9, maxzoom: 9 },
  // The strip's north edge (about 54.3N here): past it no zoom-8 tiles, so the zoom-7 ones are drawn.
  { name: 'ireland-edge-z8', lng: -6.6, lat: 54.3, zoom: 8 },
  // Where the downloaded zoom-6 tiles (and the mask) end: 55.78N across Scotland, 61.88W across Quebec.
  { name: 'scotland-edge-z7', lng: -4.6, lat: 55.8, zoom: 7 },
  { name: 'quebec-edge-z7', lng: -62.2, lat: 50.2, zoom: 7 },
  { name: 'newfoundland-z7', lng: -56, lat: 48.7, zoom: 7 },
  { name: 'mid-atlantic-z7', lng: -30, lat: 53.4, zoom: 7 },
  // A corner of the mask in open ocean (rows of zoom-6 tiles start at 50.6W and 61.9W).
  { name: 'atlantic-edge-z6', lng: -51, lat: 53.5, zoom: 6 },
  { name: 'new-york-z8', lng: -73.6, lat: 40.9, zoom: 8 },
];
// Theme mode: light and dark side by side. corridor: true draws the downloaded corridor.
const THEME_VIEWS = [
  { name: 'world-z2', lng: -20, lat: 35, zoom: 2 },
  { name: 'western-europe-z4', lng: -8, lat: 49, zoom: 4 },
  { name: 'europe-z5', lng: 8, lat: 50, zoom: 5 },
  { name: 'london-z8', lng: -0.6, lat: 51.6, zoom: 8, corridor: true },
  // The north edge of the downloaded zoom-6 tiles (55.78N), where the mask ends: the
  // corridor's detail stops, and the land must not change colour there.
  { name: 'scotland-edge-z8', lng: -4.6, lat: 55.78, zoom: 8, corridor: true },
];
const TILEJSON = 'https://tiles.openfreemap.org/planet';
const USER_AGENT = 'Flyoff-preview/0.1 (+https://github.com/mahendrabishnoi2/flyoff)';
const TILE_CACHE = path.join(process.env.XDG_CACHE_HOME || path.join(os.homedir(), '.cache'), 'flyoff', 'corridor-tiles');
const MAX_PARALLEL = 4;

const TYPES = {
  '.html': 'text/html', '.json': 'application/json',
  '.pbf': 'application/x-protobuf', '.pmtiles': 'application/octet-stream',
};

let corridorData = null; // from prepareCorridor(), served as /corridor-data.json

// Static server for index.html and /assets/, with HTTP Range support for PMTiles.
function serve(req, res) {
  const url = new URL(req.url, 'http://localhost');
  let file;
  if (url.pathname === '/corridor-data.json' && corridorData) {
    res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(corridorData));
    return;
  }
  if (url.pathname === '/' || url.pathname === '/index.html') {
    file = PAGE;
  } else if (url.pathname.startsWith('/assets/')) {
    file = path.join(ASSETS, decodeURIComponent(url.pathname.slice('/assets/'.length)));
    if (!file.startsWith(ASSETS + path.sep)) { res.writeHead(403).end(); return; }
  }
  if (!file || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    res.writeHead(404).end();
    return;
  }
  const size = fs.statSync(file).size;
  const headers = { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Accept-Ranges': 'bytes' };
  const range = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range || '');
  if (range) {
    const start = Number(range[1]);
    const end = Math.min(range[2] ? Number(range[2]) : size - 1, size - 1);
    res.writeHead(206, { ...headers, 'Content-Range': `bytes ${start}-${end}/${size}`, 'Content-Length': end - start + 1 });
    fs.createReadStream(file, { start, end }).pipe(res);
  } else {
    res.writeHead(200, { ...headers, 'Content-Length': size });
    fs.createReadStream(file).pipe(res);
  }
}

// At most MAX_PARALLEL tile fetches at once.
let running = 0;
const waiting = [];
async function limited(fn) {
  while (running >= MAX_PARALLEL) await new Promise((resolve) => waiting.push(resolve));
  running++;
  try { return await fn(); } finally { running--; waiting.shift()?.(); }
}

const stats = { cached: 0, fetched: 0, notDownloaded: 0 };

/** Serves an OpenFreeMap tile from the disk cache, fetching it first if needed; fails it if not downloaded. */
async function corridorTile(route, u, allowed, log) {
  const m = /^\/planet\/([\w.-]+)\/(\d+)\/(\d+)\/(\d+)\.pbf$/.exec(u.pathname);
  if (!m || m[1] !== corridorData.build) {
    log.push(`blocked request: ${u.href}`);
    return route.abort();
  }
  const key = `${m[2]}/${m[3]}/${m[4]}`;
  if (!allowed.has(key)) {
    // Fail like an offline request (index.html ignores these errors). A 404
    // would make GL JS draw an empty tile instead of the downloaded parent.
    stats.notDownloaded++;
    return route.abort('internetdisconnected');
  }
  const file = path.join(TILE_CACHE, m[1], `${key}.pbf`);
  if (fs.existsSync(file)) {
    stats.cached++;
  } else {
    const res = await limited(() => route.fetch({ headers: { ...route.request().headers(), 'user-agent': USER_AGENT } }));
    if (res.status() !== 200) {
      log.push(`HTTP ${res.status()}: ${u.href}`);
      return route.fulfill({ response: res });
    }
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, await res.body());
    stats.fetched++;
  }
  return route.fulfill({ status: 200, contentType: 'application/x-protobuf', body: fs.readFileSync(file) });
}

/** The strip, the tiles downloaded at each zoom, and the mask; fetches OpenFreeMap's TileJSON for the tile URL. */
async function prepareCorridor(request) {
  const res = await request.get(TILEJSON, { headers: { 'user-agent': USER_AGENT } });
  if (!res.ok()) throw new Error(`${TILEJSON}: HTTP ${res.status()}`);
  const tiles = (await res.json()).tiles[0];
  const build = /\/planet\/([\w.-]+)\//.exec(tiles)[1];
  const line = corridor.greatCircle(ROUTE.from, ROUTE.to, 100);
  const ring = corridor.strip(line, ROUTE.halfWidthMeters);
  // What the app downloads (a suggestion for the downloader): zoom 6 and 7
  // over every zoom-6 tile the strip touches, zoom 8 (and 9) over the strip
  // only. So from zoom 7 the whole masked area has landcover, roads and towns
  // (zoom-6 tiles have no landcover), and only finer detail stops at the strip.
  const z6 = corridor.tileCover(ring, CORRIDOR_MINZOOM);
  const downloaded = { 6: z6, 7: corridor.children(z6), 8: corridor.tileCover(ring, 8), 9: corridor.tileCover(ring, 9) };
  console.log(`OpenFreeMap build ${build}; corridor tiles: ${Object.entries(downloaded).map(([z, t]) => `z${z} ${t.length}`).join(', ')}`);
  return {
    build,
    tiles,
    route: line,
    // The app's mask: the downloaded zoom-6 tiles (see corridor.json).
    mask: corridor.maskGeoJson(z6),
    downloaded,
  };
}

/**
 * The main labels whose contrast theme mode measures: a symbol layer, optionally one class of
 * its places, and its text colour in the light or dark theme (from the style files).
 * world: shown on the world map views (zoom 2-5); corridor: on the corridor views (zoom 8).
 */
function labelTargets(theme, corridorView) {
  const read = (f) => JSON.parse(fs.readFileSync(path.join(ASSETS, 'style', f), 'utf8'));
  const layers = [...read('flyoff.json').layers, ...read('corridor.json').layers];
  const dark = theme === 'dark' ? read('dark.json').layers : {};
  const text = (id) => dark[id]?.['text-color'] ?? layers.find((l) => l.id === id).paint['text-color'];
  // ["match", ["get", "class"], "city", c, "town", c, c]
  const place = text('corridor-label-place');
  return [
    { label: 'country', layer: 'label-country', hex: text('label-country'), world: true },
    { label: 'city (capital or major)', layer: 'label-city', hex: text('label-city'), world: true, corridor: true },
    { label: 'city (smaller)', layer: 'label-city-minor', hex: text('label-city-minor'), world: true, corridor: true },
    { label: 'ocean, sea', layer: 'label-water', hex: text('label-water'), world: true },
    // RouteLayers.kt's RouteColors.label: the flight's origin and destination codes.
    { label: 'airport code (route)', layer: 'flyoff-airport-label', hex: theme === 'dark' ? '#f8a5c2' : '#7a0f3a', world: true, corridor: true },
    { label: 'airport code (corridor)', layer: 'corridor-airport-label', hex: text('corridor-airport-label'), corridor: true },
    { label: 'corridor city', layer: 'corridor-label-place', placeClass: 'city', hex: place[3], corridor: true },
    { label: 'corridor town', layer: 'corridor-label-place', placeClass: 'town', hex: place[5], corridor: true },
    { label: 'corridor village', layer: 'corridor-label-place', placeClass: 'village', hex: place[6], corridor: true },
  ].filter((l) => (corridorView ? l.corridor : l.world));
}

/**
 * Screenshots of [page]'s map with each label target hidden in turn (text-opacity 0, so every
 * other label keeps its place): the pixels that change are exactly that label's.
 */
async function hiddenLabelShots(page, targets) {
  const shots = [];
  for (const t of targets) {
    const opacity = t.placeClass ? ['match', ['get', 'class'], t.placeClass, 0, 1] : 0;
    const shown = await page.evaluate(({ layer, opacity }) => new Promise((resolve) => {
      if (!window.map.getLayer(layer)) { resolve(false); return; }
      window.map.setPaintProperty(layer, 'text-opacity', opacity);
      window.map.once('idle', () => resolve(true));
      window.map.triggerRepaint();
    }), { layer: t.layer, opacity });
    if (!shown) continue;
    shots.push({ ...t, hidden: (await page.screenshot()).toString('base64') });
    await page.evaluate((layer) => new Promise((resolve) => {
      window.map.setPaintProperty(layer, 'text-opacity', 1);
      window.map.once('idle', resolve);
      window.map.triggerRepaint();
    }), t.layer);
  }
  return shots;
}

/**
 * The contrast of each label in [shots] as rendered in the PNG [file]: its pixels are those that
 * differ (by more than 8 in a channel) from the shot with it hidden. Small text never reaches its
 * full colour on screen, so the text is the stroke centres (the brightest 5 % of the label's
 * pixels for light text, the darkest 5 % for dark text; the rest is halo and edges), and the background is the median of the
 * same pixels with the label hidden (the land, water or roads under it). Both as WCAG contrast
 * ratios, the measured one and the text colour's (nominal) against that background.
 */
async function measureContrast(page, file, shots) {
  const normal = fs.readFileSync(file).toString('base64');
  return page.evaluate(async ({ normal, shots }) => {
    const decode = async (b64) => {
      const img = new Image();
      img.src = `data:image/png;base64,${b64}`;
      await img.decode();
      const canvas = document.createElement('canvas');
      canvas.width = img.width;
      canvas.height = img.height;
      const ctx = canvas.getContext('2d');
      ctx.drawImage(img, 0, 0);
      return ctx.getImageData(0, 0, img.width, img.height).data;
    };
    const lin = (v) => { const c = v / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
    const lum = (d, i) => 0.2126 * lin(d[i]) + 0.7152 * lin(d[i + 1]) + 0.0722 * lin(d[i + 2]);
    const ratio = (a, b) => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
    const a = await decode(normal);
    const out = [];
    for (const s of shots) {
      const b = await decode(s.hidden);
      const fg = [];
      const bg = [];
      for (let i = 0; i < a.length; i += 4) {
        if (Math.abs(a[i] - b[i]) > 8 || Math.abs(a[i + 1] - b[i + 1]) > 8 || Math.abs(a[i + 2] - b[i + 2]) > 8) {
          fg.push(lum(a, i));
          bg.push(lum(b, i));
        }
      }
      if (fg.length < 20) {
        out.push({ label: s.label, hex: s.hex, pixels: fg.length });
        continue;
      }
      fg.sort((x, y) => x - y);
      bg.sort((x, y) => x - y);
      const ground = bg[Math.floor(bg.length / 2)];
      const rgb = [1, 3, 5].map((k) => parseInt(s.hex.slice(k, k + 2), 16));
      const nominal = lum(rgb, 0);
      const text = nominal > ground ? fg[Math.floor(fg.length * 0.95)] : fg[Math.floor(fg.length * 0.05)];
      out.push({
        label: s.label, hex: s.hex, pixels: fg.length,
        textLuminance: +text.toFixed(3), backgroundLuminance: +ground.toFixed(3),
        contrast: +ratio(text, ground).toFixed(2), nominalContrast: +ratio(nominal, ground).toFixed(2),
      });
    }
    return out;
  }, { normal, shots });
}

/** Mean relative luminance of the PNG [file]: how much light the screen gives off, roughly. */
async function meanLuminance(page, file) {
  const b64 = fs.readFileSync(file).toString('base64');
  return page.evaluate(async (b64) => {
    const img = new Image();
    img.src = `data:image/png;base64,${b64}`;
    await img.decode();
    const canvas = document.createElement('canvas');
    canvas.width = img.width;
    canvas.height = img.height;
    const ctx = canvas.getContext('2d');
    ctx.drawImage(img, 0, 0);
    const { data } = ctx.getImageData(0, 0, img.width, img.height);
    const lin = (v) => { const c = v / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
    let total = 0;
    for (let i = 0; i < data.length; i += 4) total += 0.2126 * lin(data[i]) + 0.7152 * lin(data[i + 1]) + 0.0722 * lin(data[i + 2]);
    return +(total / (data.length / 4)).toFixed(3);
  }, b64);
}

/** Side-by-side images of each view's light and dark renders, and the label contrast of each. */
async function compareThemes(browser, views) {
  const context = await browser.newContext({ viewport: { width: 2 * 1024 + 8, height: 768 }, deviceScaleFactor: 1 });
  const page = await context.newPage();
  const report = {};
  for (const base of [...new Set(views.map((v) => v.base))]) {
    const files = ['light', 'dark'].map((t) => path.join(OUT, `${base}-${t}.png`));
    const imgs = files.map((f) => `<img src="data:image/png;base64,${fs.readFileSync(f).toString('base64')}">`).join('');
    await page.setContent(`<body style="margin:0;display:flex;gap:8px;background:#000">${imgs}</body>`);
    await page.waitForFunction(() => [...document.images].every((i) => i.complete));
    const file = path.join(OUT, `compare-${base}.png`);
    await page.screenshot({ path: file });
    console.log(file);
    report[base] = {};
    for (const [t, f] of [['light', files[0]], ['dark', files[1]]]) {
      const labels = await measureContrast(page, f, views.find((v) => v.name === `${base}-${t}`).labelShots);
      report[base][t] = { meanLuminance: await meanLuminance(page, f), labels };
      console.log(`  ${t}: mean luminance ${report[base][t].meanLuminance}`);
      for (const l of labels) {
        if (!l.contrast) continue;
        console.log(`    ${l.label.padEnd(24)} ${l.hex}  ${String(l.pixels).padStart(5)} px  ${l.contrast.toFixed(2)}:1 (its colour: ${l.nominalContrast.toFixed(2)}:1)`);
      }
    }
  }
  fs.writeFileSync(path.join(OUT, 'contrast.json'), `${JSON.stringify(report, null, 2)}\n`);
  await context.close();
}

async function main() {
  fs.mkdirSync(OUT, { recursive: true });
  const server = http.createServer(serve);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${server.address().port}`;

  const browser = await chromium.launch();
  let problems = 0;
  try {
    let views = VIEWS;
    if (DARK) {
      const setup = await browser.newContext({ userAgent: USER_AGENT });
      corridorData = await prepareCorridor(setup.request);
      await setup.close();
      views = THEME_VIEWS.flatMap((v) => ['light', 'dark'].map((theme) => ({
        ...v,
        base: v.name,
        theme,
        name: `${v.name}-${theme}`,
        query: `&theme=${theme}&extras=1${v.corridor ? '&corridor=1&maxzoom=8' : '&route=1'}`,
      })));
    } else if (CORRIDOR) {
      const setup = await browser.newContext({ userAgent: USER_AGENT });
      corridorData = await prepareCorridor(setup.request);
      await setup.close();
      views = CORRIDOR_VIEWS.filter((v) => !ONLY || ONLY.includes(v.name)).flatMap((v) => [
        { ...v, query: `&corridor=1&maxzoom=${v.maxzoom ?? 8}` },
        { ...v, name: `${v.name}-world`, query: '&corridor=0' },
      ]);
    }
    for (const v of views) {
      const context = await browser.newContext({
        viewport: { width: 1024, height: 768 },
        deviceScaleFactor: 1,
        ...((CORRIDOR || DARK) && { userAgent: USER_AGENT }),
      });
      const page = await context.newPage();
      const log = [];
      const allowed = new Set();
      if (CORRIDOR || v.corridor) {
        for (let z = CORRIDOR_MINZOOM; z <= (v.maxzoom ?? 8); z++) corridorData.downloaded[z].forEach((t) => allowed.add(t));
      }
      await page.route('**/*', (route) => {
        const u = new URL(route.request().url());
        if (u.origin === origin || u.hostname === 'cdn.jsdelivr.net') return route.continue();
        if (corridorData && u.hostname === 'tiles.openfreemap.org') return corridorTile(route, u, allowed, log);
        log.push(`blocked request: ${u.href}`);
        return route.abort();
      });
      page.on('console', (m) => {
        // Chromium's software GL reports "GPU stall due to ReadPixels"; harmless here.
        if (m.text().includes('GL Driver Message')) return;
        if (m.type() === 'error' || m.type() === 'warning') log.push(`console ${m.type()}: ${m.text()}`);
      });
      page.on('pageerror', (e) => log.push(`page error: ${e.message}`));
      page.on('response', (r) => { if (r.status() >= 400) log.push(`HTTP ${r.status()}: ${r.url()}`); });

      await page.goto(`${origin}/?lng=${v.lng}&lat=${v.lat}&zoom=${v.zoom}${v.query ?? ''}`);
      await page.waitForFunction(() => window.previewReady === true, null, { timeout: 60000 });
      const errors = await page.evaluate(() => window.previewErrors);
      errors.forEach((e) => log.push(`map error: ${e}`));

      const file = path.join(OUT, `${v.name}.png`);
      await page.screenshot({ path: file });
      if (DARK) v.labelShots = await hiddenLabelShots(page, labelTargets(v.theme, v.corridor));
      console.log(`${file}${log.length ? '' : '  (no errors)'}`);
      log.forEach((l) => console.log(`  ${l}`));
      problems += log.length;
      await context.close();
    }
    if (DARK) await compareThemes(browser, views);
  } finally {
    await browser.close();
    server.close();
  }
  if (CORRIDOR) {
    console.log(`Corridor tiles: ${stats.fetched} fetched from OpenFreeMap, ${stats.cached} from the cache, ${stats.notDownloaded} refused (not downloaded).`);
  }
  process.exitCode = problems ? 1 : 0;
}

main().catch((e) => { console.error(e); process.exitCode = 1; });
