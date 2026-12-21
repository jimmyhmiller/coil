// Run the WebAssembly reference page in headless Chromium. Omitting
// --compiler tests the archived playground with its matching source pack.
//   node web/browsertest.mjs --compiler build/bin/coil --with-llvm
//   node web/browsertest.mjs --dir web/dist
import { spawn, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { parseArgs } from 'node:util';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.COIL_WEB_PORT ?? 8732);
const CDP_PORT = Number(process.env.COIL_CDP_PORT ?? 9333);

const CHROME = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const SHOWCASE = `(module shapes)
(import "coil.primitive" :as primitive)
(import "coil.io" :use *)

(defsum Shape
  (Square [(side i64)])
  (Rect   [(w i64) (h i64)]))

(defn area [(s Shape)] (-> i64)
  (match s
    (Square [side] (primitive/imul side side))
    (Rect [w h]    (primitive/imul w h))))

(defn main [] (-> i64)
  (println "area of a 6x7 rectangle: {}" (area (Rect 6 7)))
  0)`;

async function waitFor(fn, what, timeoutMs = 20000) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    try { const v = await fn(); if (v) return v; } catch { /* not up yet */ }
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
    await sleep(150);
  }
}

const { values: options } = parseArgs({ options: {
  compiler: { type: 'string' }, 'with-llvm': { type: 'boolean' },
  dir: { type: 'string' }, screenshot: { type: 'string' },
} });
if (!options.compiler && options['with-llvm']) throw new Error('--with-llvm requires --compiler');
if (options.compiler && (options.dir || options.screenshot)) {
  throw new Error('--dir and --screenshot apply to the archived playground only');
}
const assets = options.compiler ? mkdtempSync(join(tmpdir(), 'coil-page-')) : options.dir ?? join(here, 'dist');
const server = spawn('python3', [join(here, 'serve.py'), '--port', String(PORT), '--dir', assets],
                     { stdio: 'ignore', env: { ...process.env, COIL_WEB_QUIET: '1' } });
const profile = mkdtempSync(join(tmpdir(), 'coil-web-'));
const chrome = spawn(CHROME, [
  '--headless=new', `--remote-debugging-port=${CDP_PORT}`, `--user-data-dir=${profile}`,
  '--no-first-run', '--no-default-browser-check', '--disable-gpu', 'about:blank',
], { stdio: 'ignore' });

let ws = null, seq = 0;
const waiters = new Map();

function cdp(method, params = {}, sessionId) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    waiters.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params, sessionId }));
  });
}

async function evaluate(sessionId, expression) {
  const r = await cdp('Runtime.evaluate',
                      { expression, awaitPromise: true, returnByValue: true }, sessionId);
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? 'page threw');
  return r.result.value;
}

const results = [];
function check(name, ok, detail = '') {
  results.push(ok);
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? `  — ${detail}` : ''}`);
}

async function testPlayground(sessionId) {
  await cdp('Page.navigate', { url: `http://127.0.0.1:${PORT}/index.html` }, sessionId);

  const ready = await waitFor(
    () => evaluate(sessionId, `document.getElementById('status')?.textContent ?? ''`)
            .then((t) => (/ready|no wasm memory64/.test(t) ? t : null)),
    'the compiler to load', 60000);
  check('compiler loads in the browser', /ready/.test(ready), ready);
  if (!/ready/.test(ready)) throw new Error('compiler did not become ready');

  // Helper installed in the page: click, then resolve when the run finishes.
  const driver = `
    window.__runOnce = (buttonId, source) => new Promise((resolve) => {
      const out = document.getElementById('output');
      const status = document.getElementById('status');
      if (source !== null) document.getElementById('editor').value = source;
      document.getElementById(buttonId).click();
      const t0 = Date.now();
      const tick = setInterval(() => {
        if (!document.getElementById('run').disabled) {
          clearInterval(tick);
          resolve({ output: out.textContent, status: status.textContent });
        } else if (Date.now() - t0 > 60000) {
          clearInterval(tick);
          resolve({ output: out.textContent, status: 'TIMEOUT' });
        }
      }, 50);
    }); true`;
  await evaluate(sessionId, driver);

  const hello = await evaluate(sessionId, `window.__runOnce('run', null)`);
  check('Run interprets the program', /hello from a compiler that is itself wasm/.test(hello.output),
        hello.status);

  const answer = `(module answer)\n(import "coil.primitive" :as primitive)\n(defn main [] (-> i64) (primitive/iadd 40 2))`;
  const built = await evaluate(sessionId, `window.__runOnce('compile', ${JSON.stringify(answer)})`);
  check('Compile to wasm emits a module the page runs', /main\(\) returned 42/.test(built.output),
        built.output.trim().split('\n').pop());

  const broken = `(module broken)\n(import "coil.primitive" :as primitive)\n(defn main [] (-> i64) (if true 1 "nope"))`;
  const diag = await evaluate(sessionId, `window.__runOnce('run', ${JSON.stringify(broken)})`);
  check('a type error renders as a located diagnostic',
        /if branch has type/.test(diag.output) && /main\.coil:/.test(diag.output),
        diag.output.trim().split('\n')[0]);

  // `--screenshot PATH` grabs the page mid-session, after a real run, which is the
  // only moment worth looking at. Chrome's --virtual-time-budget fires before the
  // worker has fetched anything and only ever captures the loading state.
  if (options.screenshot) {
    await evaluate(sessionId, `window.__runOnce('run', ${JSON.stringify(SHOWCASE)})`);
    const { data } = await cdp('Page.captureScreenshot', { format: 'png' }, sessionId);
    writeFileSync(options.screenshot, Buffer.from(data, 'base64'));
    console.log(`screenshot: ${options.screenshot}`);
  }
}

async function testPages(sessionId) {
  const guide = readFileSync(join(here, '../docs/reference/WASM.md'), 'utf8');
  const section = guide.split('## A complete page')[1].split('\n## ')[0];
  const source = section.split('```coil\n')[1].split('```')[0];
  const script = section.split('```js\n')[1].split('```')[0];
  const program = join(assets, 'page.coil');
  writeFileSync(program, source);
  const backends = options['with-llvm'] ? ['wasm', 'llvm'] : ['wasm'];
  for (const target of ['wasm32', 'wasm64']) {
    for (const backend of backends) {
      for (const level of [0, 1, 2, 3]) {
        const name = `${target}-${backend}-O${level}`;
        const dir = join(assets, name);
        mkdirSync(dir);
        const result = spawnSync(options.compiler, ['build', program, '--print-backend', '--backend', backend,
          '--target', target, `-O${level}`, '-o', join(dir, 'page.wasm')], { encoding: 'utf8', timeout: 120000 });
        if (result.error) throw result.error;
        const report = result.stdout + result.stderr;
        if (result.status !== 0 || !report.includes(`backend ${backend} target ${target}`)) {
          throw new Error(`${name} build failed: ${report}`);
        }
        // Keep fetch("page.wasm") in the guide unchanged. A distinct page
        // per build also keeps the browser's module cache out of the test.
        writeFileSync(join(dir, 'index.html'), `<!doctype html><script type="module">
          try {
            ${script}
            window.outcome = { title: document.title, sum: instance.exports.add(2, 3) };
          } catch (e) { window.outcome = { error: String(e) }; }
          </script>`);
        const url = `http://127.0.0.1:${PORT}/${name}/index.html`;
        await cdp('Page.navigate', { url }, sessionId);
        const page = await waitFor(() => evaluate(sessionId, `location.href === ${JSON.stringify(url)} && window.outcome`), name);
        check(name, page.title === 'Coil page' && page.sum === 5, JSON.stringify(page));
      }
    }
  }
}

try {
  if (options.compiler) writeFileSync(join(assets, 'index.html'), '<!doctype html>');
  const targets = await waitFor(
    () => fetch(`http://127.0.0.1:${CDP_PORT}/json/list`).then((r) => r.json()),
    'chrome devtools');
  await waitFor(() => fetch(`http://127.0.0.1:${PORT}/index.html`).then((r) => r.ok), 'dev server');

  const version = await fetch(`http://127.0.0.1:${CDP_PORT}/json/version`).then((r) => r.json());
  console.log(`browser: ${version.Browser}\n`);

  const page = targets.find((t) => t.type === 'page') ?? targets[0];
  const wsUrl = page.webSocketDebuggerUrl;
  ws = new WebSocket(wsUrl);
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = () => rej(new Error('cdp connect failed')); });
  ws.onmessage = (ev) => {
    const msg = JSON.parse(ev.data);
    const w = waiters.get(msg.id);
    if (!w) return;
    waiters.delete(msg.id);
    msg.error ? w.reject(new Error(msg.error.message)) : w.resolve(msg.result);
  };

  await cdp('Target.setDiscoverTargets', { discover: true });
  const { sessionId } = await cdp('Target.attachToTarget', { targetId: page.id, flatten: true });
  await cdp('Page.enable', {}, sessionId);
  await cdp('Runtime.enable', {}, sessionId);
  if (options.compiler) await testPages(sessionId);
  else await testPlayground(sessionId);
} catch (e) {
  check('browser run', false, e.message);
} finally {
  ws?.close();
  // Chrome keeps writing its profile while it shuts down; remove it once it has exited.
  const exited = chrome.exitCode !== null || chrome.signalCode !== null
    ? Promise.resolve() : new Promise((resolve) => chrome.once('exit', resolve));
  chrome.kill();
  server.kill();
  await exited;
  rmSync(profile, { recursive: true, force: true });
  if (options.compiler) rmSync(assets, { recursive: true, force: true });
}

const passed = results.filter(Boolean).length;
console.log(`\n${passed}/${results.length} passed`);
process.exit(passed === results.length && results.length ? 0 : 1);
