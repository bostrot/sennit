import CryptoKit
import Foundation
import Security

/// What the app leaves for the notification service extension, and where.
///
/// A member of two targets, Runner (which writes) and NotificationService
/// (which reads), and of the `NotificationCore` package its tests run in — so
/// Foundation, CryptoKit and Security only.
///
/// **Split by how secret it is.**
///
/// - The keychain item ([Session]) holds the access token and a random file
///   key, in a keychain access group only these two targets are entitled to
///   (`<team>.com.bostrot.weft.notifications`). Not the App Group: the widget,
///   the watch and the Share Extension are in that group too, and none of them
///   has any business with the token.
/// - Two files in the App Group container, each sealed with AES-GCM under that
///   file key: [Directory] (each room's chat title, picture and group key, the
///   preview setting and the labels in the app's language) and [RoomKeys] (the
///   Megolm room keys the extension may decrypt with). Without the keychain item
///   they are noise, and nothing secret is ever written in the clear.
///
/// The keychain item is readable after first unlock, because a push arrives on
/// a locked phone and a notification that can only be decrypted once the user
/// has unlocked is one that is never decrypted at all. The files use the same
/// protection class for the same reason.
enum WeftNotificationShare {
  static let keychainService = "com.bostrot.weft.notifications"
  static let keychainAccount = "session"
  static let directoryName = "notifications"
  static let directoryFile = "directory.bin"
  static let keysFile = "keys.bin"
  static let avatarsName = "notification-avatars"

  /// The signed-in account, as the extension needs it to fetch one event.
  struct Session: Codable, Equatable {
    var homeserver: String
    var userId: String
    var accessToken: String
    /// 32 random bytes, made once per install and kept across token
    /// refreshes, so a refresh does not orphan the files sealed under it.
    var fileKey: Data
  }

  /// One room as the app shows it.
  struct Room: Codable, Equatable {
    /// The chat this room is a leg of: the notification's thread, so a merged
    /// contact's legs stack as one conversation, as they do on Android.
    var chat: String
    var title: String
    /// The chat's picture, already an HTTP thumbnail URL.
    var avatar: String?
    var group: Bool
    /// The sound file the chat plays, one the user picked; in the App
    /// Group's `Library/Sounds`. Nil plays the default.
    var sound: String?
    /// The mute set for this chat on this phone, for `PushMute`; nil when
    /// there is none. Absent from a directory an older app wrote.
    var mute: Mute? = nil
    /// Set for an archived chat the user keeps archived: a message in it is
    /// not shown. A call still rings.
    var quiet: Bool? = nil
    /// Quiet hours do not hold for this chat.
    var bypassQuiet: Bool? = nil
  }

  /// The app's quiet hours, for `PushQuiet`: every day from [start] to [end],
  /// exclusive, in minutes since midnight on the phone's own clock.
  struct Quiet: Codable, Equatable {
    var start: Int
    var end: Int
    /// Whether a mention gets through.
    var mentions: Bool
    /// Show without a sound rather than not at all.
    var silent: Bool
  }

  /// A chat's mute as the homeserver does not know it: with an end, by
  /// network, by label hours, or mentions only. A mute the homeserver has as a
  /// push rule is not in here. The server sends no push for it, and a copy
  /// would outlive an unmute made on another device.
  ///
  /// `DeviceMute` in `weft_notify` writes it and evaluates it the same way.
  struct Mute: Codable, Equatable {
    /// The network is switched off: not even a mention gets through.
    var off: Bool? = nil
    /// Muted until it is turned on again.
    var muted: Bool? = nil
    /// Muted until then, in milliseconds since 1970.
    var until: Double? = nil
    /// The active hours of the chat's labels: muted while none is active.
    var hours: [Hours]? = nil
    /// Only a mention notifies.
    var mentionsOnly: Bool? = nil
    /// Whether a mention gets through a mute.
    var mentions: Bool
  }

  /// A label's active hours; `LabelSchedule` in `weft_notify`.
  struct Hours: Codable, Equatable {
    /// Monday is 1, Sunday 7.
    var days: [Int]
    /// Minutes since midnight, [end] exclusive.
    var start: Int
    var end: Int
    /// Minutes ahead of UTC.
    var offset: Int
  }

  /// The words a notification body is built from, in the app's language.
  struct Labels: Codable, Equatable {
    var hiddenPreview: String
    var image: String
    var video: String
    var audio: String
    var voice: String
    var file: String
    var location: String
    var sticker: String
    var poll: String
  }

  /// The bot of a connected network, whose reports about a sign-in the
  /// extension words itself; see `PushSignIn`.
  struct Bot: Codable, Equatable {
    /// What stands for the account in [bodyAccount].
    static let accountMark = "\u{fffc}"

    var network: String
    /// "WhatsApp is signed out".
    var title: String
    var body: String
    /// The same for one of several accounts, with [accountMark] in it.
    var bodyAccount: String
    /// The accounts connected there, as far as the app knows.
    var accounts: [String]
    /// The user switched the network's notifications off.
    var off: Bool? = nil
    /// "Open WhatsApp once", and why: the same three for an account the
    /// network signs out soon. Absent from a directory an older app wrote,
    /// which shows the bridge's own text.
    var awayTitle: String? = nil
    var awayBody: String? = nil
    var awayBodyAccount: String? = nil
  }

  struct Directory: Codable, Equatable {
    var showPreviews: Bool
    var labels: Labels
    var rooms: [String: Room]
    /// Whether a photo's notification shows the photo: previews on and the
    /// app lock off. Absent from a directory an older app wrote, which shows
    /// none.
    var showImages: Bool? = nil
    /// The names the user goes by, to tell a mention. Present only while a
    /// mention gets through one of the mutes or quiet hours.
    var names: [String]? = nil
    /// The app's main switch for notifications is off.
    var off: Bool? = nil
    var quiet: Quiet? = nil
    /// The networks' bots by user id. Absent from a directory an older app
    /// wrote, whose bots' messages are shown like any other.
    var bots: [String: Bot]? = nil
    /// The merged contacts by each of their accounts, for who wrote in a
    /// group. Absent from a directory an older app wrote.
    var people: [String: Person]? = nil
  }

  /// A merged contact as the app shows them, whichever account they write with.
  struct Person: Codable, Equatable {
    var name: String
    /// Already an HTTP thumbnail URL.
    var avatar: String? = nil
  }

  /// One exported room key, by session id.
  struct RoomKey: Codable, Equatable {
    /// The room the key was shared for; a key is never used outside it.
    var room: String
    /// `exportAtFirstKnownIndex`, unpadded base64.
    var key: String
  }

  struct RoomKeys: Codable, Equatable {
    var keys: [String: RoomKey]
  }

  // MARK: Sealing

  static func seal<T: Encodable>(_ value: T, key: Data) throws -> Data {
    let plain = try JSONEncoder().encode(value)
    guard let combined = try AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined else {
      throw CocoaError(.coderInvalidValue)
    }
    return combined
  }

  static func open<T: Decodable>(_ type: T.Type, from data: Data, key: Data) throws -> T {
    let box = try AES.GCM.SealedBox(combined: data)
    let plain = try AES.GCM.open(box, using: SymmetricKey(data: key))
    return try JSONDecoder().decode(type, from: plain)
  }

  static func newFileKey() -> Data {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
  }

  // MARK: Where

  /// `<team>.com.bostrot.weft.notifications`, from the target's Info.plist
  /// (`WeftNotificationKeychainGroup`, which Xcode expands from
  /// `$(AppIdentifierPrefix)`). Nil in a build without one.
  static func keychainGroup(bundle: Bundle = .main) -> String? {
    guard let group = bundle.object(forInfoDictionaryKey: "WeftNotificationKeychainGroup")
      as? String, !group.isEmpty, !group.hasPrefix("$(")
    else { return nil }
    return group
  }

  static func containerURL(fileManager: FileManager = .default) -> URL? {
    fileManager.containerURL(
      forSecurityApplicationGroupIdentifier: "group.com.bostrot.weft")
  }

  static func directoryURL(fileManager: FileManager = .default) -> URL? {
    containerURL(fileManager: fileManager)?.appendingPathComponent(
      directoryName, isDirectory: true)
  }

  static func avatarsURL(fileManager: FileManager = .default) -> URL? {
    containerURL(fileManager: fileManager)?
      .appendingPathComponent("Library/Caches", isDirectory: true)
      .appendingPathComponent(avatarsName, isDirectory: true)
  }

  /// The App Group's `Library/Sounds`, where the app keeps the sounds the
  /// user picked. iOS looks there for a sound named on a notification.
  static func soundsURL(fileManager: FileManager = .default) -> URL? {
    containerURL(fileManager: fileManager)?
      .appendingPathComponent("Library/Sounds", isDirectory: true)
  }

  /// [name] when it is a bare file name and the file is in [folder]; nil
  /// otherwise, which plays the default sound.
  static func playableSound(
    _ name: String?, in folder: URL?, fileManager: FileManager = .default
  ) -> String? {
    guard let name, let folder, !name.isEmpty, !name.hasPrefix("."),
      name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    else { return nil }
    let path = folder.appendingPathComponent(name).path
    return fileManager.fileExists(atPath: path) ? name : nil
  }

  // MARK: Keychain

  private static func baseQuery(group: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecAttrAccessGroup as String: group,
    ]
  }

  static func readSession(group: String) -> Session? {
    var query = baseQuery(group: group)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return try? JSONDecoder().decode(Session.self, from: data)
  }

  @discardableResult
  static func writeSession(_ session: Session, group: String) -> Bool {
    guard let data = try? JSONEncoder().encode(session) else { return false }
    let query = baseQuery(group: group)
    let update: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    let add = query.merging(update) { _, new in new }
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  static func deleteSession(group: String) {
    SecItemDelete(baseQuery(group: group) as CFDictionary)
  }

  // MARK: Files

  static func write<T: Encodable>(
    _ value: T, to name: String, key: Data, fileManager: FileManager = .default
  ) throws {
    guard let directory = directoryURL(fileManager: fileManager) else {
      throw CocoaError(.fileNoSuchFile)
    }
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    try seal(value, key: key).write(
      to: directory.appendingPathComponent(name),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func read<T: Decodable>(
    _ type: T.Type, from name: String, key: Data, fileManager: FileManager = .default
  ) -> T? {
    guard let url = directoryURL(fileManager: fileManager)?.appendingPathComponent(name),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? open(type, from: data, key: key)
  }

  /// Everything, gone: the keychain item, both files, the avatar cache. What
  /// signing out leaves behind for the extension is nothing.
  static func clear(group: String?, fileManager: FileManager = .default) {
    if let group { deleteSession(group: group) }
    if let directory = directoryURL(fileManager: fileManager) {
      try? fileManager.removeItem(at: directory)
    }
    if let avatars = avatarsURL(fileManager: fileManager) {
      try? fileManager.removeItem(at: avatars)
    }
  }
}
