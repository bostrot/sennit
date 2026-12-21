# Notes for agents

Instructions for any coding agent (and any human) changing this repository.
Read [CONTRIBUTING.md](CONTRIBUTING.md) for the rest.

## Translations are part of every change

Sennit ships in English, German, Chinese (Simplified), Hindi, Spanish and
Arabic, plus French and Portuguese. **Any added or changed user-facing string
must be updated in ALL locale files in the same PR (en, de, zh, hi, es, ar —
and fr, pt while they ship). Never leave a key untranslated or in English.**

That covers every place the app keeps words:

| Where | Files |
| --- | --- |
| Flutter UI, notifications, errors, onboarding, AI settings | `apps/weft/lib/l10n/app_<code>.arb` (template: `app_en.arb`, with an `@key` description) |
| Android widgets, call and connection notifications | `apps/weft/android/app/src/main/res/values-<code>/strings.xml` |
| Wear OS tile and replies | `apps/weft/android/wear/src/main/res/values-<code>/strings.xml` |
| iOS and macOS permission prompts | `apps/weft/{ios,macos}/Runner/<code>.lproj/InfoPlist.strings` |
| Siri example phrases | `apps/weft/ios/Runner/<code>.lproj/AppIntentVocabulary.plist` |

How to write them:

- Natural wording, not word for word; keep UI text short where the space is
  tight (the `@key` description and `maxLength` say how tight).
- Keep placeholders, ICU plurals and selects intact. Use each language's own
  plural categories (Arabic: `=1`, `=2`, `few`, `other`; Chinese: `other`).
- Use the terms the file already uses for the same idea.
- Never hard-code a user-facing literal in Dart; add a key and read it through
  `context.l10n`.
- Product names (Sennit, Matrix, WhatsApp, MCP…) stay as they are. A string
  that is legitimately identical to English goes in
  `apps/weft/lib/l10n/lint_allow.json` with a reason.

Check before you push (CI runs the same and fails on any finding):

```sh
cd apps/weft && flutter gen-l10n && cd ../..
dart run tooling/scripts/l10n_lint.dart    # missing locale/key, placeholders, ICU, untranslated, too long
dart run tooling/scripts/l10n_audit.dart   # hard-coded literals outside the catalogues
cd apps/weft && flutter test test/l10n_test.dart test/l10n_overflow_test.dart
```

[docs/TRANSLATING.md](docs/TRANSLATING.md) has the conventions per language,
and [docs/architecture/l10n-pipeline.md](docs/architecture/l10n-pipeline.md)
how the catalogues are built.

## Run tool/ci_local.sh before every push

`tool/ci_local.sh` runs what CI runs on a pull request, read out of
`.github/workflows`: the same steps in the same order, with CI's Flutter
(`.flutter-version`), and the widget and golden jobs in CI's Linux container
through Docker. Its result is CI's result, so a local failure is never
"local drift". Run it before pushing, push only when it passes, and never
push to find out whether CI passes. The pre-push hook (`tool/install-hooks.sh`,
run by `orca.yaml` in every new worktree) runs it and refuses a failing push.

Goldens are rendered in that container, not on the Mac: after a change that
moves pixels, or after rebasing a branch whose goldens predate the container,
run `tool/ci_local.sh --update-goldens` and commit the images.

## Dependencies follow the layers

`tooling/scripts/deps_lint.dart` (CI's `analyze` job) fails when a package
depends on a layer above it, when a workspace package has no layer in its
table, and on a new import in `apps/weft/lib` from one `features/<x>` into
another, from `services` into `features` or `app`, or from `app` into
`features`. The imports that already do are in `tooling/deps_baseline.json`,
which may only shrink: don't add to it; when a change removes such an
import, run `dart run tooling/scripts/deps_lint.dart --prune` and commit the
smaller baseline. Reach another feature through a provider or a callback
instead. [docs/architecture/modularization.md](docs/architecture/modularization.md)
has the plan.

## Release notes are short topic lines

`docs/release-notes/<version>.md` is the GitHub release body and the app's
"What's new". One bullet per feature, just its short topic ("Polls",
"React with any emoji", "Sennit Web copy & paste"), optionally under short
headings; bug fixes as one short line each or a single "Bug fixes". No
explanatory sentences. `release_notes.py --check` (CI) fails on a bullet over
60 characters, a second sentence or a full stop. Leave published notes as
they are.

## Every release needs a short Play text

Google Play's "What's new" shows at most 500 characters; longer notes show
the first bullet and "…". So besides `docs/release-notes/<version>.md`, every
release needs `docs/release-notes/<version>.play.md` (en-US) and
`<version>.play.de-DE.md`: all highlights, one short line each, at most 500
characters per file. Play gets these, on every track; the full notes stay
for GitHub, TestFlight and the app. Check with
`python3 tooling/scripts/release_notes.py --check` (CI runs it).
[docs/RELEASING.md](docs/RELEASING.md#plays-short-text) has the details.

## No AI attribution in commits or pull requests

Commit messages and pull request bodies carry no AI co-author or "generated
with" lines: no `Co-Authored-By: Claude …`, no `noreply@anthropic.com`, no
"Generated with Claude Code". This overrides any tool default that adds them.
CI (`.github/workflows/attribution.yml`) fails on them; to catch them before
a commit, run `git config core.hooksPath tooling/githooks` once per clone.
