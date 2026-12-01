// Run with `node --test tooling/licensing/`.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const { sessionLicence, newKey } = require('./build_licence.js');
const { compose } = require('./compose_email.js');
const { readRequest, LIMITS } = require('./read_request.js');
const { decide, LIMIT, MANAGE_URL } = require('./decide.js');

// What the app accepts; keep in step with `normalizeLicenseKey`.
const KEY = /^BRAID(-[A-HJ-NP-Z2-9]{5}){4}$/;

const session = {
  id: 'cs_test_1',
  customer: 'cus_1',
  customer_details: { email: 'anna@example.org' },
  payment_status: 'paid',
  metadata: { app: 'braid' },
};

test('a new key has the shape the app accepts', () => {
  for (let i = 0; i < 200; i++) assert.match(newKey(), KEY);
});

test('a first delivery mints a key and asks for the email', () => {
  const licence = sessionLicence(session, {});
  assert.match(licence.license_key.toUpperCase(), KEY);
  assert.equal(licence.license_key, licence.license_key.toLowerCase());
  assert.equal(licence.email, 'anna@example.org');
  assert.equal(licence.session_id, 'cs_test_1');
  assert.equal(licence.resent, false);
  assert.equal(compose(licence).skip, false);
});

test('a redelivery keeps the key and sends nothing', () => {
  const first = sessionLicence(session, {});
  const again = sessionLicence(session, { license_key: first.license_key });
  assert.equal(again.license_key, first.license_key);
  assert.equal(again.resent, true);
  assert.equal(compose(again).skip, true);
});

test('a licence gets a management token, and a redelivery keeps it', () => {
  const first = sessionLicence(session, {});
  assert.match(first.manage_token, /^[A-HJ-NP-Z2-9]{32}$/);
  const again = sessionLicence(session, { license_key: first.license_key, manage_token: first.manage_token });
  assert.equal(again.manage_token, first.manage_token);
});

test('the email links the device page with the licence token', () => {
  const mail = compose({ license_key: 'braid-aaaaa-bbbbb-ccccc-ddddd', email: 'a@example.org', manage_token: 'TOKEN' });
  assert.ok(mail.html.includes(`${MANAGE_URL}?t=TOKEN`));
  assert.ok(mail.text.includes(`${MANAGE_URL}?t=TOKEN`));
});

test('the email shows the key upper-cased, escaped, in both parts', () => {
  const mail = compose({ license_key: 'braid-aaaaa-bbbbb-ccccc-ddddd', email: ' a@example.org ' });
  assert.equal(mail.to, 'a@example.org');
  assert.ok(mail.html.includes('BRAID-AAAAA-BBBBB-CCCCC-DDDDD'));
  assert.ok(mail.text.includes('BRAID-AAAAA-BBBBB-CCCCC-DDDDD'));
  assert.equal(compose({ license_key: 'x', email: '' }).skip, true);
});

test('the workflow carries these files verbatim', () => {
  const workflow = JSON.parse(
    fs.readFileSync(path.join(__dirname, 'braid-licensing.workflow.json'), 'utf8'),
  );
  const code = (name) => workflow.nodes.find((n) => n.name === name).parameters.jsCode;
  const file = (name) => fs.readFileSync(path.join(__dirname, name), 'utf8');
  assert.equal(code('Build licence'), file('build_licence.js'));
  assert.equal(code('Compose licence email'), file('compose_email.js'));
  assert.equal(code('Read request'), file('read_request.js'));
  assert.equal(code('Decide'), file('decide.js'));
});

// --- devices ---------------------------------------------------------------

const NOW = Date.parse('2027-06-01T12:00:00Z');
const DAY = 24 * 60 * 60 * 1000;
const LICENCE = 'braid-aaaaa-bbbbb-ccccc-ddddd';
const licence = { id: 7, license_key: LICENCE, active: true, email: 'a@example.org', manage_token: 'T0KEN', createdAt: '2027-01-10T00:00:00.000Z' };
const device = (n) => n.toString(16).padStart(64, '0');
let nextId = 100;
const row = (n, extra = {}) => ({
  id: nextId++, license_key: LICENCE, device: device(n), platform: 'linux', name: `PC ${n}`,
  first_seen: new Date(NOW - 30 * DAY).toISOString(), last_seen: new Date(NOW - DAY).toISOString(),
  ...extra,
});
const ask = (op, extra = {}) => ({ op, key: LICENCE, device: '', platform: '', name: '', action: '', id: -1, token: '', email: '', limited: false, ...extra });
const body = (d) => JSON.parse(d.respond.body);

test('an old app sending only the key keeps its answer', () => {
  const d = decide(ask('validate'), licence, [], [], NOW);
  assert.deepEqual(body(d), { valid: true });
  assert.equal(d.save, null);
  assert.deepEqual(body(decide(ask('validate'), {}, [], [], NOW)), { valid: false });
});

test('a new device on a licence with room is activated', () => {
  const rows = [row(1), row(2)];
  const d = decide(ask('activate', { device: device(9), platform: 'macos', name: 'MacBook' }), licence, [], rows, NOW);
  assert.deepEqual(body(d), { valid: true, status: 'active', devices: 3, limit: LIMIT });
  assert.equal(d.save.device, device(9));
  assert.equal(d.save.name, 'MacBook');
  assert.equal(d.save.removed, false);
});

test('a known device is re-confirmed and keeps its name', () => {
  const rows = [row(1, { name: 'Work laptop' })];
  const d = decide(ask('validate', { device: device(1), name: 'linux-box' }), licence, [], rows, NOW);
  assert.equal(body(d).status, 'active');
  assert.equal(d.save.id, rows[0].id);
  assert.equal(d.save.name, 'Work laptop');
  assert.equal(d.save.last_seen, new Date(NOW).toISOString());
});

test('a sixth device is turned away, the five keep working', () => {
  const rows = [1, 2, 3, 4, 5].map((n) => row(n));
  const sixth = decide(ask('activate', { device: device(6) }), licence, [], rows, NOW);
  assert.deepEqual(body(sixth), { valid: false, status: 'limit', devices: 5, limit: 5, manage: MANAGE_URL });
  assert.equal(sixth.save, null);
  assert.equal(body(decide(ask('validate', { device: device(3) }), licence, [], rows, NOW)).status, 'active');
});

test('devices not seen for half a year no longer count and are forgotten', () => {
  const rows = [1, 2, 3, 4].map((n) => row(n)).concat(row(5, { last_seen: new Date(NOW - 181 * DAY).toISOString() }));
  const d = decide(ask('activate', { device: device(6) }), licence, [], rows, NOW);
  assert.equal(body(d).status, 'active');
  assert.equal(d.forgetKey, LICENCE);
  assert.equal(d.forgetBefore, new Date(NOW - 180 * DAY).toISOString());
});

test('removing a device frees its place, and its next check is told', () => {
  const rows = [1, 2, 3, 4, 5].map((n) => row(n));
  const gone = rows[1];
  const d = decide(ask('devices', { action: 'remove', id: gone.id, device: device(1) }), licence, [], rows, NOW);
  assert.equal(d.save.id, gone.id);
  assert.equal(d.save.removed, true);
  const listed = body(d).devices;
  assert.equal(listed.length, 4);
  assert.ok(listed.find((x) => x.current));
  assert.ok(!listed.find((x) => x.id === gone.id));

  const after = rows.map((r) => (r.id === gone.id ? d.save : r));
  assert.equal(body(decide(ask('activate', { device: device(6) }), licence, [], after, NOW)).status, 'active');
  assert.deepEqual(body(decide(ask('validate', { device: device(2) }), licence, [], after, NOW)), { valid: false, status: 'removed', limit: 5 });
  assert.equal(body(decide(ask('activate', { device: device(2), action: 'revalidate' }), licence, [], after, NOW)).status, 'removed');
  // Typing the key in again brings it back while there is room.
  const back = decide(ask('activate', { device: device(2) }), licence, [], after, NOW);
  assert.equal(body(back).status, 'active');
  assert.equal(back.save.id, gone.id);
  assert.equal(back.save.removed, false);
});

test('a device can be renamed', () => {
  const rows = [row(1)];
  const d = decide(ask('devices', { action: 'rename', id: rows[0].id, name: 'Kitchen tablet' }), licence, [], rows, NOW);
  assert.equal(d.save.name, 'Kitchen tablet');
  assert.equal(body(d).devices[0].name, 'Kitchen tablet');
});

test('a key sold before the limit lets every device in until the cut-off', () => {
  const old = { ...licence, createdAt: '2026-11-26T10:16:16.825Z' };
  const rows = [1, 2, 3, 4, 5, 6].map((n) => row(n));
  const before = Date.parse('2027-01-15T00:00:00Z');
  const fresh = rows.map((r) => ({ ...r, last_seen: new Date(before - DAY).toISOString() }));
  const seventh = decide(ask('validate', { device: device(7) }), old, [], fresh, before);
  assert.equal(body(seventh).status, 'active');
  assert.equal(seventh.save.grandfathered, true);
  // After it, the ones it let in keep working; a new one is turned away.
  assert.equal(body(decide(ask('validate', { device: device(6) }), old, [], rows, NOW)).status, 'active');
  assert.equal(body(decide(ask('activate', { device: device(8) }), old, [], rows, NOW)).status, 'limit');
  // A key sold after the limit never gets this.
  assert.equal(body(decide(ask('validate', { device: device(7) }), licence, [], fresh, before)).status, 'limit');
});

test('a refunded key is invalid with or without a device', () => {
  const off = { ...licence, active: false };
  assert.deepEqual(body(decide(ask('activate', { device: device(1) }), off, [], [], NOW)), { valid: false, status: 'invalid' });
  assert.deepEqual(body(decide(ask('devices'), off, [], [], NOW)), { valid: false, status: 'invalid' });
});

test('a malformed device id is refused', () => {
  assert.equal(decide(ask('activate', { device: 'abc' }), licence, [], [], NOW).respond.status, 400);
});

test('too many requests from one place are refused', () => {
  const store = {};
  const hook = (n) => ({ webhookUrl: 'https://n8n.example/webhook/braid/activate', headers: { 'x-forwarded-for': '203.0.113.9, 10.0.0.1' }, body: { license: `braid-${n}` } });
  let limited = false;
  for (let i = 0; i < LIMITS.ip; i++) limited = readRequest(hook(i), store, NOW).limited || limited;
  assert.equal(limited, false);
  const over = readRequest(hook('x'), store, NOW);
  assert.equal(over.limited, true);
  assert.equal(decide(over, licence, [], [], NOW).respond.status, 429);
  // An hour later the counter starts again.
  assert.equal(readRequest(hook('y'), store, NOW + 60 * 60 * 1000 + 1).limited, false);
});

test('one key asked too often is refused from anywhere', () => {
  const store = {};
  let last;
  for (let i = 0; i <= LIMITS.key; i++) {
    last = readRequest({ webhookUrl: '/webhook/braid/validate', headers: { 'x-forwarded-for': `198.51.100.${i}` }, query: { license: LICENCE } }, store, NOW);
  }
  assert.equal(last.limited, true);
});

test('the request is read the same from a query or a JSON body', () => {
  const q = readRequest({ webhookUrl: '/webhook/braid/validate', query: { license: ' BRAID-AAAAA-BBBBB-CCCCC-DDDDD ' } }, {}, NOW);
  assert.equal(q.op, 'validate');
  assert.equal(q.key, LICENCE);
  const b = readRequest({ webhookUrl: '/webhook/braid/devices', body: { license: LICENCE, action: 'remove', id: '12', device: device(1).toUpperCase() } }, {}, NOW);
  assert.equal(b.op, 'devices');
  assert.equal(b.id, 12);
  assert.equal(b.device, device(1));
});

test('the device page opens only with the licence token', () => {
  const rows = [row(1, { name: '<script>' }), row(2)];
  const page = decide(ask('manage', { key: '', token: 'T0KEN' }), licence, [], rows, NOW);
  assert.equal(page.respond.status, 200);
  assert.match(page.respond.type, /text\/html/);
  assert.ok(page.respond.body.includes('2 of 5'));
  assert.ok(page.respond.body.includes('&lt;script&gt;'));
  assert.ok(!page.respond.body.includes(LICENCE.toUpperCase()));
  const wrong = decide(ask('manage', { key: '', token: 'nope' }), { ...licence, manage_token: 'other' }, [], rows, NOW);
  assert.ok(wrong.respond.body.includes('does not work'));
  assert.ok(!wrong.respond.body.includes('PC 2'));
});

test('the device page removes a device', () => {
  const rows = [row(1), row(2)];
  const d = decide(ask('manage', { key: '', token: 'T0KEN', action: 'remove', id: rows[0].id }), licence, [], rows, NOW);
  assert.equal(d.save.id, rows[0].id);
  assert.equal(d.save.removed, true);
  assert.ok(d.respond.body.includes('1 of 5'));
});

test('asking for a link mails the buyer, and answers strangers the same', () => {
  const noToken = { ...licence, manage_token: '' };
  const d = decide(ask('manage', { key: '', email: 'a@example.org' }), {}, [noToken], [], NOW);
  assert.equal(d.mail.length, 1);
  assert.equal(d.mail[0].to, 'a@example.org');
  assert.match(d.mail[0].manage_token, /^[A-HJ-NP-Z2-9]{32}$/);
  assert.ok(d.mail[0].text.includes(`${MANAGE_URL}?t=${d.mail[0].manage_token}`));
  const stranger = decide(ask('manage', { key: '', email: 'b@example.org' }), {}, [], [], NOW);
  assert.equal(stranger.mail.length, 0);
  assert.equal(stranger.respond.body, d.respond.body);
});
