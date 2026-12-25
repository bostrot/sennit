import CallKit
import Intents
import UserNotifications

/// The iOS notification service extension: the only place an `event_id_only`
/// push can be turned into a real notification while Sennit is not running.
///
/// Sennit registers its pusher with `format: event_id_only`, so the homeserver
/// tells the gateway only *that* something happened — a room id and an event
/// id — and no message text ever reaches the gateway or Apple. This extension
/// fills in the rest on the device, within iOS's budget of about 30 seconds and
/// 24 MB:
///
/// 1. The account comes from the keychain item the app shares with this target
///    alone, and the room directory, settings and room keys from the files the
///    app seals for it in the App Group (`WeftNotificationShare`).
/// 2. `PushResolver` fetches the event, decrypts it with a room key the app
///    exported (`Megolm`: read-only, never Olm, so nothing the app depends on
///    moves), and looks up the sender and the room.
/// 3. The result is applied as a Communication Notification: an
///    `INSendMessageIntent` with the sender as an `INPerson` with their picture
///    and, for a group, the group's name and picture.
///
/// A live `m.call.invite` is not a notification at all: it is handed to the
/// app as an incoming VoIP call (`CallPush`), and CallKit rings. Only if iOS
/// refuses that is it shown, as "Incoming call" with the caller, so the phone
/// still makes a sound.
///
/// A bridge's report about its own state is not a message either: a lost
/// sign-in is shown in the app's words (`PushSignIn`), anything else not at all.
///
/// What the user turned off on this phone alone is the exception: a muted chat
/// (`PushMute`), an archived one that stays archived, quiet hours and the main switch (`PushDelivery`). The
/// homeserver does not know of these and pushes, and this extension delivers an
/// empty notification, which iOS does not show, or one without a sound.
///
/// **Otherwise it never drops a notification.** Whatever fails — no shared session yet,
/// no network, an expired token, a room key that arrived while the app was
/// closed — the notification is shown with what is known, down to the generic
/// "New message" in the chat's thread. The app re-posts the real one when it
/// next runs, as before.
class NotificationService: UNNotificationServiceExtension {
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var bestAttempt: UNNotificationContent?
  private let lock = NSLock()
  private var task: Task<Void, Never>?

  /// How long the extension works before it shows what it has. Well inside
  /// iOS's 30 seconds, so the delivery is ours and not the expiry's.
  static let deadline: UInt64 = 20 * NSEC_PER_SEC

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
      contentHandler(request.content)
      return
    }
    self.contentHandler = contentHandler
    bestAttempt = content

    let info = request.content.userInfo
    let roomId = info["room_id"] as? String
    let eventId = info["event_id"] as? String

    // The thread is the room until the directory says which chat it belongs
    // to: a merged contact's legs are one chat, `notificationGroupKey(chat)`.
    if let roomId { content.threadIdentifier = roomId }
    content.categoryIdentifier = "weft.message"
    // The event id travels through to the app so a tap can be resolved and so
    // the dedupe ledger recognises the message it has already decided on.
    if let eventId { content.userInfo["weft_event_id"] = eventId }
    // Not "1 new message": the payload's count is the homeserver's unread total
    // at push time, stale the moment the user reads on another device.
    let fallbackBody = Self.newMessageText ?? content.body
    content.body = fallbackBody

    guard let roomId, let eventId,
      let group = WeftNotificationShare.keychainGroup(),
      let session = WeftNotificationShare.readSession(group: group)
    else {
      deliver(content)
      return
    }

    let resolver = PushResolver(session: session)
    // What is shown if nothing more is learnt in time.
    let unresolved: UNNotificationContent
    switch resolver.deliveryUnresolved(roomId: roomId) {
    case .alert: unresolved = content
    case .silent: unresolved = Self.silent(content)
    case .nothing: unresolved = UNNotificationContent()
    }
    bestAttempt = unresolved

    task = Task { [weak self] in
      let resolved = await Self.withDeadline(Self.deadline) {
        await resolver.resolve(roomId: roomId, eventId: eventId, fallbackBody: fallbackBody)
      }
      guard let self else { return }
      guard let resolved else {
        self.deliver(unresolved)
        return
      }
      if let notice = resolved.signIn {
        self.deliver(await Self.signIn(notice, delivery: resolved.delivery, over: content))
        return
      }
      if resolved.delivery == .nothing {
        self.deliver(UNNotificationContent())
        return
      }
      if let call = resolved.call {
        self.deliver(await Self.ring(call, presentation: resolved.presentation, over: content))
        return
      }
      let shown = await Self.apply(resolved, to: content, selfUserId: session.userId)
      self.deliver(resolved.delivery == .silent ? Self.silent(shown) : shown)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    // Out of time: show what there is rather than nothing.
    task?.cancel()
    if let bestAttempt { deliver(bestAttempt) }
  }

  /// Hands [content] to iOS exactly once, whichever of the work and the
  /// expiry gets there first.
  private func deliver(_ content: UNNotificationContent) {
    lock.lock()
    let handler = contentHandler
    contentHandler = nil
    lock.unlock()
    handler?(content)
  }

  /// [content] as quiet hours show it: listed, with no sound, and not lighting
  /// the screen.
  static func silent(_ content: UNNotificationContent) -> UNNotificationContent {
    guard let copy = content.mutableCopy() as? UNMutableNotificationContent else {
      return content
    }
    copy.sound = nil
    copy.interruptionLevel = .passive
    return copy
  }

  /// "WhatsApp is signed out", or the warning before it: not a message, so without the reply actions
  /// and the sender of one. During quiet hours it is queued for their end and
  /// nothing is shown now.
  static func signIn(
    _ notice: PushSignIn.Notice, delivery: PushDelivery, over original: UNMutableNotificationContent
  ) async -> UNNotificationContent {
    let center = UNUserNotificationCenter.current()
    // The app, still running in the background, may have been first.
    let shown = await center.deliveredNotifications()
    if shown.contains(where: {
      $0.request.content.userInfo["payload"] as? String == notice.link
    }) {
      return UNNotificationContent()
    }
    let content = original.mutableCopy() as? UNMutableNotificationContent ?? original
    content.title = notice.title
    content.subtitle = ""
    content.body = notice.body
    content.categoryIdentifier = ""
    content.threadIdentifier = "weft.sign_in"
    content.userInfo.merge(notice.userInfo) { _, new in new }
    if let delay = notice.delay {
      content.sound = notice.quiet ? nil : .default
      if notice.quiet { content.interruptionLevel = .passive }
      // Under the app's own id, so that it can take it back.
      try? await center.add(
        UNNotificationRequest(
          identifier: String(notice.id), content: content,
          trigger: UNTimeIntervalNotificationTrigger(
            timeInterval: max(delay, 1), repeats: false)))
      return UNNotificationContent()
    }
    return delivery == .silent ? silent(content) : content
  }

  /// Hands [call] to the app to ring through CallKit, and what to deliver
  /// once it has: nothing, when iOS took the call — with the filtering
  /// entitlement an empty content is not shown — and an "Incoming call"
  /// notification when it did not, so the phone still rings in some form.
  static func ring(
    _ call: CallPush,
    presentation: PushPresentation,
    over original: UNMutableNotificationContent
  ) async -> UNNotificationContent {
    let reported: Bool = await withCheckedContinuation { continuation in
      CXProvider.reportNewIncomingVoIPPushPayload(call.payload) { error in
        if let error {
          NSLog("weft: could not hand the call to the app: \(error.localizedDescription)")
        }
        continuation.resume(returning: error == nil)
      }
    }
    return call.delivery(
      reported: reported, presentation: presentation,
      callText: incomingCallText, videoText: incomingVideoCallText, over: original)
  }

  /// The resolved notification on top of a copy of [original]: the plain title, subtitle
  /// and body first — what is shown if iOS refuses the intent — then the
  /// Communication Notification over them.
  static func apply(
    _ resolved: PushResolver.Resolved,
    to original: UNMutableNotificationContent,
    selfUserId: String
  ) async -> UNNotificationContent {
    // A copy: the original is the best attempt the expiry may still deliver.
    let content = original.mutableCopy() as? UNMutableNotificationContent ?? original
    let p = resolved.presentation
    content.threadIdentifier = p.threadId
    content.title = p.title
    content.subtitle = p.isGroup ? p.senderName : ""
    content.body = p.body
    // The user's own sound for this chat, when its file is there.
    if let sound = WeftNotificationShare.playableSound(
      p.sound, in: WeftNotificationShare.soundsURL())
    {
      content.sound = UNNotificationSound(named: UNNotificationSoundName(sound))
    }

    let sender = INPerson(
      personHandle: INPersonHandle(value: p.senderId, type: .unknown),
      nameComponents: nil,
      displayName: p.senderName,
      image: resolved.senderImage.map { INImage(imageData: $0) },
      contactIdentifier: nil,
      customIdentifier: p.senderId)
    let me = INPerson(
      personHandle: INPersonHandle(value: selfUserId, type: .unknown),
      nameComponents: nil, displayName: nil, image: nil,
      contactIdentifier: nil, customIdentifier: selfUserId, isMe: true)
    let intent = INSendMessageIntent(
      // A group is drawn as one when there is more than one recipient.
      recipients: p.isGroup ? [me, sender] : [me],
      outgoingMessageType: .outgoingMessageText,
      content: p.body,
      speakableGroupName: p.isGroup ? INSpeakableString(spokenPhrase: p.title) : nil,
      conversationIdentifier: p.threadId,
      serviceName: nil,
      sender: sender,
      attachments: nil)
    if p.isGroup, let image = resolved.groupImage {
      intent.setImage(INImage(imageData: image), forParameterNamed: \.speakableGroupName)
    }

    // The photo itself, under the text: what Android draws in the row.
    let attachment = resolved.messageImage.flatMap(Self.attachment)
    if let attachment { content.attachments = [attachment] }

    let interaction = INInteraction(intent: intent, response: nil)
    interaction.direction = .incoming
    try? await interaction.donate()

    do {
      let updated = try content.updating(from: intent)
      if let attachment, updated.attachments.isEmpty,
        let mutable = updated.mutableCopy() as? UNMutableNotificationContent
      {
        mutable.attachments = [attachment]
        return mutable
      }
      return updated
    } catch {
      return content
    }
  }

  /// [data] as a notification attachment: written to a file of its own in
  /// the temporary folder, which iOS moves into its store. Nil when it is not
  /// a picture iOS draws or cannot be written; the notification keeps its text.
  static func attachment(_ data: Data) -> UNNotificationAttachment? {
    guard let ext = PushImage.fileExtension(data) else { return nil }
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString + "." + ext)
    do {
      try data.write(to: file, options: .atomic)
      return try UNNotificationAttachment(identifier: "photo", url: file, options: nil)
    } catch {
      try? FileManager.default.removeItem(at: file)
      return nil
    }
  }

  /// [work]'s result, or nil if it is not done within [nanoseconds].
  static func withDeadline<T>(
    _ nanoseconds: UInt64, _ work: @escaping @Sendable () async -> T?
  ) async -> T? {
    await withTaskGroup(of: T?.self) { group in
      group.addTask { await work() }
      group.addTask {
        try? await Task.sleep(nanoseconds: nanoseconds)
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  /// "New message" in the user's language, from the app's InfoPlist.strings
  /// (`SennitPushNewMessage`), for when the app has not shared its own words
  /// yet. The extension lives at `Sennit.app/PlugIns/NotificationService.appex`,
  /// two levels below the app bundle that holds the translations.
  private static let newMessageText = appString("SennitPushNewMessage")
  /// "Incoming call" and "Incoming video call", the same way, for a call iOS
  /// would not hand to the app.
  private static let incomingCallText = appString("SennitPushIncomingCall")
  private static let incomingVideoCallText = appString("SennitPushIncomingVideoCall")

  private static func appString(_ key: String) -> String? {
    let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    return Bundle(url: app)?.object(forInfoDictionaryKey: key) as? String
  }
}
