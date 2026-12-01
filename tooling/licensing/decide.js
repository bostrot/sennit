// Decides what a request to the licence service gets, and what to write.
//
// This file is the body of the "Decide" Code node in
// braid-licensing.workflow.json, verbatim — licence_test.js fails if the two
// drift. The nodes before it read the request (Read request), the licence it
// names by key or by management link (Find licence), the licences bought
// with an email address (Find by email) and the devices on the licence (Find
// devices). The nodes after it carry out what this returns: forget devices
// not seen for half a year, save one, email management links, and answer.
//
// A removed device keeps its row, marked `removed`, so its next check is
// told so and the app asks for the key again; typing the key in takes a
// free place as any new device does. Deleting the row instead would let the
// device's next weekly check quietly take its place back.
//
// A licence covers up to LIMIT devices. A device is an anonymous id the app
// makes up on first run (see `LicenseDevice` in
// apps/weft/lib/services/billing/license_client.dart) — a salted hash, never
// anything that names the person or the machine.

const LIMIT = 5;
const STALE_DAYS = 180;
const DAY = 24 * 60 * 60 * 1000;

// Keys sold before the limit existed: every device that checks in before
// GRANDFATHER_UNTIL is let in, even past the limit, so nobody who already
// uses more than five loses one. After that only new devices are held to it.
const GRANDFATHER_BEFORE = Date.parse('2026-12-01T21:00:00Z');
const GRANDFATHER_UNTIL = Date.parse('2027-03-01T00:00:00Z');

const MANAGE_URL = 'https://n8n.aachen.dev/webhook/braid/manage';
const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

function randomToken(n) {
  let bytes = null;
  try {
    bytes = globalThis.crypto.getRandomValues(new Uint8Array(n));
  } catch (e) {
    bytes = null;
  }
  let out = '';
  for (let i = 0; i < n; i++) {
    const v = bytes ? bytes[i] : Math.floor(Math.random() * 256);
    out += ALPHABET[v % ALPHABET.length];
  }
  return out;
}

function manageLink(token) {
  return `${MANAGE_URL}?t=${encodeURIComponent(token)}`;
}

function isActive(licence) {
  return !!(licence && licence.license_key) &&
    (licence.active === true || licence.active === 'true');
}

function time(value) {
  const t = Date.parse(String(value || ''));
  return Number.isNaN(t) ? 0 : t;
}

function grandfathered(licence, now) {
  return time(licence.createdAt) > 0 &&
    time(licence.createdAt) < GRANDFATHER_BEFORE &&
    now < GRANDFATHER_UNTIL;
}

function removed(row) {
  return row.removed === true || row.removed === 'true';
}

// The rows that still mean something: on this licence, and seen in the last
// half year.
function recentRows(licence, rows, now) {
  const since = now - STALE_DAYS * DAY;
  return rows.filter((r) => r && r.id && r.license_key === licence.license_key &&
    time(r.last_seen) >= since);
}

// The devices that count against the limit.
function liveDevices(licence, rows, now) {
  return recentRows(licence, rows, now).filter((r) => !removed(r));
}

function deviceView(row, current) {
  return {
    id: row.id,
    name: row.name || '',
    platform: row.platform || '',
    first_seen: row.first_seen,
    last_seen: row.last_seen,
    current: !!current && row.device === current,
  };
}

const PLATFORMS = ['android', 'ios', 'macos', 'windows', 'linux', 'web'];

function json(status, body) {
  return { status, type: 'application/json', body: JSON.stringify(body) };
}

// --- the app's API ---------------------------------------------------------

function api(req, licence, rows, now) {
  const out = { save: null };
  if (req.limited) return { ...out, respond: json(429, { status: 'rate_limited' }) };
  if (req.op === 'validate' && !req.device) {
    // What the app sent before devices were counted, and what versions from
    // then still send: the key alone. They keep working.
    return { ...out, respond: json(200, { valid: isActive(licence) }) };
  }
  if (!isActive(licence)) {
    return { ...out, respond: json(200, { valid: false, status: 'invalid' }) };
  }
  const live = liveDevices(licence, rows, now);
  const stamp = new Date(now).toISOString();

  if (req.op === 'validate' || req.op === 'activate') {
    if (!/^[0-9a-f]{64}$/.test(req.device)) {
      return { ...out, respond: json(400, { status: 'bad_request' }) };
    }
    const platform = PLATFORMS.includes(req.platform) ? req.platform : '';
    const known = recentRows(licence, rows, now).find((r) => r.device === req.device);
    // The app's regular check, as opposed to someone typing the key in. The
    // action names are WSL Manager's, whose licence service works the same.
    const check = req.action === 'revalidate' ||
      (req.op === 'validate' && req.action !== 'activate');
    if (known && removed(known) && check) {
      // Removed by the owner. Only typing the key in again brings it back.
      return { ...out, respond: json(200, { valid: false, status: 'removed', limit: LIMIT }) };
    }
    const mine = known && !removed(known) ? known : null;
    if (mine) {
      return {
        ...out,
        save: { ...mine, platform: platform || mine.platform, last_seen: stamp },
        respond: json(200, { valid: true, status: 'active', devices: live.length, limit: LIMIT }),
      };
    }
    const over = live.length >= LIMIT;
    if (over && !grandfathered(licence, now)) {
      return {
        ...out,
        respond: json(200, {
          valid: false, status: 'limit', devices: live.length, limit: LIMIT,
          manage: MANAGE_URL,
        }),
      };
    }
    return {
      ...out,
      save: {
        ...(known || {}),
        license_key: licence.license_key,
        device: req.device,
        platform,
        name: req.name || (known && known.name) || '',
        first_seen: stamp,
        last_seen: stamp,
        grandfathered: over,
        removed: false,
      },
      respond: json(200, {
        valid: true, status: 'active', devices: live.length + 1, limit: LIMIT,
      }),
    };
  }

  if (req.op === 'devices') {
    const target = live.find((r) => r.id === req.id);
    let shown = live;
    if (req.action === 'remove' && target) {
      out.save = { ...target, removed: true };
      shown = live.filter((r) => r !== target);
    } else if (req.action === 'rename' && target && req.name) {
      out.save = { ...target, name: req.name };
      shown = live.map((r) => (r === target ? out.save : r));
    }
    return {
      ...out,
      respond: json(200, {
        valid: true,
        status: 'active',
        limit: LIMIT,
        devices: shown.map((r) => deviceView(r, req.device)),
      }),
    };
  }
  return { ...out, respond: json(404, { status: 'not_found' }) };
}

// --- the management page -------------------------------------------------

function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

const PLATFORM_NAMES = {
  android: 'Android', ios: 'iPhone or iPad', macos: 'Mac', windows: 'Windows',
  linux: 'Linux', web: 'Web',
};

function page(title, body) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${esc(title)}</title>
<style>
  body{margin:0;background:#f3f4f6;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;color:#111827}
  main{max-width:560px;margin:32px auto;padding:28px 24px;background:#fff;border:1px solid #e5e7eb;border-radius:16px}
  h1{margin:0 0 12px;font-size:24px;font-weight:600}
  p{font-size:15px;line-height:1.6;color:#4b5563}
  ul{list-style:none;padding:0;margin:20px 0}
  li{display:flex;align-items:center;gap:12px;padding:12px 0;border-top:1px solid #e5e7eb}
  li div{flex:1;min-width:0}
  small{color:#6b7280}
  button{font:inherit;padding:8px 14px;border-radius:8px;border:1px solid #d1d5db;background:#fff;cursor:pointer}
  button.primary{background:#4f46e5;border-color:#4f46e5;color:#fff}
  input{font:inherit;width:100%;box-sizing:border-box;padding:10px 12px;margin:8px 0 12px;border:1px solid #d1d5db;border-radius:8px}
  .note{padding:10px 14px;border-radius:8px;background:#eef2ff;color:#3730a3}
  @media (prefers-color-scheme:dark){
    body{background:#111827;color:#f9fafb} main{background:#1f2937;border-color:#374151}
    p,small{color:#d1d5db} li{border-color:#374151} button{background:#374151;color:#f9fafb;border-color:#4b5563}
    input{background:#111827;color:#f9fafb;border-color:#4b5563} .note{background:#312e81;color:#e0e7ff}
  }
</style>
</head>
<body><main>
<p style="margin:0 0 16px;font-weight:600;color:#6b7280">Sennit</p>
${body}
</main></body>
</html>`;
}

function htmlResponse(status, title, body) {
  return { status, type: 'text/html; charset=utf-8', body: page(title, body) };
}

function askForEmail(note) {
  return htmlResponse(200, 'Manage your Sennit Pro devices', `
<h1>Manage your devices</h1>
${note ? `<p class="note">${esc(note)}</p>` : ''}
<p>Enter the email address you bought Sennit Pro with. We send a link to that address that lets you see and remove the devices your licence is used on.</p>
<form method="post">
  <label for="email">Email address</label>
  <input id="email" name="email" type="email" autocomplete="email" required>
  <button class="primary" type="submit">Send me a link</button>
</form>`);
}

function deviceList(licence, live, token, note, now) {
  const items = live
    .slice()
    .sort((a, b) => time(b.last_seen) - time(a.last_seen))
    .map((r) => {
      const days = Math.floor((now - time(r.last_seen)) / DAY);
      const seen = days <= 0 ? 'today' : days === 1 ? 'yesterday' : `${days} days ago`;
      const label = r.name || PLATFORM_NAMES[r.platform] || 'A device';
      const kind = PLATFORM_NAMES[r.platform] || '';
      return `<li><div><strong>${esc(label)}</strong><br><small>${esc(kind ? `${kind} · ` : '')}last seen ${esc(seen)}</small></div>
<form method="post"><input type="hidden" name="t" value="${esc(token)}"><input type="hidden" name="action" value="remove"><input type="hidden" name="id" value="${esc(r.id)}"><button type="submit">Remove</button></form></li>`;
    })
    .join('\n');
  const key = String(licence.license_key || '').toUpperCase();
  return htmlResponse(200, 'Your Sennit Pro devices', `
<h1>Your devices</h1>
${note ? `<p class="note">${esc(note)}</p>` : ''}
<p>Licence ${esc(key.slice(0, 11))}… is in use on <strong>${live.length} of ${LIMIT}</strong> devices.</p>
${live.length ? `<ul>${items}</ul>` : '<p>No device uses it right now.</p>'}
<p><small>Removing a device frees its place, and Sennit there asks for the key again. Devices not seen for ${STALE_DAYS} days are freed on their own.</small></p>`);
}

function manage(req, licence, emailLicences, rows, now) {
  const out = { save: null, mail: [] };
  if (req.limited) {
    return { ...out, respond: htmlResponse(429, 'Too many requests', '<h1>Too many requests</h1><p>Please try again in an hour.</p>') };
  }
  // A management link: the token is the only thing that opens the list.
  if (req.token) {
    if (!isActive(licence) || licence.manage_token !== req.token) {
      return { ...out, respond: askForEmail('That link does not work any more. Ask for a new one below.') };
    }
    const live = liveDevices(licence, rows, now);
    const target = live.find((r) => r.id === req.id);
    if (req.action === 'remove' && target) {
      out.save = { ...target, removed: true };
      const left = live.filter((r) => r !== target);
      const name = target.name || PLATFORM_NAMES[target.platform] || 'The device';
      return { ...out, respond: deviceList(licence, left, req.token, `${name} was removed.`, now) };
    }
    return { ...out, respond: deviceList(licence, live, req.token, '', now) };
  }
  if (req.email) {
    // The same answer whether or not the address bought anything, so the
    // page does not tell strangers who the customers are.
    for (const l of emailLicences) {
      if (!isActive(l) || !l.id || String(l.email || '').trim().toLowerCase() !== req.email) continue;
      const token = l.manage_token || randomToken(32);
      out.mail.push({ id: l.id, to: String(l.email).trim(), manage_token: token, ...manageEmail(l, token) });
    }
    return {
      ...out,
      respond: htmlResponse(200, 'Check your email', `
<h1>Check your email</h1>
<p>If a Sennit Pro licence was bought with that address, a link to manage its devices is on its way. It can take a few minutes; look in the spam folder too.</p>`),
    };
  }
  return { ...out, respond: askForEmail('') };
}

function manageEmail(licence, token) {
  const link = manageLink(token);
  const key = String(licence.license_key || '').toUpperCase().slice(0, 11);
  return {
    subject: 'Manage your Sennit Pro devices',
    text: [
      `Here is the link to the devices your Sennit Pro licence (${key}…) is used on:`,
      '',
      link,
      '',
      'Anyone with this link can remove devices from your licence, so keep it to yourself.',
      'You did not ask for it? Then nothing changes; you can ignore this email.',
    ].join('\n'),
    html: `<!doctype html><html lang="en"><body style="margin:0;padding:32px 16px;background:#f3f4f6;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;color:#111827;">
<div style="max-width:560px;margin:0 auto;background:#ffffff;border:1px solid #e5e7eb;border-radius:16px;padding:28px 32px;">
<p style="margin:0 0 16px 0;font-size:18px;font-weight:600;">Sennit</p>
<p style="font-size:16px;line-height:1.6;color:#4b5563;">Here is the link to the devices your Sennit Pro licence (${esc(key)}…) is used on:</p>
<p style="margin:20px 0;"><a href="${esc(link)}" style="display:inline-block;padding:12px 20px;border-radius:10px;background:#4f46e5;color:#ffffff;text-decoration:none;font-weight:600;">Manage your devices</a></p>
<p style="font-size:13px;line-height:1.6;color:#6b7280;">Anyone with this link can remove devices from your licence, so keep it to yourself. You did not ask for it? Then nothing changes; you can ignore this email.</p>
</div></body></html>`,
  };
}

function decide(req, licence, emailLicences, rows, now) {
  const result = req.op === 'manage'
    ? manage(req, licence || {}, emailLicences || [], rows || [], now)
    : { mail: [], ...api(req, licence || {}, rows || [], now) };
  return {
    ...result,
    // Every request on a known licence also forgets its stale devices.
    forgetKey: (licence && licence.license_key) || '-',
    forgetBefore: new Date(now - STALE_DAYS * DAY).toISOString(),
  };
}

// --- n8n Code node entry point -------------------------------------------
// Present only inside n8n; under `node` this falls through to the export.
if (typeof $input !== 'undefined') {
  const rows = (nodeName) => $(nodeName).all().map((i) => i.json).filter((r) => r && r.id);
  const req = $('Read request').first().json;
  const licence = rows('Find licence')[0] || {};
  return [{ json: decide(req, licence, rows('Find by email'), rows('Find devices'), Date.now()) }];
}

module.exports = { decide, LIMIT, STALE_DAYS, GRANDFATHER_BEFORE, GRANDFATHER_UNTIL, MANAGE_URL, manageLink };
