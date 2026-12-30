#!/usr/bin/env node
// A new relay address for Sennit Web, end to end in headless Chrome.
//
//   cd apps/weft && flutter build web --release --no-web-resources-cdn
//   tooling/scripts/fetch_sqlite_wasm.sh apps/weft/build/web
//   node tooling/web/e2e/new_address.mjs [--shots <dir>] [--only <part>]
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
//   9. dropped: the new line drops while somebody types. The page stays where
//      it is, and moves once the line is back.
//  10. quoted: a reply with a quote, half written, survives the move.
//  11. unpaired: "Unpair this browser" while the move waits leaves no pairing at
//      either address.
//
//  12. twotabs: the same with two windows, one moved and one still at the old
//      address. Unpaired in either, the other one notices.
//
//  13. links: a link is opened with another key, with the phone away, loaded
//      again in between, after the phone was set up anew, and for the first
//      time. The pairing stays until the new one is confirmed.
//
// --only runs one of the last five by its name.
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
const onlyAt = process.argv.indexOf('--only');
const only = onlyAt > 0 ? process.argv[onlyAt + 1] : null;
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
    return Tab.attach(target);
  }

  // A window of its own, so that both pages are in view.
  static async window(opener, url) {
    const { result } = await opener.cdp('Target.createTarget', { url, newWindow: true });
    return Tab.attach(await until('the window', async () =>
      (await (await fetch(`http://127.0.0.1:${debugPort}/json/list`)).json())
        .find((t) => t.id === result.targetId)));
  }

  static async attach(target) {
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
    await this.mouse(at);
  }

  async press(key, text = key) {
    await this.cdp('Input.dispatchKeyEvent', { type: 'keyDown', key, text });
    await this.cdp('Input.dispatchKeyEvent', { type: 'keyUp', key });
  }

  async mouse(at, button = 'left', hold = 0) {
    for (const type of ['mousePressed', 'mouseReleased']) {
      const buttons = type === 'mouseReleased' ? 0 : button === 'right' ? 2 : 1;
      await this.cdp('Input.dispatchMouseEvent', { type, ...at, button, buttons, clickCount: 1 });
      if (hold && type === 'mousePressed') await sleep(hold);
    }
  }

  // Turns the wheel until a text is in view.
  async scrollTo(text) {
    await until(`"${text}" in view`, async () => {
      const isSeen = await this.evaluate(`[...document.querySelectorAll('flt-semantics')].some((n) => {
        const r = n.getBoundingClientRect();
        return ((n.getAttribute('aria-label') ?? '') + n.textContent).includes(${JSON.stringify(text)})
          && r.height > 0 && r.height < 200 && r.y >= 0 && r.bottom <= innerHeight;
      })`);
      if (isSeen) return true;
      await this.cdp('Input.dispatchMouseEvent', { type: 'mouseWheel', x: 640, y: 400, deltaX: 0, deltaY: 300 });
      await sleep(300);
      return false;
    });
    await sleep(500);
  }

  // Where a text is on the page: near the start of the smallest thing that
  // says it.
  where(text) {
    return until(`"${text}" on the page`, () =>
      this.evaluate(`(() => {
        let best = null;
        for (const n of document.querySelectorAll('flt-semantics, flt-semantics *')) {
          if (!((n.getAttribute('aria-label') ?? '') + n.textContent).includes(${JSON.stringify(text)})) continue;
          const r = n.getBoundingClientRect();
          const size = r.width * r.height;
          if (size > 0 && r.y >= 0 && r.bottom <= innerHeight && (!best || size <= best.size)) {
            best = { size, x: r.x + Math.min(60, r.width / 2), y: r.y + r.height / 2 };
          }
        }
        return best && { x: best.x, y: best.y };
      })()`),
    );
  }

  // Puts the caret into the field of the open chat.
  async composer() {
    await until('the composer', async () => {
      const at = await this.evaluate(`(() => {
        const n = [...document.querySelectorAll('textarea, input')].pop();
        if (!n) return null;
        const r = n.getBoundingClientRect();
        return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
      })()`);
      if (!at) return false;
      await this.mouse(at);
      return this.evaluate(`['TEXTAREA', 'INPUT'].includes(document.activeElement?.tagName)`);
    });
    // The first key would be lost before the page listens to the field.
    await sleep(500);
  }

  async unpair() {
    await this.click('More');
    await this.click('Settings');
    await this.scrollTo('Unpair this browser');
    await this.click('Unpair this browser');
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

const pairedAt = async (tab, addresses) =>
  JSON.stringify((await pairings(tab)).sort()) === JSON.stringify([...addresses].sort());

// 9. The new line drops while the page waits for somebody who types.
async function dropped(tab) {
  await tab.click('Sofia Martinez');
  await tab.composer();
  await tab.press('h');
  const before = (await state()).path;
  const here = await newAddress();
  await until('the page on both lines', async () => {
    await tab.press('a');
    await sleep(500);
    const { pages } = await state();
    return pages[before] === 1 && pages[here] === 1;
  });
  await control('/drop?back=0');
  for (const key of 'lf') {
    await tab.press(key);
    await sleep(700);
  }
  // Longer than the page waits for somebody who types.
  await sleep(14000);
  await tab.shot('9-stayed.png');
  if ((await tab.path()) !== before) await fail('the page left for an address that does not answer');
  if (!(await pagesAt(before, 1))) await fail('the page lost the address that works');
  if (!(await pairings(tab)).includes(before)) await fail('the pairing that works is gone');
  await tab.inbox('the chats while the new line is down');
  await control('/drop?back=1');
  await until('the page to move once the line is back', () => pagesAt(here, 1), 60000);
  // One of an address that ended at once may be there as well.
  await until('the end of the old pairing', async () => {
    const now = await pairings(tab);
    return now.includes(here) && !now.includes(before);
  });
  await tab.click('Konrad Majewski');
  await until('the draft', async () => /Draft: ha+lf/.test((await tab.text()) ?? ''), 8000);
  console.log('ok  the new line drops while somebody types: the page stays, and moves once it is back');
}

// 10. A reply with a quote.
async function quoted(tab) {
  await tab.click('Anna Maven');
  await sleep(1500);
  const message = await tab.where('That does sound promising');
  // Its menu, by a long press.
  await tab.mouse(message, 'left', 900);
  await tab.click('Reply');
  await until('the quote', async () => (await tab.text())?.includes('Replying to Anna'));
  await tab.composer();
  for (const key of 'I agree') await tab.press(key);
  const here = await newAddress();
  await tab.press('!');
  await until('the page to move with the quote', () => pagesAt(here, 1), 60000);
  await tab.inbox('the chats after the move');
  await tab.shot('10-quoted.png');
  if (!(await tab.text())?.includes('Replying to Anna')) await fail('the quote is gone');
  // Send is the button in the lower right corner.
  await tab.mouse(await tab.evaluate(`(() => {
    const at = [...document.querySelectorAll('flt-semantics[role="button"], [flt-tappable]')]
      .map((n) => n.getBoundingClientRect())
      .filter((r) => r.width > 0 && r.width < 100 && r.bottom <= innerHeight)
      .sort((a, b) => b.right + b.bottom - a.right - a.bottom)[0];
    return { x: at.x + at.width / 2, y: at.y + at.height / 2 };
  })()`));
  // The field is empty, and the quote is with the message now.
  await until('the reply in the chat', async () => {
    const text = (await tab.text()) ?? '';
    return !text.includes('Cancel reply') && text.includes('Replying to Anna');
  }, 10000);
  await sleep(500);
  await tab.shot('10-sent.png');
  await tab.click('Konrad Majewski');
  await until('the reply in the list', async () => {
    const text = (await tab.text()) ?? '';
    return text.includes('I agree!') && !text.includes('Draft: I agree!');
  }, 10000);
  console.log('ok  a reply with a quote survives the move and is sent with it');
}

// 11. Unpaired while the move waits.
async function unpaired(tab) {
  const before = (await state()).path;
  await tab.click('Anna Maven');
  const here = await newAddress();
  await until('the pairing at both addresses', async () => {
    const now = await pairings(tab);
    return now.includes(before) && now.includes(here);
  }, 8000);
  await tab.unpair();
  await until('no pairing', async () => (await tab.evaluate('document.readyState')) === 'complete'
    && (await pairedAt(tab, [])), 10000);
  // The phone names the address again every 2 s here.
  await sleep(5000);
  if (!(await pairedAt(tab, []))) await fail('the pairing came back');
  for (const path of [before, here]) {
    await tab.cdp('Page.navigate', { url: 'about:blank' });
    await tab.cdp('Page.navigate', { url: relay + path });
    const shown = await until('the page', async () => {
      const text = (await tab.text()) ?? '';
      return text.includes('Anna Maven') ? 'chats' : text.includes('Connect') ? 'connect' : null;
    });
    if (shown === 'chats') await fail('an unpaired browser shows the chats');
  }
  await tab.shot('11-unpaired.png');
  console.log('ok  unpaired while the move waits: no pairing is left at either address');
}

// 12. Unpaired in one of two windows, of which only one has moved.
async function twotabs(tab) {
  for (const isAtOld of [true, false]) {
    await control('/end');
    await tab.cdp('Page.navigate', { url: 'about:blank' });
    await tab.cdp('Page.navigate', { url: await control('/pair') });
    await tab.inbox('the chats, paired again');
    const before = (await state()).path;
    const moves = await Tab.window(tab, relay + before);
    await moves.inbox('the chats in the other window');
    await until('both windows', () => pagesAt(before, 2));
    // Somebody is busy in the first one all the time.
    const busy = setInterval(() => tab.press('Shift', ''), 1000);
    await tab.press('Shift', '');
    const here = await newAddress();
    await until('one window at each address', async () => {
      const { pages } = await state();
      return pages[before] === 1 && pages[here] === 2
        && (await moves.path()) === here && !(await pairings(tab)).includes(before);
    }, 30000);
    if ((await tab.path()) !== before) await fail('the busy window moved');
    if (!(await pairings(tab)).includes(here)) await fail('no pairing at the new address');
    await (isAtOld ? tab : moves).unpair();
    for (const window of [tab, moves]) {
      await until('a window that notices', async () => {
        const text = (await window.text()) ?? '';
        return text.includes('Connect to your phone') && !text.includes('Anna Maven');
      }, 15000);
    }
    clearInterval(busy);
    await sleep(5000);
    const left = await tab.evaluate(
      `Object.keys(localStorage).filter((k) => /^sennit\\.web\\.(phone|browser)/.test(k)).length`);
    if (left !== 0) await fail('a pairing is left');
    if (Object.keys((await state()).pages).length > 0) await fail('a page is still connected');
    for (const path of [before, here]) {
      await moves.cdp('Page.navigate', { url: 'about:blank' });
      await moves.cdp('Page.navigate', { url: relay + path });
      const shown = await until('the page', async () => {
        const text = (await moves.text()) ?? '';
        return text.includes('Anna Maven') ? 'chats' : text.includes('Connect') ? 'connect' : null;
      });
      if (shown === 'chats') await fail('an unpaired browser shows the chats');
    }
    await tab.shot(isAtOld ? '12-at-old.png' : '12-at-new.png');
    await moves.close();
    console.log(`ok  two windows, unpaired in the one at the ${isAtOld ? 'old' : 'new'} address: both notice, and nothing is left`);
  }
}

// 13. A pairing stays until the one from a link is confirmed.
async function links(tab) {
  const openLink = async (window, url) => {
    await window.cdp('Page.navigate', { url: 'about:blank' });
    await window.cdp('Page.navigate', { url });
  };
  const shows = (window, text) =>
    until(`"${text}"`, async () => (await window.text())?.includes(text), 60000);
  await control('/end');
  await openLink(tab, await control('/pair'));
  await tab.inbox('the chats, paired by a link');
  const { path } = await state();
  const kept = (window = tab) => window.evaluate(`localStorage.getItem('sennit.web.phone${path}')`);
  const another = () =>
    `${relay}${path}#p=${Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url')}&t=token`;
  const first = await kept();
  const other = await Tab.window(tab, relay + path);
  await other.inbox('the chats in the other window');
  await other.evaluate('window.stayed = true');

  for (const url of [another(), `${relay}${path}#p=AAAA&t=token`, `${relay}${path}#p=${'A'.repeat(43)}`]) {
    await openLink(tab, url);
    await tab.inbox('the chats after a link with another key');
    if ((await kept()) !== first) await fail('the pairing was replaced');
    if (await tab.evaluate('location.hash')) await fail('the link is still in the address bar');
  }
  await control('/away?on=1');
  await openLink(tab, another());
  await shows(tab, 'did not answer');
  if ((await kept()) !== first) await fail('the pairing was replaced while the phone is away');
  await tab.cdp('Page.reload');
  await sleep(1000);
  await shows(tab, 'did not answer');
  await control('/away?on=0');
  await tab.inbox('the chats once the phone is back');
  if ((await kept()) !== first) await fail('the pairing was replaced after a reload');
  if (!(await other.evaluate('window.stayed === true'))) await fail('the other window was loaded again');
  await tab.shot('13-kept.png');

  await control('/anew');
  await until('the line', async () => (await state()).connected);
  await control('/away?on=1');
  await openLink(tab, await control('/pair'));
  await shows(tab, 'did not answer');
  if ((await kept()) !== first) await fail('the pairing went before the new one was confirmed');
  await control('/away?on=0');
  await tab.inbox('the chats of the phone that was set up anew');
  const second = await kept();
  if (!second || second === first) await fail('the new pairing was not kept');
  await other.inbox('the other window with the new pairing');

  await tab.evaluate('localStorage.clear()');
  await shows(other, 'Connect to your phone');
  await openLink(tab, another());
  await shows(tab, 'Connect to your phone');
  if (await kept()) await fail('a key was kept that the phone did not prove');
  await openLink(tab, await control('/pair'));
  await tab.inbox('the chats after the first pairing');
  if ((await kept()) !== second) await fail('the first pairing was not kept');
  await other.close();
  console.log('ok  a pairing stays until the one from a link is confirmed');
}

async function done() {
  // It ends before it answers.
  await control('/quit').catch(() => {});
  await sleep(1000);
  await finish(0);
}

// 1. Several tabs.
const tab = await Tab.open(await control('/pair'));
onFail = async () => {
  await tab.shot('failed.png');
  console.error(((await tab.text()) ?? '').slice(0, 1500));
};
await tab.inbox('the chats over the relay');
if (only) {
  await { dropped, quoted, unpaired, twotabs, links }[only](tab);
  await done();
}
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
await tab.composer();
await tab.press('h');
let before = here;
here = await newAddress();
for (const key of 'alf a word') {
  await tab.press(key);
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

await dropped(tab);
await quoted(tab);
await unpaired(tab);
await twotabs(tab);
await links(tab);
await done();
