import Foundation

/// What one push notification says, decided from what the extension could
/// learn — pure, so the decisions are tested without a device.
///
/// It follows `NotificationContent.forMessage` in `weft_notify`, which is what
/// Android shows for the same message:
///
/// - A direct chat is titled with the person, under the name the app shows for
///   them (a nickname, an address-book name), and the person's picture is the
///   chat's; the room member's own name and picture are the fallback.
/// - A group is titled with the group, the sender is the member, under the
///   name and picture of the merged contact the account belongs to, and the
///   group's own picture is the conversation's, not the face of whoever wrote.
/// - With previews off the body is the app's "New message" in the app's
///   language, and the names and pictures stay: Android's "hide sensitive
///   content", not iOS's "hide previews". iOS's own preview setting still
///   applies on top and hides the sender too.
struct PushPresentation: Equatable {
  var threadId: String
  /// The chat's title: the person in a direct chat, the group otherwise.
  var title: String
  var senderId: String
  var senderName: String
  var body: String
  var isGroup: Bool
  /// The sender's picture: an `mxc://` URI or an HTTP URL already resolved.
  var senderAvatar: String?
  /// A group's own picture, the same way.
  var groupAvatar: String?
  /// The sound file the chat plays, as the app listed it; nil for the default.
  var sound: String? = nil

  /// Longest body a notification carries, as `kMaxNotificationBodyLength`.
  static let maxBodyLength = 240

  struct Member: Equatable {
    var displayName: String?
    var avatar: String?
  }

  /// [event] is the event as the server returned it; [decrypted] the
  /// plaintext of an `m.room.encrypted` one, or nil when it could not be read.
  /// [roomName] and [roomAvatar] come from room state, for a room the app had
  /// not listed yet.
  static func make(
    roomId: String,
    event: [String: Any],
    decrypted: [String: Any]?,
    member: Member?,
    room: WeftNotificationShare.Room?,
    roomName: String?,
    roomAvatar: String?,
    directory: WeftNotificationShare.Directory?,
    fallbackBody: String
  ) -> PushPresentation {
    let senderId = event["sender"] as? String ?? ""
    let person = directory?.people?[senderId]
    let memberName =
      person.map(\.name).flatMap(nonEmpty) ?? member?.displayName.flatMap(nonEmpty)
    let memberAvatar = person?.avatar.flatMap(nonEmpty) ?? member?.avatar.flatMap(nonEmpty)
    // A room the app has not listed is a group only if it has a name; a
    // direct chat on Matrix is an unnamed room.
    let isGroup = room?.group ?? (roomName.flatMap(nonEmpty) != nil)
    let localpart = localpartOf(senderId)

    let title: String
    let senderName: String
    let senderAvatar: String?
    if isGroup {
      title = room.map(\.title).flatMap(nonEmpty) ?? roomName.flatMap(nonEmpty)
        ?? memberName ?? localpart
      senderName = memberName ?? localpart
      senderAvatar = memberAvatar
    } else {
      senderName = room.map(\.title).flatMap(nonEmpty) ?? memberName ?? localpart
      title = senderName
      senderAvatar = room?.avatar.flatMap(nonEmpty) ?? memberAvatar
    }

    let showPreviews = directory?.showPreviews ?? false
    var body = fallbackBody
    if let directory {
      if !showPreviews {
        body = directory.labels.hiddenPreview
      } else {
        let readable = (event["type"] as? String) == "m.room.encrypted" ? decrypted : event
        if let readable, let rendered = render(
          readable, labels: directory.labels, people: directory.people ?? [:])
        {
          body = rendered
        }
      }
    }

    return PushPresentation(
      threadId: room?.chat ?? roomId,
      title: title,
      senderId: senderId,
      senderName: senderName,
      body: truncate(body),
      isGroup: isGroup,
      senderAvatar: senderAvatar,
      groupAvatar: isGroup ? (room?.avatar.flatMap(nonEmpty) ?? roomAvatar.flatMap(nonEmpty)) : nil,
      sound: room?.sound
    )
  }

  /// A message's text, per kind, as `renderNotificationBody` renders it; nil
  /// for anything that is not a message, which keeps the generic text.
  static func render(
    _ event: [String: Any], labels: WeftNotificationShare.Labels,
    people: [String: WeftNotificationShare.Person] = [:]
  ) -> String? {
    let type = event["type"] as? String
    guard type == "m.room.message" || type == "m.sticker" || isPoll(type),
      var content = event["content"] as? [String: Any]
    else { return nil }
    // An edit notifies with what the message says now.
    if let relation = content["m.relates_to"] as? [String: Any],
      relation["rel_type"] as? String == "m.replace",
      let replacement = content["m.new_content"] as? [String: Any]
    {
      content = replacement
    }
    if isPoll(type) {
      let start = content["org.matrix.msc3381.poll.start"] as? [String: Any]
        ?? content["m.poll.start"] as? [String: Any]
      let question = start?["question"] as? [String: Any]
      let text = (question?["body"] as? String ?? question?["org.matrix.msc1767.text"] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return "📊 " + (text.flatMap(nonEmpty) ?? labels.poll)
    }
    let body = stripReplyFallback(content["body"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if type == "m.sticker" { return labelled(labels.sticker, body) }
    switch content["msgtype"] as? String {
    case "m.image": return labelled(labels.image, body)
    case "m.video": return labelled(labels.video, body)
    case "m.file": return labelled(labels.file, body)
    case "m.audio":
      let voice = content["org.matrix.msc3245.voice"] != nil || content["m.voice"] != nil
      return voice ? labels.voice : labelled(labels.audio, body)
    case "m.location": return labels.location
    default:
      return body.isEmpty
        ? nil : renameMentions(body, html: content["formatted_body"] as? String, people: people)
    }
  }

  private static let mentionLink = try? NSRegularExpression(
    pattern: "<a href=\"https://matrix\\.to/#/([^\"?]+)[^\"]*\">([^<]+)</a>")

  /// [body] with the merged contacts it mentions called what the user calls
  /// them, as `mentionNamesIn` in `weft_richtext` does. Whom it mentions is
  /// told from the links in [html], never from a name alone.
  static func renameMentions(
    _ body: String, html: String?, people: [String: WeftNotificationShare.Person]
  ) -> String {
    guard !people.isEmpty, let html, let mentionLink else { return body }
    let source = html as NSString
    var out = ""
    var rest = Substring(body)
    for match in mentionLink.matches(
      in: html, range: NSRange(location: 0, length: source.length))
    {
      let user = source.substring(with: match.range(at: 1))
      let label = source.substring(with: match.range(at: 2))
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&amp;", with: "&")
      guard let person = people[user.removingPercentEncoding ?? user],
        let name = nonEmpty(person.name), let range = rest.range(of: label)
      else { continue }
      out += rest[..<range.lowerBound] + (label.hasPrefix("@") ? "@" : "") + name
      rest = rest[range.upperBound...]
    }
    return out + rest
  }

  private static func isPoll(_ type: String?) -> Bool {
    type == "org.matrix.msc3381.poll.start" || type == "m.poll.start"
  }

  /// Drops a reply's quoted fallback (`> <@alice:x> …` lines and the blank
  /// line after them), so the notification reads the answer.
  static func stripReplyFallback(_ body: String) -> String {
    guard body.hasPrefix("> ") else { return body }
    let lines = body.components(separatedBy: "\n")
    guard let firstOwn = lines.firstIndex(where: { !$0.hasPrefix(">") }) else { return body }
    var rest = lines[firstOwn...]
    if rest.first?.isEmpty == true { rest = rest.dropFirst() }
    return rest.joined(separator: "\n")
  }

  private static func labelled(_ label: String, _ body: String) -> String {
    body.isEmpty ? label : "\(label) · \(body)"
  }

  static func truncate(_ text: String) -> String {
    guard text.count > maxBodyLength else { return text }
    return String(text.prefix(maxBodyLength - 1)) + "…"
  }

  static func localpartOf(_ userId: String) -> String {
    guard userId.hasPrefix("@"), let colon = userId.firstIndex(of: ":") else { return userId }
    return String(userId[userId.index(after: userId.startIndex)..<colon])
  }

  private static func nonEmpty(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
