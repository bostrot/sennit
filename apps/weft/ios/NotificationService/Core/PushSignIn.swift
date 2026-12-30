import Foundation

/// What a bridge bot's message says about an account's sign-in, for a push
/// that arrives while Sennit is closed; `BridgeStateReport` in `weft_matrix`.
///
/// Bridges write their state into their own chat, in English and meant for
/// whoever runs them. Of those messages only a sign-in that is lost, or soon
/// will be, is the user's business, and it is said in the app's words.
struct PushSignIn: Equatable {
  /// The account on the bridge.
  var loginId: String
  /// The account as its owner knows it.
  var account: String?
  var signIn: SignIn

  enum SignIn: Equatable {
    /// The network ended it: only signing in again helps.
    case lost
    case connected
    /// Still signed in, but the network ends that soon unless its app on the
    /// phone is opened.
    case phoneAway
    /// The user signed the account out of the bridge.
    case signedOut
    /// A short outage, a restart, an error the bridge retries.
    case other
  }

  /// Reads a bot's message [content], or nil when it is not such a report —
  /// or one that asks for something else only the phone can do while the
  /// sign-in still holds, which nothing else would say.
  static func of(_ content: [String: Any]?) -> PushSignIn? {
    guard let state = content?["fi.mau.bridge_state"] as? [String: Any],
      let loginId = state["remote_id"] as? String, !loginId.isEmpty
    else { return nil }
    let event = state["state_event"] as? String
    let phoneAway = state["error"] as? String == "wa-phone-offline"
    if event != "BAD_CREDENTIALS", !phoneAway, state["user_action"] as? String == "OPEN_NATIVE" {
      return nil
    }
    let name = (state["remote_name"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let signIn: SignIn
    switch event {
    case "BAD_CREDENTIALS": signIn = .lost
    case "LOGGED_OUT": signIn = .signedOut
    // Said as an outage, which it is not.
    case _ where phoneAway: signIn = .phoneAway
    case "CONNECTED", "BACKFILLING": signIn = .connected
    default: signIn = .other
    }
    return PushSignIn(loginId: loginId, account: name?.isEmpty == false ? name : nil, signIn: signIn)
  }

  /// Whether a loss, or the warning before it, is news, by the reports about the same account around it:
  /// [before] newest first, [after] in any order. Not when the bridge only
  /// repeats itself, as it does after a restart, nor when the account is
  /// already back.
  func isNews(before: [PushSignIn], after: [PushSignIn]) -> Bool {
    guard signIn == .lost || signIn == .phoneAway else { return false }
    // Solved since, or another report has taken this one's place.
    if after.contains(where: {
      $0.loginId == loginId && $0.signIn != .other && $0.signIn != signIn
    }) {
      return false
    }
    return before.first { $0.loginId == loginId && $0.signIn != .other }?.signIn != signIn
  }

  /// The notification about it, by [bot]'s words; nil when it has none for it.
  func notice(_ bot: WeftNotificationShare.Bot) -> Notice? {
    let away = signIn == .phoneAway
    guard let title = away ? bot.awayTitle : bot.title,
      var body = away ? bot.awayBody : bot.body,
      let bodyAccount = away ? bot.awayBodyAccount : bot.bodyAccount
    else { return nil }
    if let account, bot.accounts.contains(where: { $0 != loginId }) {
      body = bodyAccount.replacingOccurrences(
        of: WeftNotificationShare.Bot.accountMark, with: account)
    }
    // Strictly encoded: a plus sign in a query is a space to whoever reads it.
    let login = loginId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? loginId
    return Notice(
      id: Self.stableId("\(bot.network)|\(loginId)"), title: title, body: body,
      link: "weft://bridges/\(away ? "phone" : "signin")?network=\(bot.network)&login=\(login)",
      quiet: away)
  }

  struct Notice: Equatable {
    /// The id the app posts and removes the same notification under.
    var id: Int
    var title: String
    var body: String
    var link: String
    /// Shown without a sound at any time: the warning, which can wait.
    var quiet = false
    /// Set when quiet hours hold it: shown this long from now.
    var delay: TimeInterval? = nil

    /// What `flutter_local_notifications` recognises its own notifications
    /// by, so that a tap reaches the app with [link]. Nothing is shown while
    /// Sennit is in front: the notice above the chats says it there.
    var userInfo: [String: Any] {
      [
        "NotificationId": id, "payload": link, "presentAlert": false, "presentSound": false,
        "presentBadge": false, "presentBanner": false, "presentList": false,
      ]
    }
  }

  /// `stableNotificationId` in the app.
  static func stableId(_ key: String) -> Int {
    var hash: UInt32 = 0x811c_9dc5
    for unit in key.utf16 {
      hash = (hash ^ UInt32(unit)) &* 0x0100_0193
    }
    let folded = Int(hash & 0x7fff_ffff)
    return folded == 0 ? 1 : folded
  }
}
