# Store listing copy

The single source for both stores. Character limits are per store; counts
noted where they matter. Trademarked network names appear only in
descriptions (nominative use), never in the Apple keyword field — Apple
rejects other brands as keywords outright.

## Listing text

The text of both stores lives in [`listings/`](listings/), one folder per
language (`en`, `de`, `es`, `fr`, `pt`, `zh`, `hi`, `ar`) and one plain-text
file per field, with English as the source. `listings.py` checks every field
against its store's limit and sends it (dry run by default; the
**Store listings** workflow runs it with the repository's credentials):

```
python3 tooling/store/listings.py all --screenshots --apply
```

The weekly promotion (`promote.py`) also puts the App Store description,
keywords, promotional text and links on the version it submits, in the
languages that version already has. Names, subtitles, screenshots and new
languages still need `listings.py`.

| File | Store field | Limit |
|---|---|---|
| `name.txt` | Apple app name | 30 |
| `subtitle.txt` | Apple subtitle | 30 |
| `title.txt` | Play title | 30 |
| `short_description.txt` | Play short description | 80 |
| `description.txt` | both stores' description | 4000 |
| `keywords.txt` | Apple keywords, comma-separated | 100 |
| `promotional_text.txt` | Apple promotional text, changeable without review | 170 |

A description line that starts with `[play] ` goes to Play only. Apple
rejects any mention of another platform (guideline 2.3.10), so every line
about Android carries that marker; `test_listings.py` checks it. A line that
starts with `[appstore] ` goes to the App Store only: Apple's licence terms.

When changing the English, change every language in the same pull request,
as with the app's own strings. Write each one natively rather than word for
word, with the terms the app's catalogue uses (bridges, merged chats,
disappearing messages), and keep it true: the AI features, semantic search,
transcription, MCP server and integrations are Sennit Pro. Pro is a one-time
purchase for the app's features and includes no AI model — the user brings
their own or runs one on the device. Sennit AI, the optional monthly
or yearly subscription with a model processed on servers in the EU, is a
separate product with its own paragraph: no prompts or replies are stored or
logged, only usage counts. Never name the AI hosting provider.

## Screenshots

`tooling/store/screenshots/<language>/` holds one set per listing language,
rendered from the demo fixtures by
`flutter test test/tools/marketing_screenshots_test.dart` (from `apps/weft`,
on a Mac, which supplies the emoji, Chinese, Devanagari and Arabic faces).
The chats are translated in that test; the app's own words come from its
catalogues, and Arabic is drawn right to left. `play_*` are Play's 9:16 phone
and 16:9 tablet shots, `iphone_69_*` and `ipad_13_*` Apple's 6.9" iPhone and
13" iPad sizes.

## URLs

| Field | Value |
|---|---|
| Support URL | https://erictrenkel.com/apps/sennit/ |
| Marketing URL | https://sennit.app/ |
| Play website | https://sennit.app/ |
| Privacy policy | https://erictrenkel.com/apps/sennit/privacy.html |

## Categories

- Apple: primary `SOCIAL_NETWORKING`, secondary `PRODUCTIVITY`
- Play: `Communication`

## Data collection

Both questionnaires: **optional usage data only** — anonymous usage statistics
(app starts, kinds of pages opened, messengers connected and features used,
with app version and system, and the country and city, which Plausible derives
from the IP address without keeping the address; for people who said yes up to
1.0.53 also Sennit Pro bought and the screen width) go to our self-hosted
Plausible only if the user opts in; no crash SDKs, nothing linked to the user's
identity, nothing used for tracking or advertising. Play Data safety: App
activity → App interactions, and Location → Approximate location (the country
and city), collected, optional, analytics, not shared, encrypted in transit.
App Store: Usage Data → Product Interaction, and Location → Coarse Location
(the country and city), Analytics, not linked to the user, not used for
tracking. See PRIVACY.md.
