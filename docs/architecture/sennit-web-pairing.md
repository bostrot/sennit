---
type: architecture
title: Sennit Web pairing
created: 2026-12-21
tags:
  - sennit-web
  - e2ee
  - pairing
related:
  - '[[Multi-Device]]'
---

# Sennit Web pairing

Sennit Web is the app in a browser, served by the phone: the phone runs a
small web server on the local network (Settings → Account → Sennit Web, off until
switched on, only while the app runs) and the browser gets the page and then
everything else from it. This note covers how a browser becomes trusted and
how it talks to the phone afterwards.

There are two ways to pair:

- **Connect** (new): open the address the phone shows, e.g.
  `http://192.168.1.20:8787`, select Connect, and pick the number the page
  shows on the phone. Number matching, below.
- **QR code**: scan the code from the phone's Sennit Web screen. The QR
  address carries the phone's public key and a one-time token in the URL
  fragment. Still the way to pair through the relay.
  The page keeps the key once the phone has proved it (`PhoneLinks`,
  `phone_link.dart`). Until then a pairing that is already kept stays, and is
  used when the link does not work.

## Threat model

Protected against:

- **Anyone else on the network** (Wi-Fi neighbours, a café LAN): they see
  only ciphertext. Everything after the page load is encrypted at the
  application layer, because the page is plain HTTP.
- **Wrong-device pairing**: a stranger pressing Connect on their own laptop
  makes the phone ask, but the number they see is not the one on the user's
  screen, and the phone names the browser and its address.
- **Key substitution in between** (someone answering in the phone's place
  on that address, a rogue relay or tunnel): each side ends up with a
  different six-digit code; a match is a one-in-a-million chance per attempt,
  and every attempt needs the user to pick on the phone.
- **Replay** of a recorded pairing or session: fresh ephemeral keys and
  nonces on both sides every time, tokens good once, counter nonces on the
  channel.
- **Stolen pairing token**: it is bound to the key of the browser it was
  handed to and only lets that key prove itself in the handshake.

Not protected against (stated so nobody assumes otherwise):

- **An active attacker on the LAN who rewrites the page itself.** Plain
  HTTP gives the page no integrity: whoever can intercept and alter the
  traffic between the browser and the phone (ARP spoofing on the same
  Wi-Fi, a hostile router) can serve different JavaScript, which can then
  show any number. Number matching cannot fix that, because the code doing
  the matching is what is replaced. HTTPS would, but only with a certificate
  the browser trusts, which a phone on a private address cannot get; a
  self-signed one trains people to click through a warning and gives no
  integrity unless they check its fingerprint, which is exactly the
  comparison number matching already asks for. On a network that is not
  yours, use the QR code over the relay, or do not use Sennit Web there.
- **A compromised browser or computer.** The paired browser holds its key
  in the page's storage; malware there can use it. Revoke it in Settings →
  Account → Sennit Web → Paired browsers.
- **Someone who has the unlocked phone**, who can pair anything.

## Protocol

Both sides use X25519, SHA-256, HKDF-SHA-256 and ChaCha20-Poly1305
(`packages/weft_remote/lib/src/number_pairing.dart`).

```
→ s_b, e_b, H(s_b ‖ e_b ‖ n_b), name     browser: static + ephemeral key, commitment
← s_p, e_p, n_p                           phone: static + ephemeral key, nonce
→ n_b                                     browser opens its commitment
  T    = H(proto ‖ s_b ‖ e_b ‖ commit ‖ s_p ‖ e_p ‖ n_p ‖ n_b)
  code = H("sas" ‖ T) mod 10^6            shown as "581 568"
  phone: checks the commitment, offers code + 3 random decoys
  user:  picks the number the browser shows ("None of these" / "Don't connect")
← {token, phone name} under k             k = HKDF(HKDF(T, DH(e_b,e_p)), DH(s_b,s_p))
  or {error: mismatch | declined | timeout | busy | unavailable}
```

Then the browser opens a new WebSocket and runs the existing handshake
(below) with the phone's key it just matched and the token. The phone adds
the browser to its paired list only once the first encrypted frame from it
decrypts, which proves the browser holds the private key it paired.

Why each part:

- **The commitment** stops a party in between from steering the code. It
  has to fix its own values to the phone before it learns the browser's
  nonce, and its values to the browser before the browser reveals it; both
  codes are then uniformly random to it. This is Bluetooth's numeric
  comparison and ZRTP's short authentication string.
- **Six digits** give the same odds as Bluetooth pairing. Shown as two groups
  of three, they are easy to compare and to find among four.
- **Selecting rather than typing**: the phone offers the code among three
  random decoys. Picking a decoy is a refusal, and so are "None of these" and
  "Don't connect". The browser shows only its own code, so the person cannot
  confirm without looking at both screens.
- **The token under `ee` and `ss`**: forward secrecy from the ephemeral keys,
  and only the browser holding `s_b` can read it.
- **One question at a time**, a 15 s limit per step and 2 minutes for the
  user; a second Connect while the phone is asking gets "busy". The prompt
  closes when the browser leaves, and its numbers can be selected only after
  0.7 s. After a request that came to nothing the phone pauses
  (`PairingGuard`): `{error: busy, wait: seconds}`.
  It also answers 5 requests a minute from one address, 12 in all. The
  prompt shows the browser and system (`browserNameOf`), and when many
  requests make others wait, Settings → Account → Sennit Web says so. Wrong picks on
  the phone also lead to the pause, but do not count as many requests.
- **Only from the page the phone serves**, opened under an IP address or a
  name of the local network; under any other name the answer is
  "unavailable" and the QR code is the way. Browsers already paired connect
  under any name.
- **Not over the relay**: on the relay anyone who knows the address could
  make the phone ask. Pairing there stays with the QR code, which carries
  the phone's key directly.

### The channel

`SecureChannel` in `weft_remote` (unchanged by this): a Noise IK-style
handshake with the phone's static key known to the browser,

```
→ e, es, s, ss, {token?, name}
← e, ee, se, {ok, name}
```

then ChaCha20-Poly1305 per direction with a 64-bit counter nonce over binary
WebSocket frames. A frame that does not decrypt under the next counter
closes the connection, so frames cannot be replayed, reordered, dropped
without notice or moved between directions. A browser paired once reconnects
with this handshake alone; revoking it on the phone ends its sessions and
refuses its key from then on.

### One key in two places

All tabs of a browser share the storage that holds its key. When two
connections with one key are open, the phone (`OneBrowserCheck`) hands one page
a random note to leave in that storage and asks the others whether they find
it. The page also tells its other tabs through a `BroadcastChannel`; either way
of finding it counts.

- Found: one browser. Several tabs, a reload, another address or a line that
  came back all look like this. The home network and the relay are two
  addresses, so there a browser has two keys and is never compared with itself.
- Not found, by a page that did answer, three times in about half a minute:
  two places. Settings → Account → Sennit Web says so under that browser, with a button
  to unpair it and one to keep it, and the icon in the inbox gets a dot.
  Nothing is disconnected or removed.
- No answer: not known, and nothing is said. That is so for a page that is
  asleep or gone, or was opened before this version, and for a browser whose
  storage was cleared.

So the note only appears when both are open and answering at the same time.
Two profiles made from one copy, for example on a new computer set up from the
old one, are two places as well; that is what the second button is for.

### A new address on the relay

The phone's address on a relay comes from a secret it makes up itself, so a new
secret is a new address and the relay needs to know nothing of it. Settings →
Sennit Web → New address (`RelayLines`):

1. The phone opens a line with the new secret. When the relay does not answer
   within 20 s, nothing changes.
2. It keeps the new secret, and the old one with the time until which it still
   works: 7 days, or not at all. The old one is written first, so that an app
   that ends in between comes back with the old address or with both.
3. Only then it tells the pages at the old address, `address.move {path}`, over
   their encrypted connections: those that are paired and have proved their key,
   when they connect and once a minute, and only while the new line is up.

The page (`PageAddresses`, `phone_connection_web.dart`) takes a path only, in
the form of a relay address, so it stays on the website it came from. It copies
its pairing there and leaves a note at the old address where the phone went. It
then connects at the new address, waits until nothing is on its way to the phone
and nobody has typed or clicked for 10 s, and goes over without loading again:
the phone serves the same files at each of its addresses. Right before that it
asks whether the phone still answers on the new line (`mayLeave`,
`page_move.dart`). The old pairing goes once the page has taken the new line.
When the new address does not answer, or no longer, the page stays, and the
phone tells it again. "Unpair this browser" removes the pairing at every address
of the phone, whichever of them the tab is at. The other tabs see that in the
storage and go to the connect screen; none writes the pairing again. The other
tabs, and a page opened at the old address later, find the note and try the new
address first. For one key in two places, the tabs of a browser find each other
at all addresses of the phone.

What happens to the others:

- A browser that is closed the whole time needs a new QR code.
- A removed browser is refused before it is told anything.
- A page loaded from an earlier version answers that it does not know the
  question. It goes on working at the old address, and Settings → Sennit Web
  says under that browser what to do.
- Browsers paired on the home network have another address and another pairing,
  and hear nothing.

Only one old address is kept. A second new address ends the one before the last,
after 15 s in which its pages hear of the newest. All relays use the same
secret, and the old address is kept for the relay in use, so on another relay
the address before ends at once.

The 7 days go by the clock of the phone, which is looked at once a minute. When
it is set back, the end goes back by as much, so that what is left never gets
longer; the time is kept once an hour to notice it after a restart too. A clock
that jumps ahead ends the old address early.

### Limits

Until a browser has proved its key, the phone takes 16 KB from it and waits
15 s for each step. Web requests are limited the same way (`LimitedListener`):
16 KB each, 15 to 30 s to arrive and 15 s more for a body.

A connection on the network is an open file, and some systems allow an app 256
of them. So web requests and browsers share 128 places (`Places`):

- Browsers that are in keep theirs, up to 96: two browsers with 48 tabs each.
- At least 32 are always there for pages that load and browsers that come back.
  One address has up to 64 of these: 48 tabs at once, and what they load the
  page with. When all are taken, the one that has waited longest makes room,
  first from the address with the most. The browser the phone is asking about
  keeps its place.
- When 96 are in, the phone closes the next one with code 4013. Its page says
  that the phone has many connections open and tries again after 5 to 10 s.
- One that is gone without a word usually gives its place back within about
  two minutes: the phone sends a WebSocket ping when nothing came for a minute
  and waits another minute (`LimitedWebSocket.watch`). A browser answers for a
  quiet page and for one in the background. While the line has not taken
  everything yet, no ping is sent, since the answer could only come after it;
  a browser that went away in the middle of that keeps its place until the
  system gives the connection up, which can take a quarter of an hour.

So a computer that sleeps for longer is disconnected, and may not hear of it.
When the page wakes (visible, online, or the clock jumped), it asks the phone
for a sign of life and connects again when none comes (`watchPhone`). If the
phone cannot be reached, the page tries again after 5 to 10 s, then after
pauses that double up to 2 to 4 minutes, and at once when it wakes. It does
not try again by itself when the phone does not know this browser.

One try at a time: a connection that does not open within 10 s is closed, since
a browser opens only one to the same address at once, and one that comes in
after another try began is hung up. While the page waits for its first chats it
gives up after 30 s in which nothing at all came. How long all of it takes does
not matter: a frame of more than 32 KB, such as the first chats or a file, goes
to the page in pieces (`SecureLink.inPieces`), and each of them is a sign of
life. The page asks for that in its hello, so an older page gets whole frames.
Only the page takes pieces, at most 512 MB for one frame
(`SecureLink.mostInPieces`); the phone hangs up on the first one. A piece counts
as a sign of life before it is checked, but the frame is sealed as a whole, so
nothing false is ever shown.

The bundle's files are read in pieces, at most 8 open at once and none while a
slow browser takes its time. That makes 136, and leaves 120 to the app.

Over the relay, all browsers share the phone's one connection to it, or two
while an old address still works. Of those that have not proved their key it
holds 96.

The page only asks for files this way: what a paired browser sends goes over
the encrypted connection, however long that takes. Nothing is compressed.
Switching off, or removing a browser, ends its connections.

## Crypto in the browser

WebCrypto's `crypto.subtle` exists only in a secure context, and
`http://192.168.x.y` is not one (localhost is). So the browser cannot rely on
it, and non-extractable WebCrypto keys are out of reach there too. The app
uses `package:cryptography`, which calls WebCrypto when the page is a secure
context (the relay, over HTTPS) and otherwise runs its pure-Dart X25519,
SHA-256, HKDF and ChaCha20-Poly1305, compiled into the page with the rest of
the app. `crypto.getRandomValues`, which works on any origin, provides the
randomness. The end-to-end test runs on the machine's LAN address to cover
exactly this path.

The browser's static key is a 32-byte seed in `localStorage`, scoped to the
phone's origin and path. A non-extractable key would only help where
WebCrypto exists, and even there script running in the page could still
*use* it; IndexedDB and `localStorage` are equally readable to such script.
The key never leaves the browser, and revoking it on the phone is what
retires it.

## Logs

Neither side logs message text, keys, codes or tokens. The server keeps
browser names and keys only in the paired list, where the settings screen
shows them.

## Tests

- `packages/weft_remote/test/number_pairing_test.dart`: same code on both
  ends, wrong pick, decline, forged nonce against the commitment, replayed
  request and reveal, a key swapped in between, a verdict sealed for another
  browser, malformed messages.
- `apps/weft/test/sennit_web_server_test.dart`: the same over a real
  socket, plus a token used with another key, two requests at once, a
  browser leaving mid-prompt and the relay refusing.
- `apps/weft/test/sennit_web_limits_test.dart`: sizes, times, pauses, and
  switching off in the middle of an exchange.
- `apps/weft/test/one_browser_test.dart`: tabs, reloads and pages that do not
  answer, and one key in two places.
- `apps/weft/test/phone_watch_test.dart`: a page that wakes, with and without
  an answer from the phone, and tries that hang or come too late.
- `apps/weft/test/relay_lines_test.dart` and
  `apps/weft/test/page_addresses_test.dart`: a new relay address on the phone,
  with a stand-in relay, and in the browser's storage.
- `apps/weft/test/page_move_test.dart`: when a page leaves its old line.
- `apps/weft/test/phone_link_test.dart`: which pairing a page keeps and uses when
  a link is opened.
- `tooling/web/e2e/new_address.mjs`: the same in headless Chrome, run by hand
  like the one below.
- `apps/weft/test/sennit_web_pairing_test.dart`: the Connect screen and the
  phone's dialog.
- `tooling/web/e2e/pairing.mjs`: headless Chrome against a web build served
  by the real server on the LAN address: wrong number, the pause after it,
  right number, reload without pairing, a second tab, and a second browser
  profile with the same storage. Run by hand (it needs a web build and Chrome):

  ```sh
  cd apps/weft && flutter build web --release --no-web-resources-cdn && cd ../..
  tooling/scripts/fetch_sqlite_wasm.sh apps/weft/build/web
  node tooling/web/e2e/pairing.mjs --shots /tmp/sennit-web-shots
  ```

## Platforms

Android serves in the background behind its foreground-service
notification, and a pairing request shows as a dialog the next time the app
is on screen (within the 2 minutes). iOS stops serving shortly after the app
leaves the screen. Desktop builds serve like Android, with the window open.
