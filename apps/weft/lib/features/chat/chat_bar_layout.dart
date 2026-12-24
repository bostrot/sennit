import 'package:flutter/painting.dart';

/// The chat bar's verbs that can step back into the overflow menu when the
/// bar is too narrow to carry them beside the name.
///
/// In the order they give way: merging is the rarest thing done from a
/// conversation, searching it the next. The call stays a button whatever the
/// width, and so does the menu that takes the others in.
enum ChatBarVerb { merge, search }

/// How the phone's chat bar spends its width.
typedef ChatBarLayout = ({
  /// Verbs drawn as menu items rather than as buttons.
  Set<ChatBarVerb> folded,

  /// The tight variant: no gap after the back arrow and a smaller frame
  /// around the face, so every pixel goes to the name.
  bool tight,
});

/// From this width on, a bar of floating pills has room for more buttons than
/// the call and the menu.
const double kChatBarRoomy = 600;

/// The width of one toolbar button.
const double chatBarButtonWidth = 48;

/// The back arrow's slot, where there is one.
const double chatBarLeadingWidth = 56;

/// The face's frame in the roomy and the tight bar.
const double chatBarAvatarBox = 48;
const double chatBarAvatarBoxTight = 40;

/// The gap between the face and the name.
const double chatBarAvatarGap = 8;

/// How many characters of the name the bar keeps room for before it starts
/// folding verbs away. Twelve is enough to read a first name and the start of
/// a surname, which is what tells two conversations apart.
const int chatBarMinTitleChars = 12;

/// The room the name needs, at the reader's text size.
///
/// An estimate rather than a measurement — the bar is laid out before the name
/// is — at a little over half an em per character, which is what a bold
/// Latin name averages. The scale is capped where [AppBar] caps its title's,
/// so a 2x reader is not given room for a name the bar never draws that big.
double chatBarMinTitleWidth(TextScaler scaler, double fontSize) =>
    chatBarMinTitleChars *
    scaler.clamp(maxScaleFactor: chatBarTitleMaxScale).scale(fontSize) *
    0.58;

/// The largest text scale [AppBar] lets its title take.
const double chatBarTitleMaxScale = 1.34;

/// How many characters of the name the face gives way for.
const int chatBarMinTitleCharsBesideFace = 8;

/// Whether the face still fits in a bar [width] wide that also carries the
/// sign for unverified devices, beside [buttons] buttons more.
///
/// The sign is a warning and stays; on the narrowest phone, or in large text,
/// it would take the last of the name. The name says who this is, so the face
/// goes first.
bool chatBarHasFace({
  required double width,
  required bool hasLeading,
  required int buttons,
  required TextScaler scaler,
  required double fontSize,
}) =>
    width -
        (hasLeading ? chatBarLeadingWidth : 0) -
        chatBarAvatarBoxTight -
        chatBarAvatarGap -
        chatBarButtonWidth * (buttons + 1) >=
    chatBarMinTitleWidth(scaler, fontSize) *
        chatBarMinTitleCharsBesideFace /
        chatBarMinTitleChars;

/// Decides which verbs fold and whether the bar draws tight, for a bar
/// [width] wide.
///
/// The roomy bar, with every verb a button, when the name still gets
/// [minTitleWidth] beside them. Otherwise the tight bar, folding verbs into
/// the menu in [ChatBarVerb]'s order until the name has its room, or until
/// nothing is left to fold.
ChatBarLayout chatBarLayout({
  required double width,
  required bool hasLeading,
  required double minTitleWidth,
  required bool hasMenuAnyway,
  bool hasSign = false,
}) {
  final leading = hasLeading ? chatBarLeadingWidth : 0.0;
  // The call, the menu when something else already puts one there, and the
  // sign for unverified devices.
  final fixed =
      chatBarButtonWidth * (1 + (hasMenuAnyway ? 1 : 0) + (hasSign ? 1 : 0));

  final roomy =
      width -
      leading -
      // The toolbar's own gap before the title.
      16 -
      chatBarAvatarBox -
      chatBarAvatarGap -
      fixed -
      chatBarButtonWidth * ChatBarVerb.values.length;
  if (roomy >= minTitleWidth) return (folded: const {}, tight: false);

  final folded = <ChatBarVerb>{};
  double room() {
    final buttons = ChatBarVerb.values.length - folded.length;
    // Folding anything brings the menu, if it was not there already.
    final menu = folded.isNotEmpty && !hasMenuAnyway ? chatBarButtonWidth : 0;
    return width -
        leading -
        (hasLeading ? 0 : 16) -
        chatBarAvatarBoxTight -
        chatBarAvatarGap -
        fixed -
        menu -
        chatBarButtonWidth * buttons;
  }

  for (final verb in ChatBarVerb.values) {
    if (room() >= minTitleWidth) break;
    folded.add(verb);
  }
  return (folded: folded, tight: true);
}
