import Intents
import UIKit

/// SiriKit calling: "Call Anna on Sennit", a Sennit call in the Phone app's
/// Recents or on a contact card, and a call started from CarPlay.
///
/// Siri resolves the person here and answers "continue in app"; iOS then
/// hands the intent back as an `NSUserActivity` (to the scene, or to the app
/// delegate when there is none), and [WeftCallIntents.continueActivity]
/// places the call through Dart's `CallService`, which reports it to CallKit
/// through `WeftCallManager` like any call placed in the app. One path, so a
/// call from the car rings, connects and ends exactly like one from a chat.
///
/// Sennit calls one person at a time, so a group or more than one contact is
/// refused. The chat id rides as the contact's custom identifier; from
/// Recents iOS knows only the CallKit handle, the peer's Matrix id, and Dart
/// finds the conversation from that.
final class WeftCallIntentHandler: NSObject, INStartCallIntentHandling {
  static let shared = WeftCallIntentHandler()

  private let siri = WeftSiriChannel.shared

  func resolveContacts(
    for intent: INStartCallIntent,
    with completion: @escaping ([INStartCallContactResolutionResult]) -> Void
  ) {
    guard let contacts = intent.contacts, !contacts.isEmpty else {
      return completion([.needsValue()])
    }
    guard contacts.count == 1, let contact = contacts.first else {
      return completion([.unsupported(forReason: .multipleContactsUnsupported)])
    }
    if let chatId = contact.customIdentifier, !chatId.isEmpty {
      return completion([.success(with: contact)])
    }
    // From Recents: the handle CallKit was given is a Matrix id.
    if let handle = contact.personHandle?.value, handle.hasPrefix("@") {
      return completion([.success(with: contact)])
    }
    let query = contact.displayName
    siri.call("recipients", ["query": query, "callable": true]) { value in
      let people = ((value as? [[String: Any]]) ?? []).compactMap { match -> INPerson? in
        guard let chatId = match["chatId"] as? String else { return nil }
        return INPerson(
          personHandle: INPersonHandle(value: chatId, type: .unknown),
          nameComponents: nil, displayName: match["title"] as? String ?? query, image: nil,
          contactIdentifier: nil, customIdentifier: chatId)
      }
      switch people.count {
      case 0: completion([.unsupported(forReason: .noContactFound)])
      case 1: completion([.success(with: people[0])])
      default: completion([.disambiguation(with: people)])
      }
    }
  }

  func resolveCallCapability(
    for intent: INStartCallIntent,
    with completion: @escaping (INStartCallCallCapabilityResolutionResult) -> Void
  ) {
    completion(.success(with: intent.callCapability == .videoCall ? .videoCall : .audioCall))
  }

  func resolveDestinationType(
    for intent: INStartCallIntent,
    with completion: @escaping (INCallDestinationTypeResolutionResult) -> Void
  ) {
    // Voicemail and emergency calls are the Phone app's.
    switch intent.destinationType {
    case .normal, .unknown: completion(.success(with: .normal))
    default: completion(.unsupported())
    }
  }

  func handle(
    intent: INStartCallIntent,
    completion: @escaping (INStartCallIntentResponse) -> Void
  ) {
    let activity = NSUserActivity(activityType: NSStringFromClass(INStartCallIntent.self))
    completion(INStartCallIntentResponse(code: .continueInApp, userActivity: activity))
  }
}

enum WeftCallIntents {
  /// Places the call an `INStartCallIntent` activity asks for. False when
  /// the activity is something else, so the caller passes it on.
  static func continueActivity(_ activity: NSUserActivity) -> Bool {
    guard let intent = activity.interaction?.intent as? INStartCallIntent else { return false }
    let contact = intent.contacts?.first
    place(
      chatId: contact?.customIdentifier,
      handle: contact?.personHandle?.value,
      video: intent.callCapability == .videoCall)
    return true
  }

  /// Asks Dart to call the conversation [chatId], or the person behind the
  /// Matrix id [handle]. Shared with CarPlay's Calls list.
  static func place(
    chatId: String?, handle: String?, video: Bool,
    completion: ((Bool) -> Void)? = nil
  ) {
    WeftEngine.shared.start()
    var arguments: [String: Any] = ["video": video]
    if let chatId, !chatId.isEmpty { arguments["chatId"] = chatId }
    if let handle, !handle.isEmpty { arguments["handle"] = handle }
    WeftSiriChannel.shared.call("startCall", arguments, timeout: 30) { value in
      completion?((value as? Bool) == true)
    }
  }
}
