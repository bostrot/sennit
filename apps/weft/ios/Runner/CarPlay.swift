import CarPlay
import UIKit

/// Sennit in CarPlay: two lists in a tab bar, and nothing else on screen.
///
/// **Chats** lists the recent conversations as `CPMessageListItem`s: unread
/// ones marked, muted ones with the mute glyph, the newest line as the
/// detail (or "New message" with previews off — Dart words it). Tapping one
/// hands it to Siri, which reads the conversation and offers to reply; that
/// is the in-app `INSearchForMessagesIntent` / `INSendMessageIntent` handling
/// in `SiriIntents.swift`, with the conversation's id.
///
/// **Calls** lists the conversations that can carry a call (one-to-one, with
/// a Matrix peer). Tapping one places the call through the same path as
/// Siri's "Call Anna on Sennit" (`WeftCallIntents.place`): Dart's
/// `CallService`, reported to CallKit, which shows the call in the car.
///
/// Every row comes from Dart (`carPlayChats` on `com.bostrot.weft/siri`), so
/// connecting starts the engine. The lists are refreshed while the car is
/// connected; Dart answers from the inbox it already holds in memory.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  private static let refreshSeconds: TimeInterval = 10

  private var interfaceController: CPInterfaceController?
  private var chatsTemplate: CPListTemplate?
  private var callsTemplate: CPListTemplate?
  private var timer: Timer?
  private var lastRows: [[String: Any]]?
  /// One question at a time: while Dart is not up, a question waits for it,
  /// and a tick every ten seconds would otherwise queue one after another.
  private var asking = false
  /// Questions in a row that Dart was not up to answer.
  private var unanswered = 0

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didConnect interfaceController: CPInterfaceController
  ) {
    self.interfaceController = interfaceController
    WeftEngine.shared.start()

    let chats = CPListTemplate(
      title: Self.text("SennitCarPlayChats", "Chats"), sections: [])
    chats.tabTitle = chats.title
    chats.tabImage = UIImage(systemName: "message.fill")
    chats.emptyViewTitleVariants = [Self.text("SennitCarPlayLoading", "Loading conversations…")]
    let calls = CPListTemplate(
      title: Self.text("SennitCarPlayCalls", "Calls"), sections: [])
    calls.tabTitle = calls.title
    calls.tabImage = UIImage(systemName: "phone.fill")
    calls.emptyViewTitleVariants = chats.emptyViewTitleVariants
    chatsTemplate = chats
    callsTemplate = calls

    let root = CPTabBarTemplate(templates: [chats, calls])
    interfaceController.setRootTemplate(root, animated: false, completion: nil)

    refresh()
    let timer = Timer(timeInterval: Self.refreshSeconds, repeats: true) { [weak self] _ in
      self?.refresh()
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnect interfaceController: CPInterfaceController
  ) {
    timer?.invalidate()
    timer = nil
    self.interfaceController = nil
    chatsTemplate = nil
    callsTemplate = nil
    lastRows = nil
    asking = false
    unanswered = 0
  }

  /// A call from Recents or Siri while the car is the only scene.
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    _ = WeftCallIntents.continueActivity(userActivity)
  }

  // MARK: Rows

  private func refresh() {
    guard !asking else { return }
    asking = true
    WeftSiriChannel.shared.call("carPlayChats") { [weak self] value in
      guard let self else { return }
      self.asking = false
      guard self.interfaceController != nil else { return }
      guard let rows = value as? [[String: Any]] else {
        // Dart up without rows is an inbox still loading. Dart not up is
        // signed out, or a start slower than the first question waits.
        self.unanswered = WeftSiriChannel.shared.ready ? 0 : self.unanswered + 1
        if self.lastRows == nil, self.unanswered > 1 {
          let hint = [Self.text("SennitCarPlaySignIn", "Open Sennit on your iPhone to sign in.")]
          self.chatsTemplate?.emptyViewTitleVariants = hint
          self.callsTemplate?.emptyViewTitleVariants = hint
        }
        return
      }
      self.unanswered = 0
      guard !Self.same(rows, self.lastRows) else { return }
      self.lastRows = rows
      self.show(rows)
    }
  }

  private func show(_ rows: [[String: Any]]) {
    guard let chats = chatsTemplate, let calls = callsTemplate else { return }
    let empty = [Self.text("SennitCarPlayNoChats", "No conversations yet")]
    chats.emptyViewTitleVariants = empty
    calls.emptyViewTitleVariants = empty

    let limit = min(CPListTemplate.maximumItemCount, 24)
    let messageItems = rows.prefix(limit).compactMap(Self.messageItem)
    chats.updateSections([CPListSection(items: messageItems)])

    let callable = rows.filter { $0["callable"] as? Bool == true }.prefix(limit)
    let callItems = callable.map { row -> CPListItem in
      let item = CPListItem(
        text: row["title"] as? String ?? "", detailText: nil,
        image: UIImage(systemName: "phone.circle.fill"))
      let chatId = row["chatId"] as? String
      item.handler = { [weak self] _, done in
        WeftCallIntents.place(chatId: chatId, handle: nil, video: false) { placed in
          if !placed { self?.callFailed() }
        }
        done()
      }
      return item
    }
    calls.updateSections([CPListSection(items: Array(callItems))])
  }

  private static func messageItem(_ row: [String: Any]) -> CPMessageListItem? {
    guard let chatId = row["chatId"] as? String else { return nil }
    let leading = CPMessageListItemLeadingConfiguration(
      leadingItem: .none, leadingImage: nil, unread: row["unread"] as? Bool ?? false)
    let trailing = CPMessageListItemTrailingConfiguration(
      trailingItem: (row["muted"] as? Bool ?? false) ? .mute : .none, trailingImage: nil)
    let detail = row["text"] as? String
    return CPMessageListItem(
      conversationIdentifier: chatId, text: row["title"] as? String ?? "",
      leadingConfiguration: leading, trailingConfiguration: trailing,
      detailText: detail?.isEmpty == false ? detail : nil,
      trailingText: (row["timestamp"] as? NSNumber).map(Self.time))
  }

  private func callFailed() {
    guard let interfaceController else { return }
    let ok = CPAlertAction(title: Self.text("SennitCarPlayOk", "OK"), style: .cancel) {
      [weak interfaceController] _ in
      interfaceController?.dismissTemplate(animated: true, completion: nil)
    }
    let alert = CPAlertTemplate(
      titleVariants: [Self.text("SennitCarPlayCallFailed", "The call could not be started.")],
      actions: [ok])
    interfaceController.presentTemplate(alert, animated: true, completion: nil)
  }

  // MARK: Helpers

  /// Today's time, or the date for anything older, in the phone's format.
  private static func time(_ millis: NSNumber) -> String {
    let date = Date(timeIntervalSince1970: millis.doubleValue / 1000)
    let calendar = Calendar.current
    return calendar.isDateInToday(date)
      ? DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
      : DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .none)
  }

  private static func same(_ a: [[String: Any]], _ b: [[String: Any]]?) -> Bool {
    guard let b else { return false }
    return (a as NSArray).isEqual(to: b)
  }

  /// CarPlay's words: `Info.plist` keys translated in every
  /// `InfoPlist.strings`, like the push extension's, because they have to be
  /// there before Dart is. `object(forInfoDictionaryKey:)` answers the
  /// translation.
  private static func text(_ key: String, _ english: String) -> String {
    Bundle.main.object(forInfoDictionaryKey: key) as? String ?? english
  }
}
