import Foundation

/// How a push for a message is shown.
enum PushDelivery: Equatable {
  case alert
  /// In Notification Center without a sound and without lighting the screen.
  case silent
  case nothing

  /// By everything the app would hold the message to: the main switch, an
  /// archived chat that stays so, the chat's mute, quiet hours. In that order, as `evaluateNotification` has it.
  ///
  /// Without a [directory], missing or unreadable, the push is shown: an
  /// unwanted notification is better than a lost one.
  static func of(
    _ directory: WeftNotificationShare.Directory?, roomId: String, at now: Date,
    in zone: TimeZone, mentioned: Bool
  ) -> PushDelivery {
    guard let directory else { return .alert }
    if directory.off == true { return .nothing }
    let room = directory.rooms[roomId]
    // Archived and kept there: not even a mention.
    if room?.quiet == true { return .nothing }
    if let mute = room?.mute, PushMute.silences(mute, at: now, mentioned: mentioned) {
      return .nothing
    }
    guard let quiet = directory.quiet, room?.bypassQuiet != true,
      !(mentioned && quiet.mentions), PushQuiet.isActive(quiet, at: now, in: zone)
    else { return .alert }
    return quiet.silent ? .silent : .nothing
  }
}

/// The app's quiet hours; `QuietHours` in `weft_notify`.
enum PushQuiet {
  /// How long from [now] until [quiet] ends.
  static func remaining(
    _ quiet: WeftNotificationShare.Quiet, at now: Date, in zone: TimeZone
  ) -> TimeInterval {
    let local = now.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: now))
    let second = local.truncatingRemainder(dividingBy: 86400)
    let left = Double(quiet.end % (24 * 60)) * 60 - second
    return left > 0 ? left : left + 86400
  }

  /// Whether [quiet] is on at [now] on a clock in [zone]. An end before the
  /// start runs past midnight; equal ones are no quiet hours.
  static func isActive(
    _ quiet: WeftNotificationShare.Quiet, at now: Date, in zone: TimeZone
  ) -> Bool {
    let day = 24 * 60
    let start = quiet.start % day
    let end = quiet.end % day
    if start == end { return false }
    // By the zone's offset at this moment, so summer time is in it.
    let seconds = Int(now.timeIntervalSince1970.rounded(.down)) + zone.secondsFromGMT(for: now)
    let minute = (((seconds % 86400) + 86400) % 86400) / 60
    if start < end { return minute >= start && minute < end }
    return minute >= start || minute < end
  }
}
