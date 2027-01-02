# Releasing Sennit

## Cutting a release

```bash
$EDITOR docs/release-notes/1.2.0.md      # the release notes; see below
$EDITOR docs/release-notes/1.2.0.play.md docs/release-notes/1.2.0.play.de-DE.md  # Play's short text
git add docs/release-notes && git commit -m "Write the 1.2.0 release notes"
tooling/scripts/release.sh 1.2.0
git push && git push origin v1.2.0
```

The script writes `1.2.0+<commit count>` into `apps/weft/pubspec.yaml`,
commits, and tags `v1.2.0`. The version bump reaching `main` — or the pushed
tag, whichever comes first — triggers the
[Release workflow](../.github/workflows/release.yml), which:

1. verifies a pushed tag matches the pubspec version (and fails the release if
   someone tags without bumping), and skips everything when `v1.2.0` is
   already released, so the second of the two pushes builds nothing,
2. builds Android (APK + AAB), Linux (tar.gz), Windows (zip), macOS (zip,
   Apple silicon, signed and notarized when secrets are configured) and iOS (IPA — signed
   with secrets, sideloadable-unsigned without),
3. publishes a GitHub release whose body is the [release notes](#release-notes),
   with all six artifacts attached.

The Play Store upload is a separate workflow, `deploy_internal.yml` — see
[Google Play](#google-play) below.

Run the workflow manually (workflow_dispatch) for a dry run: everything
builds, nothing is published.

`pubspec.yaml` stays the single source of truth for the version. The build
number after the `+` is the commit count plus 1000
(`tooling/scripts/build_number.sh`), so Android's `versionCode` and iOS's
`CFBundleVersion` rise monotonically on their own.

## Release notes

One text per version reaches the GitHub release body, TestFlight's "What to
Test" (and the App Store "What's New" when that version is open for
editing), and the sheet the app shows once after it updates. Play gets a
short text of its own, see [Play's short text](#plays-short-text). All of
them come from
`tooling/scripts/release_notes.py <version>`, which reads:

1. `docs/release-notes/<version>.md` when it exists — write one for every
   release, for people who use the app: one bullet per feature with just its
   short topic ("Polls", "React with any emoji"), optionally under short
   headings, bug fixes as one short line each or a single "Bug fixes". No
   explanatory sentences; `release_notes.py --check` fails on a bullet over
   60 characters, a second sentence, or a paragraph (versions after 1.0.27,
   see [the notes' README](release-notes/README.md));
2. otherwise the first-parent history of `main` since the previous
   `Release x.y.z` commit: pull request titles, and the subjects of commits
   pushed directly. It works without tags and without pull requests, and it
   reads like a changelog for developers — the fallback, not the plan.

Each workflow runs the script on the commit it builds, so the text is the
same everywhere and no workflow waits for another:

| Workflow | Writes |
|---|---|
| `release.yml` (version bump on `main`, or tag `v*`) | the release body (`--github`); the app asset, into every platform build |
| `deploy_internal.yml` (version bump on `main`) | Play's `whatsnew-<language>`, from the short Play text; the app asset |
| `deploy_testflight.yml` (version bump on `main`) | the app asset; after the upload, "What to Test" and "What's New" through `tooling/store/build_notes.py` |
| `promote_to_stores.yml` (weekly, Saturday 03:00 Berlin) | nothing new: Play open testing and production get the internal release's "What's new"; the App Store version gets "What's New" from the script, run on the build's commit, and in the other languages from the Play texts, see below |

### The iPhone's text names no other platform

App Review refuses "What's New" that names another platform. Sennit is on the
App Store for iPhone and iPad only, so `store_text` in
`tooling/store/build_notes.py` leaves out, for "What's New" in every language
and TestFlight's "What to Test":

- every line that names Mac, Linux, Windows, Android or a keyring,
- the whole section under a heading that names one. Put a line that only
  means computers but does not say so ("Waits for a busy key store") under
  such a heading.

GitHub and the app show the notes in full. A dry run of
`promote_to_stores.yml` prints the text of every language. To correct "What to
Test" of a build that is already on TestFlight, fix the notes on `main` and run
**TestFlight notes** (`testflight_notes.yml`) with the version and build, dry
run first.

### Play's short text

Play's "What's new" shows at most 500 characters and puts "…" after the
first bullet of anything longer, so every release also needs
`docs/release-notes/<version>.play.md` (en-US) and
`<version>.play.de-DE.md`: every highlight in one short line, at most 500
characters each, counted as Play counts them (UTF-16 code units, so an emoji
is two). Further languages go in `<version>.play.<Play language code>.md`
(`es-ES`, `zh-CN`, `hi-IN`, `ar`, ...). The full notes stay for GitHub,
TestFlight and the app.

`release.sh` refuses to cut a release without both files, and CI
(`release_notes.py --check`, in the store tooling job) fails when the
pubspec version, or any version with notes since 1.0.25, lacks one or goes
over 500. The Saturday promotion copies the internal release's notes, so open
testing and production get the same short text.

A release already on a track with the wrong text: fix the files on `main`,
then run the **Play release notes** workflow (`play_release_notes.yml`) with
the version and track — dry run first. It changes only the notes of that
release; fixing `internal` before the Saturday run fixes the beta and production
releases it is promoted to.

The app asset is `apps/weft/assets/release_notes.json`. The committed copy is
empty, so a local build or a fork shows no sheet; CI overwrites it before
building and never commits it. The app reads it from the bundle and makes no
request for it.

Pushing `main` and pushing the tag can happen in either order, and forgetting
the tag costs nothing: the stores and the GitHub release both start from the
`main` push, and both take their notes from the same file in the same commit.
A release that never made it to the release page is published by hand with
`gh workflow run release.yml --ref main -f publish=true`. `deploy_prebuilt.yml` uploads a
bundle built elsewhere and sets no notes.

## Signing secrets

All optional — every platform falls back to an unsigned/debug-signed build
so the pipeline works before any secret exists. Configure under
**Settings → Secrets and variables → Actions**.

### Android

Create a keystore once:

```bash
keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA \
  -keysize 2048 -validity 10000 -alias upload
base64 -i upload-keystore.jks | pbcopy
```

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | the keystore file, base64 |
| `ANDROID_KEYSTORE_PASSWORD` | keystore password |
| `ANDROID_KEY_ALIAS` | e.g. `upload` |
| `ANDROID_KEY_PASSWORD` | key password (often same as store) |

Without these, release APKs are debug-signed (installable, not
Play-Store-uploadable).

### Google Play

`.github/workflows/deploy_internal.yml` uploads to the **internal test
track** and releases it there, the same way papervault does. It runs on every
push to `main` that changes the `version:` line of `apps/weft/pubspec.yaml` —
so `tooling/scripts/release.sh` triggers it — and on demand from the Actions
tab (workflow_dispatch), which ships whatever `main` is now without a bump.
It runs on a GitHub-hosted `ubuntu-latest` runner and needs no tag or any
other platform. A manual run with **dry_run** ticked builds and signs the
bundle without uploading it.

The app itself has to exist first — the Play API cannot create one, so
`com.bostrot.weft` is a one-time **Create app** in the Console. Then create a
service account under **Setup → API access**, grant it *Manage releases*
(plus *Manage store presence* if you also want to push listing changes), and
download its JSON key. Papervault's service account works too once it is
granted access to Sennit.

| Secret | Value |
|---|---|
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | the service-account key, as plain JSON |

That secret **and** the four Android signing secrets above are required: the
workflow fails on its first step when any is missing, rather than building a
debug-signed bundle Play would refuse.

The `versionCode` is the number of commits on `main` plus 1000
(`tooling/scripts/build_number.sh`), which rises with every commit, so a
manual run of a newer `main` needs neither a version bump nor a tag. Only
`main` uploads: a branch build would take a number `main` reaches later and,
staying the highest on the track, block `main`'s builds below it. On a branch,
run the workflow with `dry_run`. The offset is there because one did: a
branch build took 555 on both stores while `main` was at 550. Running it twice on the same commit is refused by
Play, as the same build uploaded twice should be. Internal testing is the one track
Play accepts a build on before the store listing is complete, so this works
with `tooling/store/` still unuploaded.

**The first upload is different.** Until an app has been released on some
track, Play treats it as a *draft app* and its API rejects anything but a
draft release — `com.bostrot.weft` is in that state right now. For that one
run, set the repository variable `PLAY_RELEASE_STATUS` to `draft`
(**Settings → Secrets and variables → Actions → Variables**; it is set
today), promote the draft once in the Console, then delete the variable.
Afterwards the default, `completed`, releases straight to internal testers
with no manual step.

### macOS (signing + notarization)

Needs a paid Apple Developer account. Export your **Developer ID
Application** certificate + private key from Keychain Access as a `.p12` —
the same one WSL Manager signs with (its `MACOS_SIGNING_CERT_P12`).

| Secret | Value |
|---|---|
| `MACOS_CERTIFICATE_BASE64` | the `.p12`, base64 |
| `MACOS_CERTIFICATE_PASSWORD` | the `.p12` export password |

Notarization reuses the App Store Connect API key from the TestFlight section
below (`APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`,
`APP_STORE_CONNECT_KEY_P8_BASE64`); no Apple ID or app-specific password.
The app is signed with `macos/Runner/Release.entitlements`, so the release
runs in the same sandbox as a debug build.

**The keychain.** The app keeps the keys of its encrypted databases in the
data protection keychain, which macOS opens only to an app signed with
`keychain-access-groups` (or an application identifier), and an app may only
claim those with a provisioning profile that allows them inside it
(`Contents/embedded.provisionprofile`; Apple's TN3125 and TN3137). So
release.yml fetches the Developer ID profile `Sennit CI Developer ID
com.bostrot.weft` by name, embeds it, adds the entitlements while signing, and
fails when the signed app could not use the keychain
(`tooling/store/mac_signing.py`). They are not in `Release.entitlements`,
because a build without the profile would then not start at all: a local or ad
hoc build runs without the keychain and says on its Storage page that the data
is not encrypted.

The profile is made once, by `ios_signing.yml` with `action: mac-profile`, which
refuses when there is one already. It needs no new capability and no secret. It lasts 18 years; the app
stops launching when it runs out, so a release fails with less than five years
left. A new Developer ID certificate needs a new profile, which is a
change to `mac_signing.py`; do not delete the old one.

**Never publish a Mac build without it again**: once the databases are
encrypted, such a build cannot open them.

Without the certificate, the app is ad-hoc signed: it runs, but Gatekeeper
makes the user right-click → Open on first launch, and the Homebrew cask in
`bostrot/homebrew-tap` is not bumped to it.

### iOS

Export an **Apple Distribution** certificate as `.p12`, and download the
matching provisioning profile for `com.bostrot.weft`.

| Secret | Value |
|---|---|
| `IOS_CERTIFICATE_BASE64` | the `.p12`, base64 |
| `IOS_CERTIFICATE_PASSWORD` | the `.p12` export password |
| `IOS_PROVISIONING_PROFILE_BASE64` | the `.mobileprovision`, base64 |

Without these, the workflow produces an **unsigned** IPA for sideloading
(AltStore, Sideloadly, TrollStore — the user signs it themselves).

### iOS — TestFlight

`deploy_testflight.yml` archives `main` and uploads it to App Store Connect as
an internal-only TestFlight build, on the same trigger as the Play upload: a
version bump on `main`, or a manual run. An internal-only build cannot be
attached to an App Store version; for the build that goes to review, run the
workflow by hand with `app_store` ticked
(`gh workflow run deploy_testflight.yml -f app_store=true`). It signs
manually, with one Apple Distribution certificate kept as a secret and an
App Store profile per target that it fetches from the portal by name; both
come from `ios_signing.yml`, and nothing in a TestFlight run creates or
revokes a certificate. The certificate lasts a year: runs warn 30 days ahead,
and `tooling/store/renew_ios_signing.sh` renews it — see "Renewal" in
[[adr-002-ios-signing-handoff]].

Before the first run, once:

1. An app record for `com.bostrot.weft` in App Store Connect (My Apps → +).
2. The App Group `group.com.bostrot.weft` on the developer portal — see
   [[adr-002-ios-signing-handoff]].
3. A team API key with the **App Manager** role (Users and Access →
   Integrations → App Store Connect API).
4. An internal tester group in TestFlight; builds reach it once Apple has
   processed them.

| Secret | Value |
|---|---|
| `APP_STORE_CONNECT_KEY_ID` | the key's 10-character id |
| `APP_STORE_CONNECT_ISSUER_ID` | the issuer id shown above the key list |
| `APP_STORE_CONNECT_KEY_P8_BASE64` | the downloaded `AuthKey_….p8`, base64 |
| `APPLE_TEAM_ID` | 10-char team id |
| `IOS_DISTRIBUTION_P12_BASE64` | the Distribution certificate and key, set by `renew_ios_signing.sh` |
| `IOS_DISTRIBUTION_P12_PASSWORD` | its random password, set by the same |

The build number is the commit count, the same number the Play upload uses.

It runs on GitHub's hosted `xcode-27` runner, which carries Xcode,
CocoaPods and rustup; the job imports the stored certificate into a keychain
of its own. A manual run with **dry_run** ticked archives and
exports a signed IPA without uploading it. Every workflow here runs on
GitHub-hosted runners — free for a public repository — and none needs a
self-hosted one.

App Store Connect only accepts builds made with a current SDK: the iOS 26
SDK (Xcode 26) since 2026-11-19, and the iOS 27 SDK (Xcode 27) from April
2027 (build 1753, 1.0.43, drew the ITMS-90725 warning). The workflow pins
Xcode 27.2, the newest release on the runner, and fails before archiving
without it; release.yml's iOS and macOS jobs pin the same. When the image
replaces it, bump both workflows and the check in
`testflight_workflow_test.dart` together.

#### Export compliance

`ITSAppUsesNonExemptEncryption` is `false` in the iOS and macOS `Info.plist`,
so a build reaches the internal group without waiting as "Missing
Compliance". It records the answer a person gave in App Store Connect, which
Apple stores as `usesNonExemptEncryption = false` with no encryption
declaration (builds 366 and 1565):

1. *Which type of encryption algorithms does your app use?* **Standard
   encryption algorithms instead of, or in addition to, using or accessing the
   encryption within Apple's operating system.** End-to-end encryption runs
   in the app, in vodozemac (Olm and Megolm: AES-256, Curve25519, Ed25519,
   HMAC-SHA256), not only through iOS. The databases on the device are
   encrypted with ChaCha20-Poly1305 (RFC 8439), through
   SQLite3MultipleCiphers. These are standard, published algorithms; nothing
   is proprietary.
2. *Will your app be available for distribution in France?* **No.** France
   requires an encryption declaration for such apps, so Sennit is not offered
   there: in App Store Connect, Pricing and Availability lists France (and
   mainland China) as not available. Keep it that way, or the answer above
   becomes wrong, and the key has to go so the questions are asked again.

A build uploaded without the key (1.0.32 and earlier) is answered the same
way: open it, choose **Provide Export Compliance Documentation**, and give
the answers above, or copy the answer over the API as `promote.py` does.

### Going public, every week

Testers get a build every night: the nightly uploads to Play's internal
track and TestFlight are unchanged. The public gets one a week:
`promote_to_stores.yml` runs on **Saturday at 03:00 Berlin time** and takes
the newest build testers have to the public: Play's internal-track release to the **open
testing** track (everyone) and to **production** as a staged rollout (20 %),
and the newest eligible TestFlight build to **App Review**, released
automatically once approved. A build goes only when it is newer than what the
track or store has, reached testers within the last 192 hours (the week
since the last run, plus a day because GitHub starts this repository's
night runs about ten hours late), CI and its deploy passed on its
commit, and that commit carries the tag `v<version>` of its version. A build
uploaded by hand from `main` has no such tag: it stays with the testers, the
log says `is no release`, and the newest release before it goes instead. Apple reviews one version at a time, so a build that finds another
in review waits for next week's run (or a manual run once the review is
done). The rules, and why: [[adr-005-daily-store-promotion]], made weekly by
[[adr-007-weekly-store-promotion]].

Before submitting, the run sets the App Store version's description,
keywords, promotional text and links from `tooling/store/listings`, only in
the languages the version already has; name, subtitle and screenshots stay.
The dry run lists the fields that would change and how they differ from the
version on sale. If setting them fails, nothing is submitted.

#### Play production's staged rollout

Each Saturday, before anything new goes to production:

1. A staged production release that has been out a week is **completed**
   (100 %) and becomes the release everyone has. Play does not say when a
   rollout started, so "a week" is: its build landed on the internal track
   144 hours (six days) ago or more. A run only promotes builds that landed
   before it, and two weekly runs are at least six and a half days apart
   even when GitHub starts the first one late, so the next Saturday's run
   always finds last week's rollout old enough. A build promoted by hand
   mid-week stays staged until its build is six days old, or is replaced
   by the next Saturday's build.
2. The new build, if there is one, goes out **staged** to
   `PLAY_PRODUCTION_ROLLOUT` (default `0.2`) next to the release just
   completed, which stays everyone else's and the fallback.

So the week's newest build reaches 20 % of production on Saturday, and
100 % the Saturday after, when the next week's build takes its place at
20 %: production is always one completed build plus the newest at 20 %. A
staged release less than six days old (only after a promotion by hand) is
**replaced** by a newer one, as
Play does it: users who already got it keep it until the newer one reaches
them, everyone else keeps the completed release. A **halted** rollout stops
the production line, beta goes on: resume it, or release something else,
in the Console. To stop a bad build from going to 100 %, halt it in the
Console before the Saturday run.

Play cannot stage the first release on a track, so while production has
no completed release the promotion sends the build there to everyone; from
the next one on, production is staged again.

The weekly run does not read Play vitals (crash and ANR rates) before
completing: the Play Developer Reporting API needs its own scope and the
service account's access to it. Watch Android vitals for the staged build
during its week, and halt it if they spike.

Both tracks, and the completion, go into one edit that Play validates and
the run commits once. Play reviews one set of changes at a time, so a
second commit the same run would land on the first one's review; one
commit sends beta and production to review together. A refusal by Play's
validation therefore holds back both tracks that week, and fails the run.
While earlier changes are still in Google's review (see below), the commit
is refused and the whole run waits: no beta, no completion, no new staged
release. The next run that commits (next Saturday's, or a manual one once
the review is through) completes a staged release that is by then more
than six days old and stages the newest build, so a slow review stretches
a build's time at 20 % but never skips its completion.

The run's log says per track what is there, what happens and why, for
example:

```text
play: --- production ---
play: production now: 1.0.25 (461) inProgress 20 %, 1.0.24 (439) completed
play: 1.0.25 (461) at 20 % has been out a week: completing it, to 100 %; 1.0.26 (470) goes out
play: plan: complete the staged 1.0.25 (461) on production: 20 % -> 100 %
play: plan: promote 1.0.26 (470) to production, staged to 20 %
play: --- this run on Play (dry run): promote 1.0.26 (470) to beta, to everyone; complete the staged 1.0.25 (461) on production: 20 % -> 100 %; promote 1.0.26 (470) to production, staged to 20 % ---
```

It is **off** until the repository variable `STORE_PROMOTION_ENABLED` is
`true`. Until then the schedule does nothing, and a manual run is a dry run
that prints what it would promote and, with **audit**, what each store still
wants:

```bash
gh workflow run promote_to_stores.yml                     # dry run + audit
gh variable set STORE_PROMOTION_ENABLED --body true       # on
gh workflow run promote_to_stores.yml -f dry_run=false -f max_age_hours=0   # promote now
gh variable delete STORE_PROMOTION_ENABLED                # off
```

With the switch on, `deploy_testflight.yml` uploads builds that may go to
the App Store rather than internal-only ones; they still reach only the
internal tester group until a promotion submits them. Optional variables:
`PLAY_PRODUCTION_ROLLOUT` (default `0.2`; `1` releases production to
everyone at once), `PLAY_PROMOTION_TRACKS` (default `beta,production`;
`beta` takes production out of the weekly run),
`PLAY_CHANGES_NOT_SENT_FOR_REVIEW=true` when Play asks for it (it holds the
internal upload's changes back from review too).

A Play build whose manifest declares Android Auto is promoted to neither
open testing nor production until `PLAY_AUTO_OPTIN_DONE=true`: Google
rejects it unless the Android Auto form factor is opted in under Setup →
Advanced settings → Form factors, and the Console offers that only once a
bundle declaring Auto is in the app library, so the first such build stays
on the internal track. Opt in, accept the Android for Cars terms, then set
the variable; the weekly run's log says why it held a build back. The App Store
is unaffected.

Play, like Apple, gets one release in review at a time. A commit while
earlier changes are still in Google's review withdraws them and restarts
the review with the new ones, so a release a night meant none ever got
through: 1.0.18 to 1.0.24 each went to open testing and were replaced the
next night before review ended, and open testing stayed on 1.0.9. So the
promotion commits with `changesInReviewBehavior=ERROR_IF_IN_REVIEW`; when
Play answers that something is still in review, Play is left alone that
run (`play: previous release still in review, not replacing`, and the run
stays green) and the App Store part goes on. Next week's run takes the
newest build again. A weekly run also leaves a week for each review, so
the queue rarely blocks. Play says this only at commit, so a dry run cannot tell.

Two inputs are for a run by hand with **store** set to `play`; the schedule
cannot use them:

- **play_build** (`1.0.45+1783`, as `pubspec.yaml` writes it) promotes that
  build instead of the newest one on the internal track. A deploy run must
  have uploaded it to the testers, and the rules above hold for it too: CI
  green, inside the window, newer than what the track has.
- **restart_review**, off by default, cancels a review that is still running
  and sends its changes again together with this promotion, so Google reviews
  both from the start. The log says `RESTARTING THE REVIEW` when it did; if
  nothing was in review it changes nothing. Without it, a promotion never
  cancels a review.

```bash
gh workflow run promote_to_stores.yml -f store=play -f play_build=1.0.45+1783   # dry run
gh workflow run promote_to_stores.yml -f store=play -f play_build=1.0.45+1783 \
  -f restart_review=true -f dry_run=false
```

Export compliance is copied from the newest build a person answered (see
above), so answer one build by hand first and keep the answer the same.

### Windows / Linux

Ship unsigned. Windows SmartScreen will warn until the binary earns
reputation or you add an Authenticode certificate — if you get one later,
extend the `windows` job with `signtool`.

The `linux` job checks the finished tarball before it is uploaded:
`tooling/install/linux_bundle.py` fails when a library or the target of a
symlink is missing, and `tooling/install/start_linux_bundle.sh` starts the app
in clean Ubuntu and Fedora containers. `linux_build.yml` does the same on pull
requests that touch the Linux app or its dependencies. When the FFmpeg version
on the runner changes, the first check names it; update the list there, the
README and `install.sh` together.

### Microsoft Store

The `windows` job also packs the zip's build into an unsigned MSIX, kept as the
run's `microsoft-store` artifact and not attached to the GitHub release. The
Store signs it after upload. Submitting it in Partner Center is done by hand.

The step runs only once these repository variables are set, each copied from
Partner Center, Product identity, after the name is reserved:

| Variable | Partner Center field |
| --- | --- |
| `MS_STORE_IDENTITY_NAME` | Package/Identity/Name |
| `MS_STORE_PUBLISHER` | Package/Identity/Publisher (`CN=…`) |
| `MS_STORE_PUBLISHER_DISPLAY_NAME` | Package/Properties/PublisherDisplayName |
| `MS_STORE_DISPLAY_NAME` | the reserved app name |

A failing package step does not fail the release, so look for the artifact
before a submission. A manual run of the Release workflow builds it without
publishing anything. The packaging settings are `msix_config` in
`apps/weft/pubspec.yaml`. The app sees that it runs from `WindowsApps` and
leaves updates to the Store.
