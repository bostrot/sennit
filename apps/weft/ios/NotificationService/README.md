# Sennit notification service extension

`NotificationService.swift`, `Core/` and `Info.plist` here are a registered
target in `Runner.xcodeproj`. `flutter build ios` builds them and embeds the
resulting `NotificationService.appex` in `Runner.app`.

## What it does

Sennit's pusher uses `format: event_id_only`: the push carries a room id and an
event id and no message text, so neither the push gateway nor Apple ever sees
what was said. The extension turns that into the notification Android shows for
the same message:

1. Reads the account from the keychain item the app shares with it alone
   (`<team>.com.bostrot.weft.notifications`), and the room directory and room
   keys from two files the app seals for it in the App Group
   (`Core/NotificationShare.swift`).
2. Fetches the event, decrypts it with a room key the app exported
   (`Core/Megolm.swift`), and looks up the sender's member state and, for a room
   the app had not listed, the room's name and picture
   (`Core/PushResolver.swift`).
3. Words it as Android does (`Core/PushPresentation.swift`, after
   `NotificationContent.forMessage` in `weft_notify`), and applies it as a
   Communication Notification: an `INSendMessageIntent` with the sender as an
   `INPerson` with their picture and, for a group, the group's name and picture.

4. A live `m.call.invite` for this account is not shown as a message: it is
   handed to the app with `CXProvider.reportNewIncomingVoIPPushPayload`
   (`Core/CallPush.swift`), and CallKit rings; the empty notification the
   extension delivers after it is not shown. If iOS refuses, it is shown as
   "Incoming call" with sound.

5. A photo, sticker or GIF shows the picture itself as an attachment
   (`Core/PushImage.swift`): the event's thumbnail, decrypted here for an
   encrypted room (AES-CTR, checked against the sender's hash), at most 1 MB.
   Only with previews on and the app lock off (the directory's `showImages`),
   and never for a picture the sender marked as a spoiler. A failed download
   leaves the text.

6. A chat muted on this phone alone stays quiet (`Core/PushMute.swift`): a mute
   with an end, a snooze, a network muted or switched off, label hours, mentions
   only. The homeserver does not know of these and pushes. The directory carries
   the mute per room, sealed like the rest, and the extension delivers an empty
   notification, which the filtering entitlement keeps off the screen. A mention
   gets through where the app would let it. A message that cannot be read stays
   quiet too. Calls ring. Chats muted by a push rule are not listed: the server
   sends nothing for them, and a copy would outlive an unmute on another device.

7. The main switch and quiet hours hold here too (`Core/PushQuiet.swift`). The
   directory carries the window as times of day, and the extension reads them on
   the phone's clock when the push arrives, so summer time and a flight need no
   start of the app. Quiet hours let through a mention, where the user allows it,
   and a chat set to ignore them. "Deliver silently" lists the notification
   without a sound and without lighting the screen; otherwise nothing is shown.
   Calls ring. Without a readable directory the notification is shown.
   `Tests/.../quiet_cases.json` is run against this and against the app's own
   rule (`test/quiet_cases_test.dart`).

8. A bridge's report about an account is not shown as a message
   (`Core/PushSignIn.swift`). The directory lists the bridge bots with the app's
   words. A lost sign-in is shown as "WhatsApp is signed out", once: the bot's
   chat around the message tells a repeat and an account that is back already. A
   tap opens the sign-in, through the keys `flutter_local_notifications` knows
   its notifications by. "Open WhatsApp once", when WhatsApp has not seen the
   phone for long, is said by the same rules, without a sound. Quiet hours queue it for their end. Any other report
   delivers an empty notification, except one that asks the user to open the
   network's app on the phone.

Pictures are cached in the App Group (`Library/Caches/notification-avatars`,
a day, at most 200).

## What it deliberately does not do

- **Touch Olm.** Decrypting a room message needs only the Megolm room key, a
  hash ratchet that is read forwards from a copy and never written back. Olm,
  whose ratchets advance on every to-device message, stays the app's alone. The
  price: a room key that arrives while the app is closed is not here yet, and
  that message shows the generic text (with the sender and their picture).
- **Refresh a token.** A refresh token is single-use; spending it here would
  sign the app out. An expired token shows the generic text until the app runs.
- **Drop a notification**, except where a setting on this phone says so (6 and
  7) or a bridge reports on itself (8). Anything that fails — no session shared yet, no network, no key, a
  20-second deadline — shows what is known, down to "New message" in the room's
  thread.

With previews off in Sennit, the text is "New message" and the names and
pictures stay — Android's behaviour. iOS's own "Show Previews" applies on top.

## The app's side

`lib/services/notifications/notification_share.dart` writes the share through
`com.bostrot.weft/notification_share` (`Runner/NotificationShareChannel.swift`)
on iOS only: the account on every new token, the directory on every inbox change
that changes it, and the newest room keys of each listed room
(`exportPushRoomKeys` in `weft_matrix`) at most every 30 seconds. Signing out
clears all of it, keychain item included.

## Tests

`Package.swift` makes `Core/` a Swift package so its tests run with
`swift test` on a Mac, no simulator or signing needed. `MegolmTests` decrypts
keys and messages vodozemac made (`make_megolm_vectors.py`). `CallPushTests`
pins when a push rings. `PushSignInTests` pins when a lost sign-in is said.
`SmsStoreTests` and `SmsNoticeTests` cover two files that are here only to be
tested with the rest: `Core/SmsStore.swift` and `Core/SmsNotice.swift` belong to
the app (`Runner/SmsChannel.swift`), not to the extension.
`ResolverIntegrationTests` runs against a throwaway Synapse when
`SENNIT_NSE_HOMESERVER` is set (`http://localhost:8008` from `tooling/docker`).

## Pods

None, and absent from the `Podfile` for that reason: linking the Flutter engine
into an extension is how it gets killed for memory before it has done anything.
Everything here imports Foundation, CryptoKit, CommonCrypto, Security,
UserNotifications and Intents.

## Signing

`NotificationService.entitlements`: the App Group, the shared keychain group and
Communication Notifications, and notification filtering
(`com.apple.developer.usernotifications.filtering`, granted by Apple on request)
for calls. The portal side is in
`docs/decisions/adr-002-ios-signing-handoff.md`, *Communication notifications*.
