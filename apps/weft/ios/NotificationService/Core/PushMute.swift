import Foundation

/// Whether a chat muted on this phone keeps a push quiet: the extension's
/// copy of `notificationsOffBy` in `weft_notify`, which decides for every
/// message while Sennit runs.
///
/// Pure, so the decision is tested without a device.
enum PushMute {
  /// Whether [mute] keeps a message quiet at [now].
  static func silences(
    _ mute: WeftNotificationShare.Mute, at now: Date, mentioned: Bool
  ) -> Bool {
    if mute.off == true { return true }
    if !(mentioned && mute.mentions) {
      if mute.muted == true { return true }
      if let until = mute.until, now.timeIntervalSince1970 * 1000 < until { return true }
      if let hours = mute.hours, !hours.isEmpty, !hours.contains(where: { isActive($0, at: now) }) {
        return true
      }
    }
    return mute.mentionsOnly == true && !mentioned
  }

  /// Whether [hours] are on at [now]; `LabelSchedule.isActiveAt`. An end
  /// before the start runs past midnight and belongs to the day it began on;
  /// equal ones are the whole day.
  static func isActive(_ hours: WeftNotificationShare.Hours, at now: Date) -> Bool {
    let day = 24 * 60
    let minutes = Int((now.timeIntervalSince1970 / 60).rounded(.down)) + hours.offset
    let minute = ((minutes % day) + day) % day
    let days = (minutes - minute) / day
    // 1 January 1970 was a Thursday.
    let today = (((days + 3) % 7) + 7) % 7 + 1
    let yesterday = today == 1 ? 7 : today - 1
    let start = hours.start % day
    let end = hours.end % day
    if start == end { return hours.days.contains(today) }
    if start < end { return hours.days.contains(today) && minute >= start && minute < end }
    return (hours.days.contains(today) && minute >= start)
      || (hours.days.contains(yesterday) && minute < end)
  }

  /// Whether [event], readable, mentions the user: named in `m.mentions`, or
  /// by id, by one of [names] or with `@room` in the text, as `mentionsUser`
  /// reads it.
  static func mentions(_ event: [String: Any]?, userId: String, names own: [String]) -> Bool {
    guard let content = event?["content"] as? [String: Any] else { return false }
    if let mentions = content["m.mentions"] as? [String: Any] {
      if mentions["room"] as? Bool == true { return true }
      if (mentions["user_ids"] as? [String])?.contains(userId) == true { return true }
    }
    guard let body = content["body"] as? String else { return false }
    return names(["@room", userId] + own, in: body)
  }

  /// Whether one of [needles] stands in [text] as a whole word, in any case.
  static func names(_ needles: [String], in text: String) -> Bool {
    let haystack = Array(text.lowercased().utf16)
    return needles.contains { name in
      let needle = Array(
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf16)
      guard needle.count >= 2, haystack.count >= needle.count else { return false }
      return (0...(haystack.count - needle.count)).contains { i in
        let end = i + needle.count
        return haystack[i..<end].elementsEqual(needle)
          && (i == 0 || !isWord(haystack[i - 1]))
          && (end == haystack.count || !isWord(haystack[end]))
      }
    }
  }

  /// ASCII letters, digits, `_`, and everything beyond ASCII.
  private static func isWord(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return true
    default: return unit > 0x7F
    }
  }
}
