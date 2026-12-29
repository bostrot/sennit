#!/usr/bin/env node
// A new relay address for Sennit Web, end to end in headless Chrome.
//
//   cd apps/weft && flutter build web --release --no-web-resources-cdn
//   tooling/scripts/fetch_sqlite_wasm.sh apps/weft/build/web
//   node tooling/web/e2e/new_address.mjs [--shots <dir>]
//
// Starts the phone and a stand-in relay on this machine
// (apps/weft/test/sennit_web_address_e2e_harness_test.dart) and a Chrome with a
// profile of its own. SENNIT_WEB_E2E_OLD_BUNDLE may name the web build of an
// earlier version, for the part about a page from before.
//
//   1. Several tabs move to the new address by themselves, without loading
//      again and with one pairing left. They are still one browser.
//   2. A page waits while somebody types, and moves after that.
//   3. A browser that was closed, opened at the old address after the app was
//      started again, moves as well. A page on a chat keeps what was typed.
//   4. The relay does not answer at a new address: nothing changes.
//   5. The page's line drops in the middle.
//   6. A removed browser learns nothing.
//   7. A page from an earlier version goes on working and the app names it;
//      loaded again, it moves.
//   8. At once: the page says what to do.
//
// Prints no address and no key. No dependencies beyond Node 22+ and Chrome.
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const app = join(root, 'apps/weft');
const bundle = resolve(process.env.SENNIT_WEB_E2E_BUNDLE ?? join(app, 'build/web'));
const oldBundle = process.env.SENNIT_WEB_E2E_OLD_BUNDLE;
const shotsAt = process.argv.indexOf('--shots');
const shots = shotsAt > 0 ? resolve(process.argv[shotsAt + 1]) : null;
const relay = 'http://127.0.0.1:8795';
const controlPort = 8794;
const debugPort = 9335;
const chrome =
  process.env.CHROME ??
  [
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/usr/bin/google-chrome',
    '/usr/bin/chromium',
  ].find(existsSync);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const children = [];
const profile = mkdtempSync(join(tmpdir(), 'sennit-web-address-'));
async function finish(code) {
  for (const c of children) c.kill('SIGTERM');
  await sleep(1500);
  rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
  process.exit(code);
}
let onFail = async () => {};
async function fail(message) {
  console.error(`FAIL ${message}`);
  await onFail();
  await finish(1);
}

async function until(what, check, timeoutMs = 40000) {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    const v = await check();
    if (v) return v;
    await sleep(200);
  }
  return fail(`timed out waiting for ${what}`);
}

async function control(path, method = 'POST') {
  return (await fetch(`http://127.0.0.1:${controlPort}${path}`, { method })).json();
}
const state = () => control('/state', 'GET');

// --- The phone and the relay -----------------------------------------------
if (!existsSync(join(bundle, 'index.html'))) await fail(`no web build at ${bundle}`);
const phone = spawn(
  'flutter',
  ['test', '--no-pub', 'test/sennit_web_address_e2e_harness_test.dart'],
  {
    cwd: app,
    env: { ...process.env, SENNIT_WEB_E2E_BUNDLE: bundle },
  },
);
children.push(phone);
let phoneLog = '';
phone.stdout.on('data', (d) => (phoneLog += d));
phone.stderr.on('data', (d) => (phoneLog += d));
await until('the phone', () => phoneLog.includes('sennit-web-e2e: ready'), 240000);
await until('the relay', async () => (await state()).connected);

// --- The browser -----------------------------------------------------------
const browser = spawn(chrome, [
  '--headless=new',
  `--remote-debugging-port=${debugPort}`,
  `--user-data-dir=${profile}`,
  '--window-size=1280,800',
  '--no-first-run',
  '--disable-features=BackForwardCache',
  '--lang=en-US',
  '--accept-lang=en-US',
  'about:blank',
]);
children.push(browser);

class Tab {
  static async open(url = 'about:blank') {
    const target = await until('Chrome', async () => {
      try {
        const at = `http://127.0.0.1:${debugPort}/json/new?${encodeURIComponent(url)}`;
        return await (await fetch(at, { method: 'PUT' })).json();
      } catch {
        return null;
      }
    });
    const tab = new Tab();
    tab.id = target.id;
    tab.ws = new WebSocket(target.webSocketDebuggerUrl);
    tab.pending = new Map();
    tab.next = 0;
    tab.ws.addEventListener('message', (e) => {
      const m = JSON.parse(e.data);
      tab.pending.get(m.id)?.(m);
      tab.pending.delete(m.id);
    });
    await new Promise((r) => tab.ws.addEventListener('open', r, { once: true }));
    await tab.cdp('Page.enable');
    return tab;
  }

  cdp(method, params = {}) {
    return new Promise((done) => {
      const id = ++this.next;
      const late = setTimeout(() => fail(`Chrome did not answer ${method}`), 30000);
      this.pending.set(id, (m) => {
        clearTimeout(late);
        done(m);
      });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async evaluate(expression) {
    const m = await this.cdp('Runtime.evaluate', {
      expression,
      returnByValue: true,
      awaitPromise: true,
    });
    return m.result?.result?.value;
  }

  path() {
    return this.evaluate('location.pathname');
  }

  text() {
    return this.evaluate(`(() => {
      document.querySelector('flt-semantics-placeholder')?.click();
      return [...document.querySelectorAll('flt-semantics, flt-semantics *')]
        .map((n) => (n.getAttribute('aria-label') ?? '') + ' ' + (n.childElementCount ? '' : n.textContent)
          + ' ' + (n.value ?? ''))
        .join('\\n');
    })()`);
  }

  async click(label) {
    const at = await until(`"${label}" on the page`, () =>
      this.evaluate(`(() => {
        for (const n of document.querySelectorAll('flt-semantics[role="button"], flt-semantics [role="button"], [flt-tappable]')) {
          if (((n.getAttribute('aria-label') ?? '') + n.textContent).includes(${JSON.stringify(label)})) {
            const r = n.getBoundingClientRect();
            if (r.width > 0) return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
          }
        }
        return null;
      })()`),
    );
    for (const type of ['mousePressed', 'mouseReleased']) {
      await this.cdp('Input.dispatchMouseEvent', { type, ...at, button: 'left', clickCount: 1 });
    }
  }

  async inbox(what) {
    const seen = await until(what, async () => {
      const text = (await this.text()) ?? '';
      return text.includes('No thanks') ? 'ask' : text.includes('Anna Maven') ? 'inbox' : null;
    });
    if (seen === 'ask') {
      await this.click('No thanks');
      await until(what, async () => (await this.text())?.includes('Anna Maven'));
    }
  }

  async shot(name) {
    if (!shots) return;
    mkdirSync(shots, { recursive: true });
    const { result } = await this.cdp('Page.captureScreenshot', { format: 'png' });
    writeFileSync(join(shots, name), Buffer.from(result.data, 'base64'));
  }

  async close() {
    this.ws.close();
    await fetch(`http://127.0.0.1:${debugPort}/json/close/${this.id}`);
  }

  async front() {
    await fetch(`http://127.0.0.1:${debugPort}/json/activate/${this.id}`);
  }
}

// The addresses this browser holds a pairing for.
const pairings = (tab) =>
  tab.evaluate(`Object.keys(localStorage).filter((k) => k.startsWith('sennit.web.phone/'))
    .map((k) => k.slice('sennit.web.phone'.length))`);
const pagesAt = async (path, n) => {
  const { pages } = await state();
  return (pages[path] ?? 0) === n && Object.values(pages).reduce((a, b) => a + b, 0) === n;
};
async function newAddress(once = 0) {
  const before = (await state()).path;
  if (!(await control(`/new?once=${once}`))) await fail('no new address');
  const after = (await state()).path;
  if (after === before) await fail('the address is the same');
  return after;
}

// 1. Several tabs.
const tab = await Tab.open(await control('/pair'));
onFail = async () => {
  await tab.shot('failed.png');
  console.error(((await tab.text()) ?? '').slice(0, 1500));
};
await tab.inbox('the chats over the relay');
const others = [];
const first = (await state()).path;
for (let i = 0; i < 3; i++) others.push(await Tab.open(relay + first));
await until('four tabs', () => pagesAt(first, 4));
await tab.front();
await tab.evaluate('window.stayed = true');
let here = await newAddress();
let since = Date.now();
await until('four tabs at the new address', () => pagesAt(here, 4));
const took = Date.now() - since;
for (const t of [tab, ...others]) {
  if ((await t.path()) !== here) await fail('a tab shows the old address');
  if (!(await t.evaluate('document.baseURI')).endsWith(here)) await fail('a tab loads from the old address');
}
if (!(await tab.evaluate('window.stayed === true'))) await fail('the page was loaded again');
await tab.inbox('the chats at the new address');
if (JSON.stringify(await pairings(tab)) !== JSON.stringify([here])) await fail('an old pairing is left');
await sleep(12000);
let now = await state();
if (now.twoPlaces !== 0 || now.paired !== 1) await fail('the tabs count as more than one browser');
await tab.shot('1-moved.png');
await control('/end');
await until('the end of the old address', async () => (await state()).open.length === 1);
for (const t of others) {
  await t.cdp('Page.reload');
}
await tab.cdp('Page.reload');
await sleep(1000);
await tab.inbox('the chats after a reload at the new address');
await until('all tabs after a reload', () => pagesAt(here, 4));
for (const t of others) await t.close();
await until('one tab', () => pagesAt(here, 1));
console.log(`ok  four tabs move by themselves (${took} ms), stay one browser and keep one pairing`);

// 2. Somebody types.
await tab.front();
await tab.click('Anna Maven');
const isWriting = `['TEXTAREA', 'INPUT'].includes(document.activeElement?.tagName)`;
await until('the composer', async () => {
  const at = await tab.evaluate(`(() => {
    const n = [...document.querySelectorAll('textarea, input')].pop();
    if (!n) return null;
    const r = n.getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
  })()`);
  if (!at) return false;
  for (const type of ['mousePressed', 'mouseReleased']) {
    await tab.cdp('Input.dispatchMouseEvent', { type, ...at, button: 'left', clickCount: 1 });
  }
  return tab.evaluate(isWriting);
});
const press = async (key) => {
  await tab.cdp('Input.dispatchKeyEvent', { type: 'keyDown', key, text: key });
  await tab.cdp('Input.dispatchKeyEvent', { type: 'keyUp', key });
};
await press('h');
let before = here;
here = await newAddress();
for (const key of 'alf a word') {
  await press(key);
  await sleep(700);
  if ((await tab.path()) !== before) await fail('the page moved under somebody typing');
}
await until('the page to move once it is quiet', () => pagesAt(here, 1), 30000);
await tab.inbox('the chats after typing');
await tab.shot('2-typed.png');
// Leaving the chat keeps what is in the field, so an empty one would show.
await tab.click('Konrad Majewski');
await sleep(2000);
await until('what was typed', async () => (await tab.text())?.includes('Draft: half a word'), 5000);
console.log('ok  the page waits for somebody who types, and keeps the draft');

// 3. Closed, and the app started again.
await tab.cdp('Page.navigate', { url: 'about:blank' });
await until('no page', async () => Object.keys((await state()).pages).length === 0);
before = here;
here = await newAddress();
await control('/restart?old=0');
await until('both lines', async () => (await state()).open.length === 2 && (await state()).connected);
await tab.cdp('Page.navigate', { url: relay + before });
await until('the page at the new address', () => pagesAt(here, 1));
if ((await tab.path()) !== here) await fail('the address bar shows the old address');
await tab.inbox('the chats of a browser that was closed');
// A bookmark of the old address goes on working while the relay has it.
await tab.cdp('Page.navigate', { url: relay + before });
await until('the page from its bookmark', async () => (await tab.path()) === here && (await pagesAt(here, 1)));
console.log('ok  a browser that was closed moves when it is opened, also after the app was started again');

// 4. The relay does not answer there.
await control('/relay?new=0');
if (await control('/new?once=0')) await fail('a new address without the relay');
now = await state();
if (!now.hasFailed || now.path !== here) await fail('the address changed');
await sleep(3000);
if (!(await pagesAt(here, 1))) await fail('the page left');
await control('/relay?new=1');
console.log('ok  without the relay everything stays as it is');

// 5. The line drops right after the page was told.
await tab.cdp('Network.enable');
const network = (offline) =>
  tab.cdp('Network.emulateNetworkConditions', { offline, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
before = here;
await network(true);
here = await newAddress();
await control('/restart?old=0');
await until('both lines', async () => (await state()).open.length === 2 && (await state()).connected);
await sleep(3000);
await network(false);
await until('the page at the new address', () => pagesAt(here, 1), 60000);
await tab.inbox('the chats after the network came back');
if (JSON.stringify(await pairings(tab)) !== JSON.stringify([here])) await fail('an old pairing is left');
console.log('ok  a page without a network moves once it is back');

// 6. Removed.
await control('/forget');
before = here;
here = await newAddress();
await until('the note that it is not paired', async () => {
  const text = (await tab.text()) ?? '';
  return text.includes('Connect') && !text.includes('Anna Maven');
});
await sleep(5000);
if ((await tab.evaluate('JSON.stringify({ ...localStorage })')).includes(here.replaceAll('/', ''))) {
  await fail('a removed browser knows the new address');
}
if ((await tab.path()) !== before) await fail('a removed browser moved');
console.log('ok  a removed browser learns nothing of the new address');

// 7. A page from before.
if (oldBundle) {
  await control('/end');
  await control('/restart?old=1');
  await until('the line', async () => (await state()).connected);
  await tab.cdp('Page.navigate', { url: 'about:blank' });
  await tab.cdp('Page.navigate', { url: await control('/pair') });
  await until('the page from before', () => pagesAt(here, 1), 60000);
  await tab.inbox('the chats on a page from before');
  // The app is updated; the page stays open and connects again by itself.
  await control('/restart?old=0');
  await until('the page from before, back', () => pagesAt(here, 1), 60000);
  before = here;
  here = await newAddress();
  await until('the app to name it', async () => (await state()).needCode === 1);
  await sleep(5000);
  if (!(await pagesAt(before, 1))) await fail('the page from before broke');
  await tab.inbox('the chats on the page from before');
  await tab.cdp('Page.reload');
  await until('the page to move once loaded again', () => pagesAt(here, 1), 60000);
  await until('the end of the hint', async () => (await state()).needCode === 0);
  console.log('ok  a page from before goes on working, is named, and moves once loaded again');
} else {
  await control('/end');
  await tab.cdp('Page.navigate', { url: 'about:blank' });
  await tab.cdp('Page.navigate', { url: await control('/pair') });
  await until('the page, paired again', () => pagesAt(here, 1), 60000);
  console.log('--  a page from before: needs SENNIT_WEB_E2E_OLD_BUNDLE');
}

// 8. At once.
await tab.inbox('the chats before the address ends');
await newAddress(1);
if ((await state()).hasOld) await fail('the old address is still there');
await until('what to do now', async () => (await tab.text())?.includes('has a new address now'), 60000);
await tab.shot('8-at-once.png');
await tab.cdp('Page.navigate', { url: 'about:blank' });
await tab.cdp('Page.navigate', { url: await control('/pair') });
await tab.inbox('the chats after a new QR code');
console.log('ok  at once: the page says what to do, and a new QR code lets it in');

// It ends before it answers.
await control('/quit').catch(() => {});
await sleep(1000);
await finish(0);
