# SimpleX bridge (experimental)

A Matrix bridge for [SimpleX Chat](https://simplex.chat), built on mautrix-go
bridgev2, for people who run their own Sennit server. It is off unless a
self-hoster turns it on (`BRIDGES=…,simplex`, see
[tooling/selfhost/README.md](../../tooling/selfhost/README.md#simplex-experimental))
and never runs on the public Sennit server.

**Messages are decrypted on the server that runs this bridge.** It holds each
profile's SimpleX keys, contact list and messages, so SimpleX's end-to-end
encryption and metadata protection end there. Signing in creates a new
SimpleX profile on the server; contacts from the SimpleX app on a phone have
to add it again by its link.

## How it works

- The bridge never implements a SimpleX protocol. For every signed-in
  profile it starts its own `simplex-chat` process (the unmodified CLI,
  AGPL-3.0) and talks to it over the CLI's WebSocket API on `127.0.0.1`
  (`pkg/simplex`). Nothing else can reach that API.
- Each profile lives in `data_dir/<login id>/`: its databases, encrypted with
  a random key kept in the bridge's own database, and a `files` folder for
  transfers in progress. The process is restarted with backoff if it exits.
- Sign-in (`pkg/connector/login.go`) has one flow, `new-profile`: it asks for
  a display name, creates the profile and its long-term address, and turns
  on auto-accept for that address. It never takes a URL or a path from the
  user. The address is reported as the login's `profile.username`, which is
  where Sennit shows it.
- Your own profile (`pkg/connector/profile.go`): Sennit's profile picture
  screen sends the picture through the provisioning API's `/v3/profile`.
  The bridge crops it to a square JPEG of at most 12 500 bytes, as the
  SimpleX apps do, and patches it into the profile; every other profile field
  is kept, since `/_profile` replaces the whole profile.
- `start-chat` / `resolve_identifier` take a SimpleX link: contact address,
  one-time invitation or group link. Short links create the chat at once
  (SimpleX "prepares" it); long links wait for the other side.
- SimpleX ids exist only inside one profile's database, so every portal,
  ghost and message id starts with the login id (`pkg/connector/ids.go`).

| | SimpleX → Matrix | Matrix → SimpleX |
| --- | --- | --- |
| Text, formatting, replies | ✓ | ✓ |
| Edits, deletions | ✓ | ✓ (own messages; others' are deleted locally) |
| Reactions | ✓ | ✓ for 👍 👎 😀 😂 😢 ❤️ 🚀 ✅, three per message; others are refused with a notice |
| Images and files | ✓ up to `max_file_size` | ✓ |
| Groups | ✓ (joins when invited) | ✓ |
| Receipts | delivery only (SimpleX has no read receipts) | marks read locally |
| Your own picture and name | – | ✓ (`POST /v3/profile`, `!sx set-profile`) |
| Calls, typing, disappearing messages, history | – | – |

## Tests

```sh
cd bridges/simplex
go test -tags goolm ./...        # unit tests (pkg/simplex, pkg/connector)
e2e/run.sh                       # end to end, in Docker
```

`e2e/run.sh` starts a local SMP relay, a local XFTP file server, a
homeserver, the bridge (built from this folder, with its config rendered
from the self-hosting templates) and a second `simplex-chat` that plays the
other person, then runs `e2e/e2e_test.go`: sign-in, connecting by address,
messages, formatting, edits, reactions, deletions, files both ways, a group,
and starting a chat from a one-time link. No public SimpleX server and no
real account is involved. `e2e/run.sh --up` leaves the stack running and
prints its addresses, for a Matrix client or for
`apps/weft/integration_test/simplex_live_test.dart`.

CI runs both in `.github/workflows/simplex_bridge.yml`, and
`tool/ci_local.sh` runs the same jobs.

## Updating simplex-chat

The CLI release is pinned in the `Dockerfile` with a SHA-256 per
architecture. SimpleX documents its bot API as generated and without a
stability promise, so after a bump run `e2e/run.sh` and compare
`bots/api/*.md` of the new tag with the types in `pkg/simplex`.
