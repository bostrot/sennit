# Run your own Sennit server

A complete Matrix server for Sennit in one Docker Compose file: the
homeserver, TLS, calls, push and the bridges to the other networks. It is the
same set of programs, versions and bridge settings the public Sennit server
runs, without anything specific to it, plus one experimental bridge
([SimpleX](#simplex-experimental)) that runs only on servers like this one.

| Service | What it does |
| --- | --- |
| `tuwunel` | The Matrix homeserver. Accounts, rooms, encryption keys, media. |
| `caddy` | HTTPS with automatic Let's Encrypt certificates, the well-known files that tell Sennit where everything is, and the routes to each bridge's sign-in API. |
| `coturn` | TURN relay, so voice and video calls connect through NATs and firewalls. |
| `mautrix-<network>` | One bridge per network, each optional. |
| `ntfy` | Optional: UnifiedPush for Android phones without Google services. |

The app does the rest: end-to-end encryption for Matrix chats, chat history
and notifications. Chats with other networks are not end to end: a bridge has
to read messages to pass them on, so whoever runs this server could
technically read them.

## Requirements

- A Linux machine with a public IPv4 address. 2 GB of memory is enough for
  the homeserver and a handful of bridges; each bridge adds roughly 50 to
  150 MB.
- Docker Engine with the Compose plugin (`docker compose version` 2.20 or
  newer).
- A domain where you can create DNS records.

Every image is pinned to a version (and digest). Most are built for amd64 and
arm64; the LINE and Mattermost bridges are amd64 only.

## DNS records

| Name | Type | Points to | Needed for |
| --- | --- | --- | --- |
| `MATRIX_HOST`, e.g. `matrix.example.com` | A (and AAAA if you have IPv6) | this machine | always |
| `SERVER_NAME`, e.g. `example.com` | A/AAAA, or serve two files there (see [Server name](#server-name)) | this machine | only when it differs from `MATRIX_HOST` |
| `TURN_HOST` | A | this machine, **not** behind a CDN or proxy | only when it differs from `MATRIX_HOST` |
| `NTFY_HOST`, e.g. `ntfy.example.com` | A/AAAA | this machine | only for UnifiedPush |

If your DNS provider offers a proxy (an orange cloud), turn it off for the
TURN host: TURN traffic is UDP on its own ports and cannot go through it.

## Ports

Open these in the firewall (and forward them, if the machine is behind a
router):

| Port | Protocol | For |
| --- | --- | --- |
| 80 | TCP | certificate issuance, redirect to HTTPS |
| 443 | TCP and UDP | the app, other Matrix servers (federation goes through 443), bridges' sign-in |
| 3478 | TCP and UDP | TURN |
| 49160–49200 | UDP | TURN relay (change with `TURN_MIN_PORT`/`TURN_MAX_PORT`; about two ports per call) |

## Set up

```sh
git clone https://github.com/bostrot/sennit.git
cd sennit/tooling/selfhost
cp .env.example .env
$EDITOR .env           # MATRIX_HOST, BRIDGES, ADMIN_USER, ...
./setup.sh
docker compose up -d
```

`setup.sh` generates every secret (and appends them to `.env`), renders the
bridge configs, the appservice registrations, the well-known files and the
Caddyfile into `generated/`, and sets `COMPOSE_PROFILES` so `docker compose`
starts exactly the bridges in `BRIDGES`. It prints the registration token at
the end.

Check that it answers:

```sh
curl https://matrix.example.com/.well-known/matrix/client
curl https://matrix.example.com/_matrix/client/versions
docker compose ps        # every service "healthy" after a minute
```

## The first account

1. In Sennit, choose **Create account**, enter `MATRIX_HOST` (or
   `SERVER_NAME`) as the server, pick a user name and a password.
2. Sennit asks for an invite code: that is `REGISTRATION_TOKEN` from `.env`
   (`./setup.sh` printed it).
3. The first account registered on the server becomes its admin and finds
   itself in the server's Admin Room, where tuwunel takes commands
   (`!admin --help`). Register yourself first.

Give the same invite code to the people you want on your server. To close
sign-up entirely, set `ALLOW_REGISTRATION=false` in `.env` and run
`docker compose up -d`. To change the code, put your own
`REGISTRATION_TOKEN=...` above the generated block in `.env`, run
`./setup.sh` and `docker compose up -d`.

Signing in later works the same way: **Sign in**, the server name, user name
and password. Element and every other Matrix app work with this server too.

Federation is on (`ALLOW_FEDERATION=true`), so your accounts can chat with
people on other Matrix servers. A server only for yourself and your bridges
can turn it off: set `ALLOW_FEDERATION=false` and run `docker compose up -d`.

## Bridges

Set `BRIDGES` in `.env` to a comma-separated list, or `all`:

| `BRIDGES` name | Network | Sign in from Sennit | Notes |
| --- | --- | --- | --- |
| `whatsapp` | WhatsApp | QR code or pairing code | |
| `signal` | Signal | QR code | |
| `telegram` | Telegram | QR code or phone number | Needs `TELEGRAM_API_ID` and `TELEGRAM_API_HASH` from [my.telegram.org](https://my.telegram.org) (API development tools). |
| `gmessages` | Google Messages (SMS and RCS through your Android phone) | QR code or Google account | This is how SMS reaches the server. The phone has to stay online. |
| `instagram` | Instagram | password or website sign-in | |
| `facebook` | Messenger | password or website sign-in | |
| `discord` | Discord | QR code or token, through the bridge bot chat | Older bridge without the sign-in API; Sennit uses its bot chat. |
| `slack` | Slack | website sign-in, e-mail code or Slack app | |
| `linkedin` | LinkedIn | website sign-in or password | |
| `twitter` | X | website sign-in or password | |
| `bluesky` | Bluesky | app password | |
| `line` | LINE | QR code or e-mail | amd64 only. |
| `mattermost` | Mattermost | your Mattermost server's sign-in, password or token | amd64 only. |
| `simplex` | SimpleX Chat (experimental) | a new SimpleX profile, created on this server | Only when named; `all` leaves it out. Read [SimpleX](#simplex-experimental) first. |

In Sennit, open **Messengers**: every bridge listed in the well-known file
shows up with a **Connect** button. iMessage and Google Chat are not part of
this setup: iMessage needs a Mac, and Google Chat has no maintained bridge.

What the generated configs set, as on the public Sennit server:

- **Double puppeting**: a message you send from WhatsApp on your phone shows
  up in Sennit as yours, not as a copy from a bridge ghost. One
  `doublepuppet` appservice covers every bridge. Its token can act as any
  account on this server, whichever bridge holds it, so keep `.env` and
  `generated/` private.
- **Encryption**: every bridge can join encrypted rooms and encrypts the
  rooms it creates (`encryption.default: true`). The bridges sign in as
  normal devices, because tuwunel does not support the appservice
  encryption extensions.
- **Mute sync**: muting a chat on the network mutes it in Sennit too, not
  only when the chat is first bridged (`mute_only_on_create: false`).
- **Permissions**: every account on this server may use the bridges;
  `ADMIN_USER` also gets the bridges' admin commands. Users of other servers
  can only be relayed.
- **History**: up to 10 000 messages per chat are fetched when you connect.

To change a bridge's settings, edit `templates/bridgev2.yaml` (all bridges),
`templates/network/<name>.yaml` (one bridge's network section) or
`templates/discord.yaml`, then `./setup.sh` and
`docker compose up -d --force-recreate`. Each bridge's own documentation
lists its options.

### SimpleX (experimental)

**With this bridge, SimpleX messages are decrypted on your own server, not on
your phone, and your existing SimpleX contacts do not come along: they have
to add your new profile again by its link.**

It exists only for people who run their own server, is off unless `BRIDGES`
names `simplex`, and never runs on the public Sennit server. What that means
in practice:

- SimpleX's end-to-end encryption ends at this server. It holds the
  profile's keys, its contact list and every message, so SimpleX's metadata
  protection ends here too, for you and for the people you talk to. Choose it
  only if you control the machine.
- Signing in creates a **new SimpleX profile** on the server. SimpleX has no
  multi-device, so the profile in the SimpleX app on your phone cannot be
  shared or imported. Sennit shows the new profile's address as a link and QR
  code under **Messengers → SimpleX**; anyone who opens it is connected (the
  bridge accepts requests at the address on its own).
- To reach someone, paste their SimpleX link (contact address, one-time
  invitation or group link) under **New chat → By ID or number** and choose
  SimpleX. There are no user names or phone numbers to look up.
- The profile's bio says that it is relayed by a bridge, so contacts can see
  it (`profile_note` in `templates/network/simplex.yaml`).
- Works: direct chats and groups, text with formatting, replies, edits,
  deletions, images and files both ways, and SimpleX's eight reactions
  (👍 👎 😀 😂 😢 ❤️ 🚀 ✅; other emoji are refused with a notice). SimpleX
  reports delivery but never reading, so Sennit shows "delivered" at most.
- Not bridged: calls, typing, disappearing messages, history from before the
  profile existed.

Turn it on:

```sh
$EDITOR .env                            # BRIDGES=whatsapp,signal,simplex
./setup.sh
docker compose build mautrix-simplex    # built here, never pulled
docker compose up -d --force-recreate
```

The image is built from `bridges/simplex` in this checkout and bundles the
unmodified `simplex-chat` command-line client (AGPL-3.0, source at
[simplex-chat/simplex-chat](https://github.com/simplex-chat/simplex-chat),
release pinned in `bridges/simplex/Dockerfile`). The bridge starts one
`simplex-chat` per profile inside the container; its API listens only on the
container's localhost and is never exposed. Each profile's databases are
encrypted with a key kept in the bridge's database, in the
`sennit_simplex-data` volume; back both up together.

By default the profile uses the relay servers `simplex-chat` ships with. To
use your own SMP and XFTP servers, set `SIMPLEX_SMP_SERVERS` and
`SIMPLEX_XFTP_SERVERS` in `.env` (comma separated, `smp://<fingerprint>@host`
and `xftp://<fingerprint>@host`) and run `./setup.sh` again.

Disconnecting SimpleX in Sennit deletes the profile and its databases from
the server; the people you talked to see you stop answering.

### Adding or removing a bridge

```sh
$EDITOR .env                            # change BRIDGES
./setup.sh
docker compose up -d --force-recreate   # tuwunel reads the new registration
```

A bridge you remove from `BRIDGES` keeps running until you stop it:
`docker compose rm -sf mautrix-<name>`. Its data stays in the volume
`sennit_<name>-data`; its tokens stay in `.env`, so adding it back later
picks up where it left off. To erase a bridge for good, also
`docker volume rm sennit_<name>-data`.

## Push notifications

How a phone is woken when Sennit is not running. There are three ways; the
first needs nothing from you.

### Sennit's push gateway (the default)

The Sennit apps from the App Store, Google Play and TestFlight register a
pusher on your homeserver that points at Sennit's push gateway,
`https://push.bostrot.com/_matrix/push/v1/notify`. Your homeserver sends
each notification there and the gateway hands it to Google (FCM) or Apple
(APNs). Only the gateway holds the FCM and APNs credentials for the
published apps, so this is the only way to wake the official iOS app and the
official Android app through Google.

It works with any homeserver; there is nothing to configure. The pusher is
`event_id_only`: the gateway, Google and Apple see the push token, the room
and event ids, the unread count and when it happened, never message text or
sender. The app fetches and decrypts the message itself. In Sennit this is
**Settings → Notifications → Push → Sennit's gateway**.

The only requirement on your side: the homeserver must be able to reach
`push.bostrot.com` over HTTPS (outbound port 443).

### Your own gateway (only for apps you build yourself)

A gateway of your own ([sygnal](https://github.com/matrix-org/sygnal)) is only
useful with an app you build and sign yourself, because FCM and APNs deliver
only to apps whose credentials the gateway holds:

1. Create a Firebase project for your Android build and an APNs key for your
   iOS bundle id.
2. Build Sennit with your own Firebase config, bundle id and push app ids.
3. Run sygnal with those credentials (the public Sennit gateway's
   configuration is in `tooling/push-gateway/sygnal.yaml`) behind Caddy.
4. In your build, choose **Settings → Notifications → Push → Your own
   gateway** and enter its URL.

Pointing the official apps at your own gateway does not work: Google and
Apple refuse a push for an app the sender holds no credentials for.

### UnifiedPush (Android, without Google)

For Android phones without Google services, or if you want no push data to
leave your server: set `NTFY_HOST` in `.env`, create its DNS record, run
`./setup.sh` and `docker compose up -d`. That starts [ntfy](https://ntfy.sh),
which is both the UnifiedPush server and a Matrix push gateway.

On the phone, install the ntfy app (Play Store or F-Droid), set its default
server to `https://NTFY_HOST`, then in Sennit turn on **Settings →
Notifications → Background push**. Sennit registers ntfy's endpoint with your
homeserver; ntfy wakes Sennit, which fetches and decrypts the message.

UnifiedPush does not exist on iOS. Without any push, Sennit still notifies
while it runs, and on Android its built-in connection can keep it running in
the background.

## Calls

Sennit asks the homeserver for short-lived TURN credentials before each call;
tuwunel signs them with `TURN_SECRET`, which coturn checks. They are valid
for `TURN_TTL` seconds, four hours by default; a call through the relay that
runs longer can drop at that point, so raise it (up to 86400) if you make
longer calls. coturn refuses to relay into private networks, so it cannot be
used to reach machines on your LAN.

## Link previews

Sennit can show a card for a link in a message. The homeserver fetches the
page, so the app never contacts the site. Previews are off unless you list
the sites the server may fetch from:

```sh
URL_PREVIEW_DOMAINS=wikipedia.org,github.com,youtube.com
```

A host also covers its subdomains one level down (`en.wikipedia.org`).
`URL_PREVIEW_DOMAINS=*` allows every public site; then anyone with an
account here can make the server fetch any address they choose. Addresses
in private networks are refused either way. Run `./setup.sh` and
`docker compose up -d` after changing it.

If calls connect on Wi-Fi but not on mobile data, the relay is not reachable:
check that UDP 3478 and the relay range are open and that `TURN_EXTERNAL_IP`
is the public address (`docker compose logs coturn`).

## Server name

Matrix ids end in the server name: `@anna:matrix.example.com`, or
`@anna:example.com` with `SERVER_NAME=example.com`. **The server name can
never change** once accounts exist; `setup.sh` refuses to.

With a separate `SERVER_NAME`, clients and other servers look up
`https://SERVER_NAME/.well-known/matrix/client` and `.../server` to find
the homeserver. If `SERVER_NAME` points at this machine, Caddy serves them
(and redirects everything else there to `MATRIX_HOST`). If a website already
runs there, set `SERVE_SERVER_NAME=false`, run `./setup.sh`, and serve the
two files from `generated/well-known/` at those paths from that website,
with `Content-Type: application/json` and `Access-Control-Allow-Origin: *`.

## Backups

Everything that matters is in `.env` (settings and every secret) and in the
Docker volumes:

| Volume | Holds |
| --- | --- |
| `sennit_tuwunel-db` | accounts, rooms, messages, media, the server's signing key |
| `sennit_<bridge>-data` | each bridge's database: your network logins and chat mappings |
| `sennit_caddy-data` | TLS certificates (re-issued automatically if lost) |
| `sennit_ntfy-data` | pending UnifiedPush messages (safe to lose) |

A consistent copy needs the containers stopped:

```sh
docker compose stop
for v in $(docker volume ls -q --filter name=sennit_); do
  docker run --rm -v "$v:/v:ro" -v "$PWD/backup:/b" alpine \
    tar czf "/b/$v.tar.gz" -C /v .
done
cp .env backup/
docker compose start
```

Restore by creating the volumes, unpacking each archive into its volume,
putting `.env` back and running `./setup.sh && docker compose up -d`. Keep
backups private: they contain every message key and network login.

## Updates

```sh
git pull
./setup.sh
docker compose pull
docker compose up -d
```

The images are pinned in `compose.yaml`, so an update happens when this file
changes, never by surprise. Read the release notes of the bridges before
big jumps, and take a backup first.

### Updating from tuwunel 1.9

This version moves tuwunel from 1.9.0 to 2.1.1 and changes some defaults.
Take a [backup](#backups) first: the database is migrated on the first start
and 1.9 cannot open it afterwards. Then run the steps above; `./setup.sh`
must run, because it writes the new settings to `.env`.

- **Link previews are now off.** To keep the old behaviour, set
  `URL_PREVIEW_DOMAINS=*`, or better, list the sites you want
  ([Link previews](#link-previews)).
- **TURN credentials last four hours instead of a day.** `TURN_TTL=86400`
  restores the old value.
- **`.env` is read, not run.** `setup.sh` no longer runs `.env` as a shell
  script: `$(...)` and backticks stay as written. Quotes, comments and
  `${NAME}` work as in docker compose.

## Troubleshooting

- `docker compose logs -f tuwunel` (or `caddy`, `mautrix-whatsapp`, ...).
- **Sennit offers only the bot chat for a bridge**: the bridge is missing
  from `/.well-known/matrix/client` (check `BRIDGES`, rerun `./setup.sh`),
  or the app has the old file cached; it refetches within an hour.
- **A bridge's bot does not answer**: tuwunel reads the registrations only
  when it starts. `docker compose up -d --force-recreate tuwunel`.
- **Certificates are not issued**: ports 80 and 443 must reach this machine
  from the internet, and the DNS records must already point here.
- **"SERVER_NAME was ... and is now ..."**: see [Server name](#server-name).
