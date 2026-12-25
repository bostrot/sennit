import CryptoKit
import Foundation

/// Learns what one push is about: fetches the event, decrypts it when it can,
/// and looks up who sent it and where.
///
/// Every step may fail on its own — no network, an expired token, a room key
/// that arrived while the app was closed — and each failure only costs what it
/// was for: no text means the generic text, no member means the user id, no
/// picture means none. Nothing here can stop the notification being shown;
/// `NotificationService` owns that, with a deadline of its own around all of it.
///
/// It never refreshes a token. A refresh token is single-use, and spending it
/// here would sign the app out the next time it tried to; an expired token is a
/// generic notification until the app next runs and hands over a new one.
final class PushResolver {
  let session: WeftNotificationShare.Session
  private let http: URLSession
  private let directory: () -> WeftNotificationShare.Directory?
  private let roomKeys: () -> WeftNotificationShare.RoomKeys?
  private let avatarCache: URL?
  private let now: () -> Date
  private let zone: () -> TimeZone
  private let settle: UInt64

  /// [directory], [roomKeys] and [avatarCache] default to what the app left
  /// in the App Group; a test hands in its own, and [protocolClasses] that
  /// answer for the homeserver.
  init(
    session: WeftNotificationShare.Session,
    directory: (() -> WeftNotificationShare.Directory?)? = nil,
    roomKeys: (() -> WeftNotificationShare.RoomKeys?)? = nil,
    avatarCache: URL? = WeftNotificationShare.avatarsURL(),
    protocolClasses: [AnyClass]? = nil,
    now: @escaping () -> Date = Date.init,
    zone: @escaping () -> TimeZone = {
      // The process may outlive a flight; the zone is asked for afresh.
      NSTimeZone.resetSystemTimeZone()
      return .current
    },
    settle: UInt64 = 2 * NSEC_PER_SEC
  ) {
    self.session = session
    let key = session.fileKey
    self.directory = directory ?? {
      WeftNotificationShare.read(
        WeftNotificationShare.Directory.self, from: WeftNotificationShare.directoryFile, key: key)
    }
    self.roomKeys = roomKeys ?? {
      WeftNotificationShare.read(
        WeftNotificationShare.RoomKeys.self, from: WeftNotificationShare.keysFile, key: key)
    }
    self.avatarCache = avatarCache
    self.now = now
    self.zone = zone
    self.settle = settle
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 8
    configuration.timeoutIntervalForResource = 12
    configuration.waitsForConnectivity = false
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    http = URLSession(configuration: configuration)
  }

  struct Resolved {
    var presentation: PushPresentation
    var senderImage: Data?
    var groupImage: Data?
    /// The photo, sticker or GIF the message is, when the notification may
    /// show it; see `PushImage`.
    var messageImage: Data? = nil
    /// Set when the event is a live `m.call.invite` for us: ring, don't notify.
    var call: CallPush?
    /// How the user's settings on this phone let it be shown.
    var delivery = PushDelivery.alert
    /// Set when a network ended an account's sign-in: shown instead of the
    /// bot's message.
    var signIn: PushSignIn.Notice?
  }

  /// How a push in [roomId] that nothing more is learnt about is shown. As
  /// one without a mention: without the text there is no telling, and Sennit
  /// says so when it next runs.
  func deliveryUnresolved(roomId: String) -> PushDelivery {
    PushDelivery.of(directory(), roomId: roomId, at: now(), in: zone(), mentioned: false)
  }

  func resolve(roomId: String, eventId: String, fallbackBody: String) async -> Resolved? {
    let directory = directory()
    let room = directory?.rooms[roomId]

    guard let event = await json(clientPath(rooms: roomId, "event", eventId)) else { return nil }
    let sender = event["sender"] as? String ?? ""

    if let directory, let bot = directory.bots?[sender],
      let report = PushSignIn.of(messageContent(event, roomId: roomId)),
      // An older app left no words for the warning: the bridge's own, then.
      report.signIn != .phoneAway || bot.awayTitle != nil
    {
      return await resolveSignIn(
        report, bot: bot, directory: directory, roomId: roomId, eventId: eventId, sender: sender,
        fallbackBody: fallbackBody)
    }

    async let member = memberOf(roomId: roomId, userId: sender)
    // A listed room already has its name and picture, as the app shows them.
    async let roomName = room == nil ? stateString(roomId, "m.room.name", "name") : nil
    async let roomAvatar = room == nil ? stateString(roomId, "m.room.avatar", "url") : nil

    // Decrypted even with previews off: whether this is a call is not a
    // preview. `PushPresentation` still shows no text unless previews are on.
    var decrypted: [String: Any]?
    if event["type"] as? String == "m.room.encrypted" {
      decrypted = decrypt(event, roomId: roomId)
    }

    let presentation = PushPresentation.make(
      roomId: roomId, event: event, decrypted: decrypted, member: await member, room: room,
      roomName: await roomName, roomAvatar: await roomAvatar, directory: directory,
      fallbackBody: fallbackBody)

    let call = CallPush.from(
      roomId: roomId, eventId: eventId, event: event, decrypted: decrypted,
      selfUserId: session.userId, displayName: presentation.senderName)
    // A call rings through CallKit, which draws no picture from here.
    if call != nil {
      return Resolved(presentation: presentation, senderImage: nil, groupImage: nil, call: call)
    }

    let readable = event["type"] as? String == "m.room.encrypted" ? decrypted : event
    // After the call, which rings through every one of these settings.
    let delivery = PushDelivery.of(
      directory, roomId: roomId, at: now(), in: zone(),
      mentioned: PushMute.mentions(
        readable, userId: session.userId, names: directory?.names ?? []))
    if delivery == .nothing {
      return Resolved(
        presentation: presentation, senderImage: nil, groupImage: nil, delivery: .nothing)
    }
    let pictureSource = PushImage.source(
      type: readable?["type"] as? String, content: readable?["content"] as? [String: Any],
      showImages: (directory?.showPreviews ?? false) && (directory?.showImages ?? false))

    async let senderImage = image(presentation.senderAvatar)
    async let groupImage = image(presentation.groupAvatar)
    async let messageImage = picture(pictureSource)
    return Resolved(
      presentation: presentation, senderImage: await senderImage, groupImage: await groupImage,
      messageImage: await messageImage, delivery: delivery)
  }

  /// A bot's report about an account: a notice when the sign-in was lost just
  /// now or soon will be, nothing otherwise.
  private func resolveSignIn(
    _ report: PushSignIn, bot: WeftNotificationShare.Bot,
    directory: WeftNotificationShare.Directory, roomId: String, eventId: String, sender: String,
    fallbackBody: String
  ) async -> Resolved {
    var resolved = Resolved(
      presentation: PushPresentation(
        threadId: roomId, title: bot.title, senderId: sender, senderName: bot.title,
        body: fallbackBody, isGroup: false),
      delivery: .nothing)
    guard var notice = report.notice(bot), report.signIn == .lost || report.signIn == .phoneAway,
      bot.off != true, directory.off != true
    else { return resolved }

    // The reconnect may be right behind it.
    try? await Task.sleep(nanoseconds: settle)
    let around = await json(
      clientPath(rooms: roomId, "context", eventId), query: [URLQueryItem(name: "limit", value: "50")])
    func reports(_ field: String) -> [PushSignIn] {
      (around?[field] as? [[String: Any]] ?? []).compactMap {
        $0["sender"] as? String == sender ? PushSignIn.of(messageContent($0, roomId: roomId)) : nil
      }
    }
    guard report.isNews(before: reports("events_before"), after: reports("events_after")) else {
      return resolved
    }

    resolved.delivery = notice.quiet ? .silent : .alert
    let now = now()
    let zone = zone()
    if let quiet = directory.quiet, PushQuiet.isActive(quiet, at: now, in: zone) {
      resolved.delivery = quiet.silent ? .silent : .nothing
      // Held, not lost: no message follows that would say it again.
      if !quiet.silent { notice.delay = PushQuiet.remaining(quiet, at: now, in: zone) }
    }
    resolved.signIn = notice
    return resolved
  }

  /// The content of a message [event], decrypted when it is encrypted.
  private func messageContent(_ event: [String: Any], roomId: String) -> [String: Any]? {
    let readable =
      event["type"] as? String == "m.room.encrypted" ? decrypt(event, roomId: roomId) : event
    guard readable?["type"] as? String == "m.room.message" else { return nil }
    return readable?["content"] as? [String: Any]
  }

  /// The message's picture from [source], decrypted when it is encrypted;
  /// nil when anything fails, which leaves the notification its text.
  func picture(_ source: PushImage.Source?) async -> Data? {
    guard let source else { return nil }
    switch source {
    case .plain(let mxc):
      guard let url = mediaURL(mxc, thumbnail: 800) else { return nil }
      return await download(url)
    case .encrypted(let mxc, let key, let iv, let sha256):
      guard let url = mediaURL(mxc, thumbnail: nil),
        let ciphertext = await download(url)
      else { return nil }
      return PushImage.decrypt(ciphertext, key: key, iv: iv, sha256: sha256)
    }
  }

  private func download(_ url: URL) async -> Data? {
    guard let (data, response) = try? await http.data(for: request(url)),
      (response as? HTTPURLResponse)?.statusCode == 200,
      !data.isEmpty, data.count <= PushImage.maxBytes
    else { return nil }
    return data
  }

  /// An `mxc://` URI on the authenticated media API: scaled to fit
  /// [thumbnail] points, or the file itself (an encrypted one cannot be
  /// scaled by the server).
  func mediaURL(_ mxc: String, thumbnail size: Int?) -> URL? {
    guard mxc.hasPrefix("mxc://") else { return nil }
    let parts = mxc.dropFirst("mxc://".count).split(separator: "/", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    guard let size else {
      return url(["_matrix", "client", "v1", "media", "download", String(parts[0]), String(parts[1])])
    }
    return url(
      ["_matrix", "client", "v1", "media", "thumbnail", String(parts[0]), String(parts[1])],
      query: [
        URLQueryItem(name: "width", value: String(size)),
        URLQueryItem(name: "height", value: String(size)),
        URLQueryItem(name: "method", value: "scale"),
      ])
  }

  // MARK: Decryption

  private func decrypt(_ event: [String: Any], roomId: String) -> [String: Any]? {
    guard let content = event["content"] as? [String: Any],
      content["algorithm"] as? String == "m.megolm.v1.aes-sha2",
      let sessionId = content["session_id"] as? String,
      let ciphertext = content["ciphertext"] as? String,
      let keys = roomKeys(),
      let stored = keys.keys[sessionId], stored.room == roomId,
      let inbound = try? Megolm.InboundSession(export: stored.key),
      inbound.sessionId == sessionId,
      let plaintext = try? inbound.decrypt(ciphertext).plaintext,
      let decrypted = try? JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
      // A key shared for one room decrypts nothing that claims to be another.
      decrypted["room_id"] as? String == roomId
    else { return nil }
    return decrypted
  }

  // MARK: Matrix

  private func memberOf(roomId: String, userId: String) async -> PushPresentation.Member? {
    guard !userId.isEmpty,
      let content = await stateContent(roomId, "m.room.member", stateKey: userId)
    else { return nil }
    return PushPresentation.Member(
      displayName: content["displayname"] as? String, avatar: content["avatar_url"] as? String)
  }

  private func stateString(_ roomId: String, _ type: String, _ field: String) async -> String? {
    await stateContent(roomId, type)?[field] as? String
  }

  private func stateContent(
    _ roomId: String, _ type: String, stateKey: String = ""
  ) async -> [String: Any]? {
    await json(clientPath(rooms: roomId, "state", type, stateKey))
  }

  private func clientPath(rooms roomId: String, _ parts: String...) -> URL? {
    let segments = ["_matrix", "client", "v3", "rooms", roomId] + parts
    return url(segments)
  }

  private func url(_ segments: [String], query: [URLQueryItem] = []) -> URL? {
    guard var components = URLComponents(string: session.homeserver) else { return nil }
    let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
    // Percent-encoded per segment: room and event ids carry `!`, `$`, `:`
    // and, from some bridges, `/`.
    let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
    components.percentEncodedPath = base + "/" + segments.map {
      $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0
    }.joined(separator: "/")
    components.queryItems = query.isEmpty ? nil : query
    return components.url
  }

  private func request(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
    return request
  }

  private func json(_ url: URL?, query: [URLQueryItem] = []) async -> [String: Any]? {
    guard let url = query.isEmpty ? url : url?.appending(queryItems: query),
      let (data, response) = try? await http.data(for: request(url)),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  // MARK: Pictures

  /// Largest picture kept; a notification draws it at 40 points.
  static let maxImageBytes = 512 * 1024
  /// Pictures kept in the cache, oldest dropped first.
  static let maxCachedImages = 200
  /// How long a cached picture is trusted before it is fetched again.
  static let imageLifetime: TimeInterval = 24 * 60 * 60

  /// The picture at [source] — `mxc://` or an HTTP URL on the homeserver —
  /// from the App Group cache, or fetched once and cached.
  func image(_ source: String?) async -> Data? {
    guard let source, let remote = thumbnailURL(source) else { return nil }
    let cache = avatarCache
    let name = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    let file = cache?.appendingPathComponent(name + ".img")
    if let file,
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate,
      Date().timeIntervalSince(modified) < Self.imageLifetime,
      let cached = try? Data(contentsOf: file)
    {
      return cached
    }
    guard let (data, response) = try? await http.data(for: request(remote)),
      (response as? HTTPURLResponse)?.statusCode == 200,
      !data.isEmpty, data.count <= Self.maxImageBytes
    else { return nil }
    if let cache, let file {
      try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
      try? data.write(to: file, options: .atomic)
      Self.prune(cache)
    }
    return data
  }

  /// An `mxc://` URI as an authenticated thumbnail; an HTTP URL is the app's
  /// already resolved thumbnail and is fetched only from the homeserver, so the
  /// token never goes anywhere else.
  func thumbnailURL(_ source: String) -> URL? {
    if source.hasPrefix("mxc://") {
      let parts = source.dropFirst("mxc://".count).split(separator: "/", maxSplits: 1)
      guard parts.count == 2 else { return nil }
      return url(
        ["_matrix", "client", "v1", "media", "thumbnail", String(parts[0]), String(parts[1])],
        query: [
          URLQueryItem(name: "width", value: "96"), URLQueryItem(name: "height", value: "96"),
          URLQueryItem(name: "method", value: "crop"),
        ])
    }
    guard let url = URL(string: source), let home = URL(string: session.homeserver),
      url.scheme == home.scheme, url.host == home.host, url.port == home.port
    else { return nil }
    return url
  }

  private static func prune(_ cache: URL) {
    let fileManager = FileManager.default
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: cache, includingPropertiesForKeys: [.contentModificationDateKey]),
      files.count > maxCachedImages
    else { return }
    let oldest = files.sorted {
      let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
      let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
      return (a ?? .distantPast) < (b ?? .distantPast)
    }
    for file in oldest.prefix(files.count - maxCachedImages) {
      try? fileManager.removeItem(at: file)
    }
  }
}
