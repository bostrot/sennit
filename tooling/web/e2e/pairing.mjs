#!/usr/bin/env node
// Sennit Web number matching, end to end in headless Chrome.
//
//   cd apps/weft && flutter build web --release --no-web-resources-cdn
//   tooling/scripts/fetch_sqlite_wasm.sh apps/weft/build/web
//   node tooling/web/e2e/pairing.mjs [--shots <dir>]
//
// Starts the phone side (apps/weft/test/sennit_web_e2e_harness_test.dart:
// the real SennitWebServer with demo chats) and opens the page on this
// machine's LAN address — not localhost, which browsers treat as a secure
// context — so the crypto runs exactly as on http://192.168.x.y. Then:
//
//   1. Connect, pick a decoy on the "phone": the page says the numbers did
//      not match, and nothing is paired.
//   2. Connect at once: the phone pauses and the page says so. Afterwards,
//      pick the number the page shows: the chat list opens.
//      With as many other browsers in as the phone takes, the page says so
//      and gets in by itself once they leave.
//   3. Reload: the browser reconnects without pairing again.
//   4. More tabs, reloaded again and again: still one browser.
//   5. A second browser profile with the same storage: the phone notes it,
//      and both stay connected.
//
// No dependencies beyond Node 22+ (its WebSocket) and Chrome. CHROME names
// the binary when it is not in the usual place.
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, writeFileSync, existsSync } from 'node:fs';
import { networkInterfaces, tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const app = join(root, 'apps/weft');
const bundle = process.env.SENNIT_WEB_E2E_BUNDLE ?? join(app, 'build/web');
const shotsAt = process.argv.indexOf('--shots');
const shots = shotsAt > 0 ? resolve(process.argv[shotsAt + 1]) : null;
const webPort = 8797;
const controlPort = 8798;
const debugPort = 9333;
const chrome =
  process.env.CHROME ??
  [
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/usr/bin/google-chrome',
    '/usr/bin/chromium',
  ].find(existsSync);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const children = [];
const fail = (message) => {
  console.error(`FAIL ${message}`);
  for (const c of children) c.kill('SIGTERM');
  process.exit(1);
};

function lanAddress() {
  for (const list of Object.values(networkInterfaces())) {
    for (const a of list ?? []) {
      if (a.family === 'IPv4' && !a.internal) return a.address;
    }
  }
  fail('no LAN address on this machine');
}

async function control(path, method = 'GET') {
  const r = await fetch(`http://127.0.0.1:${controlPort}${path}`, { method });
  return r.json();
}

// Set once the browser is up: a screenshot of what the page showed instead.
let onTimeout = async () => {};

async function until(what, check, timeoutMs = 60000) {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    const v = await check();
    if (v) return v;
    await sleep(250);
  }
  await onTimeout();
  fail(`timed out waiting for ${what}`);
}

// --- The phone -------------------------------------------------------------
if (!existsSync(join(bundle, 'index.html'))) fail(`no web build at ${bundle}`);
const phone = spawn(
  'flutter',
  ['test', '--no-pub', 'test/sennit_web_e2e_harness_test.dart'],
  { cwd: app, env: { ...process.env, SENNIT_WEB_E2E_BUNDLE: bundle } },
);
children.push(phone);
let phoneLog = '';
phone.stdout.on('data', (d) => (phoneLog += d));
phone.stderr.on('data', (d) => (phoneLog += d));
await until('the phone harness', () => phoneLog.includes('sennit-web-e2e: ready'), 240000);

// --- The browser -----------------------------------------------------------
const profile = mkdtempSync(join(tmpdir(), 'sennit-web-e2e-'));
const browser = spawn(chrome, [
  '--headless=new',
  `--remote-debugging-port=${debugPort}`,
  `--user-data-dir=${profile}`,
  '--window-size=1280,800',
  '--no-first-run',
  // The checks read English.
  '--lang=en-US',
  '--accept-lang=en-US',
  'about:blank',
]);
children.push(browser);
const target = await until('Chrome', async () => {
  try {
    const list = await (await fetch(`http://127.0.0.1:${debugPort}/json/list`)).json();
    return list.find((t) => t.type === 'page');
  } catch {
    return null;
  }
});
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r, { once: true }));
let nextId = 0;
const pending = new Map();
ws.addEventListener('message', (e) => {
  const msg = JSON.parse(e.data);
  if (msg.id && pending.has(msg.id)) {
    pending.get(msg.id)(msg);
    pending.delete(msg.id);
  }
});
const cdp = (method, params = {}) =>
  new Promise((resolve) => {
    const id = ++nextId;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
  });
const evaluate = async (expression) =>
  (await cdp('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true }))
    .result?.result?.value;

// Flutter draws to a canvas; its semantics tree is the readable, clickable
// copy. Everything the page says, from that tree.
const pageText = () =>
  evaluate(`(() => {
    const p = document.querySelector('flt-semantics-placeholder');
    if (p) p.click();
    return [...document.querySelectorAll('flt-semantics, flt-semantics *')]
      .map((n) => (n.getAttribute('aria-label') ?? '') + ' ' + (n.childElementCount ? '' : n.textContent))
      .join('\\n');
  })()`);

async function click(label) {
  const rect = await until(`"${label}" on the page`, () =>
    evaluate(`(() => {
      for (const n of document.querySelectorAll('flt-semantics[role="button"], flt-semantics [role="button"], [flt-tappable]')) {
        const text = (n.getAttribute('aria-label') ?? '') + n.textContent;
        if (text.includes(${JSON.stringify(label)})) {
          const r = n.getBoundingClientRect();
          if (r.width > 0) return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
        }
      }
      return null;
    })()`),
  );
  for (const type of ['mousePressed', 'mouseReleased']) {
    await cdp('Input.dispatchMouseEvent', { type, x: rect.x, y: rect.y, button: 'left', clickCount: 1 });
  }
}

async function shot(name) {
  if (!shots) return;
  mkdirSync(shots, { recursive: true });
  const { result } = await cdp('Page.captureScreenshot', { format: 'png' });
  writeFileSync(join(shots, name), Buffer.from(result.data, 'base64'));
}

onTimeout = async () => {
  const keep = shots ?? tmpdir();
  mkdirSync(keep, { recursive: true });
  const { result } = await cdp('Page.captureScreenshot', { format: 'png' });
  writeFileSync(join(keep, 'timeout.png'), Buffer.from(result.data, 'base64'));
  console.error(`page at the time: ${join(keep, 'timeout.png')}`);
  console.error((await pageText())?.slice(0, 2000));
};

// The inbox, past the usage statistics question a fresh tab asks first.
async function toInbox(what) {
  const landed = await until(what, async () => {
    const text = (await pageText()) ?? '';
    return text.includes('Anna Maven') ? 'inbox' : text.includes('No thanks') ? 'ask' : null;
  });
  if (landed === 'ask') {
    await click('No thanks');
    await until(what, async () => (await pageText())?.includes('Anna Maven'));
  }
}

const codeOnPage = async () => (await pageText())?.match(/\b(\d{3}) (\d{3})\b/);

const url = `http://${lanAddress()}:${webPort}/`;
await cdp('Page.enable');
await cdp('Page.navigate', { url });
await until('the connect screen', async () => (await pageText())?.includes('Connect'));
if ((await evaluate('window.isSecureContext')) !== false) {
  fail(`${url} is a secure context; the test needs one that is not`);
}
await shot('1-connect.png');

// 1. A decoy picked on the phone.
await click('Connect');
let code = await until('the code', codeOnPage);
let prompt = await until('the phone prompt', () => control('/prompt'));
let shown = Number(code[1] + code[2]);
if (!prompt.choices.includes(shown)) fail(`phone offers ${prompt.choices}, page shows ${shown}`);
await shot('2-code.png');
await control(`/choose?code=${prompt.choices.find((c) => c !== shown)}`, 'POST');
await until('the mismatch message', async () => (await pageText())?.includes('did not match'));
if ((await control('/paired')).length !== 0) fail('a wrong pick paired the browser');
await shot('3-mismatch.png');
console.log('ok  a wrong number refuses and pairs nothing');

// 2. The pause after it, and then the right one.
await click('Connect');
await until('the pause message', async () => (await pageText())?.includes('Try again in a minute'));
if ((await control('/prompt')) !== null) fail('the phone asked during its pause');
await shot('3b-pause.png');
console.log('ok  the phone pauses after a wrong number and the page says so');
await sleep(16000);
await click('Connect');
code = await until('a fresh code', codeOnPage);
if (Number(code[1] + code[2]) === shown) console.log('note: the same code twice (1 in 10^6)');
shown = Number(code[1] + code[2]);
prompt = await until('the phone prompt', () => control('/prompt'));
await control(`/choose?code=${shown}`, 'POST');
await toInbox('the chat list');
await until('the pairing on the phone', async () => (await control('/paired')).length === 1);
await shot('4-chats.png');
console.log('ok  the matching number pairs and opens the chats');

// As many others as the phone takes.
await cdp('Page.navigate', { url: 'about:blank' });
await until('the page to leave', async () => (await control('/crowd')) === 0);
const others = await control('/crowd?on=1', 'POST');
await cdp('Page.navigate', { url });
await until('the note about many connections', async () => (await pageText())?.includes('keeps trying'));
await shot('4b-crowded.png');
await sleep(12000);
if ((await control('/crowd')) !== others) fail('a browser that was in had to leave');
if (!(await pageText())?.includes('keeps trying')) fail('the note went away');
await control('/crowd?on=0', 'POST');
await toInbox('the chat list once the others left');
console.log('ok  a page waits for a place and gets in by itself');

// 3. Back without pairing.
await cdp('Page.reload');
await sleep(1000);
await toInbox('the chat list after reload');
if ((await control('/prompt')) !== null) fail('a reload asked the phone again');
console.log('ok  a reload reconnects without pairing');

// 4. Tabs of one browser. The phone compares every 2 s here.
const tab = async (port, at) =>
  (await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(at)}`, { method: 'PUT' })).json();
const pages = async (n) => (await control('/places')).pages === n;
for (let i = 0; i < 3; i++) await tab(debugPort, url);
await until('four connected tabs', () => pages(4));
for (let i = 0; i < 6; i++) {
  await sleep(3000);
  await cdp('Page.reload');
}
await until('four connected tabs again', () => pages(4));
await sleep(12000);
if ((await control('/places')).twoPlaces !== 0) fail('tabs of one browser were taken for two places');
console.log('ok  several tabs and reloads are one browser');

// 5. The same storage in another profile.
const storage = await evaluate('JSON.stringify({ ...localStorage })');
const second = spawn(chrome, [
  '--headless=new',
  `--remote-debugging-port=${debugPort + 1}`,
  `--user-data-dir=${mkdtempSync(join(tmpdir(), 'sennit-web-e2e-'))}`,
  '--no-first-run',
  'about:blank',
]);
children.push(second);
const there = await until('the second Chrome', async () => {
  try {
    return await tab(debugPort + 1, `${url}manifest.json`);
  } catch {
    return null;
  }
});
const thereWs = new WebSocket(there.webSocketDebuggerUrl);
await new Promise((r) => thereWs.addEventListener('open', r, { once: true }));
await sleep(1000);
thereWs.send(
  JSON.stringify({
    id: 1,
    method: 'Runtime.evaluate',
    params: {
      expression: `Object.assign(localStorage, ${storage}); location.href = ${JSON.stringify(url)};`,
    },
  }),
);
await until('the fifth page', () => pages(5));
await until('the note about two places', async () => (await control('/places')).twoPlaces === 1);
await sleep(3000);
if (!(await pages(5))) fail('a page was disconnected');
console.log('ok  the same storage in another profile is noted, and all stay connected');
thereWs.close();
second.kill('SIGTERM');

await control('/quit', 'POST').catch(() => {});
ws.close();
browser.kill('SIGTERM');
await sleep(500);
phone.kill('SIGTERM');
process.exit(0);
