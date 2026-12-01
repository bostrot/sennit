// Reads a request to the licence service and counts it against the limits.
//
// This file is the body of the "Read request" Code node in
// braid-licensing.workflow.json, verbatim — licence_test.js fails if the two
// drift. Every webhook but the Stripe one comes through here, so everything
// after it sees one shape whatever the path, method or encoding.
//
// The counters live in the workflow's static data, which n8n saves after
// each production run. Two requests at the same moment can both read the
// old count; a limit that is off by one under a burst is fine for this.

// Requests per hour. The app asks at start and about weekly, so a real user
// never comes near; a script trying keys does.
const LIMITS = {
  ip: 120,
  key: 60,
  // The page that emails a management link: per address asked for, and per
  // IP on top of the general limit.
  mail: 3,
  mailIp: 10,
};
const HOUR = 60 * 60 * 1000;

const OPS = {
  'braid/validate': 'validate',
  'braid/activate': 'activate',
  'braid/devices': 'devices',
  'braid/manage': 'manage',
};

function text(value, max) {
  return String(value ?? '').trim().slice(0, max);
}

function clientIp(headers) {
  const h = headers || {};
  const forwarded = String(h['x-forwarded-for'] || '').split(',')[0].trim();
  return forwarded || String(h['x-real-ip'] || '') || 'unknown';
}

// Counts one request against bucket `id` and says whether it is over
// `limit`. Buckets reset an hour after they start.
function hit(rate, id, limit, now) {
  const bucket = rate[id];
  if (!bucket || bucket.reset <= now) {
    rate[id] = { n: 1, reset: now + HOUR };
    return false;
  }
  bucket.n += 1;
  return bucket.n > limit;
}

function readRequest(hook, store, now) {
  const path = String(hook.webhookUrl || '').replace(/\/+$/, '');
  const op = Object.keys(OPS).find((p) => path.endsWith(p));
  const input = { ...(hook.query || {}), ...(hook.body || {}) };
  const key = text(input.license, 64).toLowerCase();
  const req = {
    op: op ? OPS[op] : 'unknown',
    key,
    device: text(input.device, 64).toLowerCase(),
    platform: text(input.platform, 16).toLowerCase(),
    name: text(input.name, 40),
    action: text(input.action, 16).toLowerCase(),
    id: Number.parseInt(String(input.id ?? ''), 10) || -1,
    token: text(input.t, 64),
    email: text(input.email, 254).toLowerCase(),
    limited: false,
  };

  const rate = (store.rate = store.rate || {});
  for (const id of Object.keys(rate)) if (rate[id].reset <= now) delete rate[id];
  const ip = clientIp(hook.headers);
  let limited = hit(rate, `ip:${ip}`, LIMITS.ip, now);
  if (key) limited = hit(rate, `key:${key}`, LIMITS.key, now) || limited;
  if (req.op === 'manage' && req.email) {
    limited = hit(rate, `mail:${req.email}`, LIMITS.mail, now) || limited;
    limited = hit(rate, `mailip:${ip}`, LIMITS.mailIp, now) || limited;
  }
  req.limited = limited;
  return req;
}

// --- n8n Code node entry point -------------------------------------------
// Present only inside n8n; under `node` this falls through to the export.
if (typeof $input !== 'undefined') {
  const hook = $input.first().json;
  return [{ json: readRequest(hook, $getWorkflowStaticData('global'), Date.now()) }];
}

module.exports = { readRequest, LIMITS };
