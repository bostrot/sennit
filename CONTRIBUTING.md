# Contributing to Sennit

Thanks for wanting to help. Sennit is a Flutter app in a Dart pub workspace —
most logic lives in pure-Dart packages under `packages/`, and most of the
test suite runs without any device.

## Setting up

```bash
git clone https://github.com/bostrot/sennit.git
cd sennit
flutter pub get
tool/install-hooks.sh   # the commit-msg and pre-push hooks
```

CI builds with the Flutter in `.flutter-version`; `tool/ci_local.sh` fetches
and uses that one whatever is on your PATH. Platform folders for
Android, iOS, macOS, Linux and Windows live under `apps/weft/`.

For manual testing you need a Matrix homeserver; a Docker Compose stack with
Synapse and a mock bridge lives in `tooling/docker/` — no real accounts or
bridges required.

A build from source is the community edition, with every feature unlocked.
The published builds sell the AI features and integrations as Sennit Pro: the
Play and App Store builds as an in-app purchase
(`--dart-define=BRAID_EDITION=store`), the release-page builds by licence key
(`--dart-define=BRAID_EDITION=direct`). A new AI or integration feature needs
a `ProFeature` gate in its provider. See `docs/decisions/adr-004-sennit-pro.md`.

## Making changes

1. **Find the right layer.** Business rules go in `packages/weft_domain`,
   Matrix specifics in `packages/weft_matrix`, merge logic in
   `packages/weft_merge`, and so on. UI goes in `apps/weft/lib/features/`.
   Pure-Dart packages must not import Flutter.
2. **Write the test with the change.** Merge scoring, timeline ordering and
   notification policy are all pinned by unit tests; screens are pinned by
   golden tests (`apps/weft/test/goldens/`). The goldens are rendered in
   CI's Linux container, never on a Mac: if one legitimately changes,
   regenerate it with `tool/ci_local.sh --update-goldens` (Docker or OrbStack
   running) and include the new image. A branch that touches goldens and
   predates that container re-renders them the same way after rebasing.
3. **Run `tool/ci_local.sh` before you push.** It runs what CI runs on a pull
   request, read out of `.github/workflows`, with CI's Flutter, and the widget
   and golden jobs in CI's container. The pre-push hook runs it too and
   refuses the push when it fails. Never push to find out whether CI passes.

4. **No user content in logs.** Everything `debugPrint` and the Matrix SDK
   log ends up in the debug log users send us, so a log line never carries a
   message, a draft, a model's prompt or answer, a name, a Matrix id, a
   number, an address or a file name. Log lengths, counts, types and outcome
   codes instead: `describeForLog(answer)` (`412 chars, not JSON`) and
   `describeFileForLog(name)` (`<file>.jpg`) in
   `apps/weft/lib/services/diagnostics/log_scrubber.dart`. `scrubLogLine` in
   the same file masks what slips through, but it is the safety net, not the
   rule.
5. **Small, focused pull requests** with a description of the user-visible
   behaviour they change. Commit messages are sentences that explain the
   change, not labels.
   No AI co-author or "generated with" lines in commits or pull request
   bodies; CI rejects them, and `git config core.hooksPath tooling/githooks`
   catches them before the commit.

## What's welcome

- Bug fixes with a reproducing test.
- Bridge compatibility work (new mautrix bridges, provisioning quirks).
- Translations and accessibility improvements.
- Performance work backed by measurements.
- AI-assisted changes, as long as you have reviewed and tested them yourself.

## Translating

Sennit ships eight languages, seven of them machine-seeded and waiting to be
read by someone who speaks them. You need no Dart and no checkout: Weblate is set up
against this repository, and a pull request works too.

**[docs/TRANSLATING.md](docs/TRANSLATING.md)** has how to claim a language, the
conventions (informal register everywhere, ICU plurals, French non-breaking
spaces, Simplified-only Chinese), and how to run the lint locally before
opening anything.

For large features, open an issue first so we can agree on the shape before
you invest the time.

## Licence of contributions

Sennit is AGPL-3.0, and it is also published on the App Store and Google Play.
Opening a pull request means you agree to the short
[contributor licence agreement](CLA.md), which is what lets your code ship
there too. You keep your copyright.

## License

By contributing you agree that your contributions are licensed under the
[AGPL-3.0](LICENSE), like the rest of the project.
