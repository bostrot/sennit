# weft_core

The contract between Sennit's shell and its features.

A feature exports one `SennitFeature`. The app lists them in a
`FeatureRegistry` and asks the registry, rather than each feature by name, for
what to show and whom to tell:

- `settingsEntries`: rows on a settings screen and in settings search;
- `routes` and `inboxActions`: named screens and the ways into them;
- `onSignedIn`, `onSignedOut`, `onChats`: lifecycle and the chat list, in
  place of hand-written calls in `main.dart`.

`AppEvents` carries "something happened" to whoever listens. Ports (reading
chats, sending, entitlements) come later; see
`docs/architecture/modularization.md`.

A test can build a registry with exactly one feature in it:

```dart
final registry = FeatureRegistry([TodoFeature()]);
```
