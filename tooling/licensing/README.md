# The licence service

A build from the release page (`BRAID_EDITION=direct`) unlocks Sennit Pro with
a licence key bought on the web. This directory is the server side of that:
one [n8n](https://n8n.io) workflow, `braid-licensing.workflow.json`.

```
Stripe Payment Link ──checkout.session.completed──▶ POST /webhook/braid/stripe-events
                                                      re-fetch the session from Stripe
                                                      paid, and metadata app=braid?
                                                      mint BRAID-XXXXX-XXXXX-XXXXX-XXXXX
                                                      save the row, email the key

Sennit ──POST /webhook/braid/activate {license, device, platform, action}──▶
                                     {"valid", "status": active|limit|removed|invalid, "devices", "limit"}
Sennit ──POST /webhook/braid/devices  {license, device, action?, id?, name?}──▶ the key's devices
Browser ─GET|POST /webhook/braid/manage  ?t=<token> | email=…──▶ the device page, or a link by email
Old app ─GET /webhook/braid/validate?license=BRAID-…──▶ {"valid": true|false}
```

All but the Stripe webhook go through one chain: **Read request** (one shape
for every path, and the rate limits) → **Find licence** (by key or by the
device page's token) → **Find by email** → **Find devices** → **Decide**
(`decide.js`: what to answer and what to write) → mail management links if
asked → **Forget stale devices** → **Save device** → **Respond**.

### Devices

A key covers five devices (`LIMIT` in `decide.js`). A device is the anonymous
id the app sends: a salted SHA-256 of a random UUID made on first use
(`LicenseDevice` in `apps/weft/lib/services/billing/license_client.dart`, the
same scheme as WSL Manager's). The table `braid-activations` keeps, per key and
device, the platform, a name the owner can change, first and last seen, and
two flags:

- `removed` — the owner took the device off the key, in the app or on the
  device page. Its row stays so its next check (`action: revalidate`) is told
  `removed` and the app pauses Pro there; typing the key in again
  (`action: activate`) brings it back while there is room. Without the row, the
  weekly check would quietly take the place back.
- `grandfathered` — let in past the limit because the key was sold before the
  limit existed (`GRANDFATHER_BEFORE`) and the device checked in before
  `GRANDFATHER_UNTIL`. Those devices keep working after that date; only new
  ones are held to the limit.

A device not seen for 180 days no longer counts, and every request on its key
deletes it. The app asks at launch and about weekly; if no answer comes for 14
days, Pro pauses there until one does. Only a definite `invalid` takes Pro
away for good. An old app that sends the key alone gets the old answer.

### The device page

`/webhook/braid/manage?t=<token>` lists the key's devices with a Remove button.
The token is random, kept in the licence row (`manage_token`), and only ever
sent to the buyer's address: in the licence email, and again by the page's
form, which mails the link to whoever bought with the address typed in (and
answers the same whether or not anyone did).

### Rate limits

`read_request.js` counts requests per IP (120 an hour) and per key (60 an
hour), and the device page's emails per address (3) and per IP (10), in the
workflow's static data. Over a limit the answer is 429, which the app treats
as no answer.

## What it needs

| Thing | Where |
|---|---|
| A data table `braid-licenses` with `email`, `license_key`, `active` (boolean), `plan`, `session_id`, `stripe_id`, `manage_token` | n8n → Data tables |
| A data table `braid-activations` with `license_key`, `device`, `platform`, `name`, `first_seen` (date), `last_seen` (date), `grandfathered` (boolean), `removed` (boolean) | n8n → Data tables |
| A Stripe credential that can read Checkout Sessions | the "Re-fetch session" node |
| An SMTP credential | the "Send licence email" and "Send manage link" nodes |
| A Stripe product with a one-time price and a **Payment Link whose metadata is `app=braid`** | Stripe |
| A Stripe webhook endpoint → `https://<n8n>/webhook/braid/stripe-events`, events `checkout.session.completed` and `checkout.session.async_payment_succeeded` | Stripe → Developers → Webhooks |

The `app=braid` metadata is what tells a Sennit sale from anything else sold
on the same Stripe account. Stripe copies a Payment Link's metadata onto each
session it creates; a session without it gets no licence.

The posted event is not signature-checked. It does not need to be: nothing in
it is used except the session id, and the session is then fetched from Stripe
with our own key. A forged event names a session that does not exist or is
not paid.

## Pointing the app at it

Two build-time values, both set by `release.yml`:

- `BRAID_CHECKOUT_URL` — the Payment Link. Comes from the repository variable
  of the same name; while it is unset, release-page builds are the community
  edition.
- `BRAID_LICENSE_API` — the base of the webhooks. Defaults to
  `https://account.bostrot.com/webhook/braid` in
  `apps/weft/lib/services/billing/license_client.dart`. The licence server
  answers the same paths on `https://n8n.aachen.dev/webhook/braid`, which
  builds before this change call.

## Day to day

- **Refund:** untick `active` on the row. The app locks at its next check.
- **"I'm at the limit and have no old device":** send the device page link
  (`MANAGE_URL?t=<manage_token>`), or delete the key's rows in
  `braid-activations`.
- **Lost key:** look the row up by email and send the key again.
- **A key by hand** (a gift, a tester): add a row with a key of the same
  shape, lower-case, `active` ticked, and any unique `session_id`.

## Changing the code nodes

`build_licence.js`, `compose_email.js`, `read_request.js` and `decide.js` are
the bodies of the Code nodes of the same names ("Build licence", "Compose
licence email", "Read request", "Decide"), verbatim. Edit the file, paste it
into the node, export the workflow over the JSON here, and run:

```bash
node --test tooling/licensing/licence_test.js
```

The last test fails if the files and the workflow have drifted apart.
