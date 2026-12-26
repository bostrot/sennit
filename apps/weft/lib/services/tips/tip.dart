/// A feature the chat list or the Discover page may point out, best first.
///
/// The name is stored; renaming one shows it again to everybody.
enum Tip {
  quietHours,
  replyReminders,
  mergedChats,
  keepArchived,
  sync,
  snooze,
  voiceAsText,
  widgets,
  appLock,
  searchByMeaning;

  /// Turned on right where it is shown, rather than on the page it is set on.
  bool get oneTap => switch (this) {
    quietHours || replyReminders || keepArchived || sync => true,
    _ => false,
  };

  static Tip? byName(String? name) => values.asNameMap()[name];
}

/// Where a tip's feature stands for this user, on this device.
enum TipUse {
  /// Not on this platform, or nothing it could do here.
  unavailable,

  /// On, or it was at some point.
  used,

  /// The user has switched it off, or said no elsewhere: no tip any more, but
  /// still on the Discover page.
  declined,

  /// Never touched.
  unused,
}

/// One tip as the rules see it.
class TipCase {
  const TipCase({required this.use, this.fits = false, this.costsPro = false});

  const TipCase.unavailable() : this(use: TipUse.unavailable);

  final TipUse use;

  /// Whether what the user does speaks for it.
  final bool fits;

  /// Whether it has to be bought first.
  final bool costsPro;
}
