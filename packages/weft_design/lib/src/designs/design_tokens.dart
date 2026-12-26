import 'package:flutter/material.dart';

import '../tokens.dart';

/// The outline of an avatar.
enum WeftAvatarShape { circle, squircle }

/// How a message from someone else is set apart from the page.
enum WeftIncomingFrame {
  /// In a bubble, like the user's own.
  bubble,

  /// Straight on the page, under its sender's name.
  plain,
}

/// Where a merged conversation names the network of a message.
enum WeftNetworkMark {
  /// A coloured edge and a caption on every bubble.
  bubble,

  /// A line between two messages, only where the network changes.
  change,

  /// A badge on the sender's avatar.
  avatar,
}

/// One conversation in the list on a touch surface. The Mac's rows are the
/// platform's and stay out of this.
@immutable
class WeftChatRowStyle {
  const WeftChatRowStyle({
    this.avatarSize = 46,
    this.padding = const EdgeInsets.symmetric(
      horizontal: WeftSpace.md,
      vertical: WeftSpace.md,
    ),
    this.radius = WeftRadius.allLg,
    this.titleWeight = FontWeight.w600,
    this.unreadTitleWeight = FontWeight.w700,
  });

  final double avatarSize;
  final EdgeInsets padding;

  /// Of the fill behind a selected or hovered row.
  final BorderRadius radius;
  final FontWeight titleWeight;
  final FontWeight unreadTitleWeight;
}

/// Messages in a conversation.
@immutable
class WeftMessageStyle {
  const WeftMessageStyle({
    this.incoming = WeftIncomingFrame.bubble,
    this.networkMark = WeftNetworkMark.bubble,
    this.padding = const EdgeInsets.symmetric(
      horizontal: WeftSpace.md,
      vertical: WeftSpace.sm,
    ),
    this.radius = WeftRadius.lg,
    this.tail = WeftRadius.xs,
    this.joined,
    this.avatarSize = 24,
    this.outlinedReactions = false,
    this.picture = WeftRadius.sm,
    this.pictureInner = WeftRadius.sm,
  });

  final WeftIncomingFrame incoming;
  final WeftNetworkMark networkMark;
  final EdgeInsets padding;

  /// A bubble's corners.
  final Radius radius;

  /// The bottom corner nearest the speaker, or null for none of its own.
  final Radius? tail;

  /// The corners where two bubbles of one run meet, or null to treat every
  /// bubble alike.
  final Radius? joined;

  /// The sender's picture beside their messages.
  final double avatarSize;

  /// Whether the tallies under a message have an edge rather than a fill.
  final bool outlinedReactions;

  /// The corners of a picture, and those where two of an album meet.
  final Radius picture;
  final Radius pictureInner;

  /// The corners of one bubble, from its place in a run of the same sender.
  BorderRadiusDirectional cornersFor({
    required bool own,
    bool joinsAbove = false,
    bool joinsBelow = false,
  }) {
    final top = joined != null && joinsAbove ? joined! : radius;
    final bottom = joined != null && joinsBelow ? joined! : tail ?? radius;
    return BorderRadiusDirectional.only(
      topStart: own ? radius : top,
      topEnd: own ? top : radius,
      bottomStart: own ? radius : bottom,
      bottomEnd: own ? bottom : radius,
    );
  }
}

/// What opens a screen: the header over the chat list and the calendar's.
enum WeftHeroForm {
  /// A gradient card.
  card,

  /// Large type straight on the page.
  type,
}

/// How search is offered in the header over the chat list.
enum WeftHeroSearch {
  /// A field across the card.
  field,

  /// A button beside the menu.
  button,
}

/// See [WeftHeroForm].
@immutable
class WeftHeroStyle {
  const WeftHeroStyle({
    this.form = WeftHeroForm.card,
    this.radius = WeftRadius.allLg,
    this.padding = const EdgeInsetsDirectional.fromSTEB(
      WeftSpace.md,
      WeftSpace.sm,
      WeftSpace.xs,
      WeftSpace.md,
    ),
    this.search = WeftHeroSearch.field,
  });

  final WeftHeroForm form;
  final BorderRadius radius;
  final EdgeInsetsGeometry padding;
  final WeftHeroSearch search;
}

/// How a group of settings is set off from the page.
enum WeftSectionForm {
  /// Not at all: rows under a heading, a line before the next one.
  open,

  /// A rounded card under its heading.
  card,
}

/// Groups of settings.
@immutable
class WeftSectionStyle {
  const WeftSectionStyle({
    this.form = WeftSectionForm.open,
    this.radius = WeftRadius.allLg,
  });

  final WeftSectionForm form;
  final BorderRadius radius;
}

/// The floating bar with the app's places, in a layout that has one.
@immutable
class WeftNavStyle {
  const WeftNavStyle({this.labels = true, this.inverse = false});

  /// Whether the places are words rather than icons, where they fit. Icons
  /// name the chosen place.
  final bool labels;

  /// Dark over a light page and light over a dark one.
  final bool inverse;
}

/// Tinted cards: events, to-dos and what was found in a chat.
@immutable
class WeftCardStyle {
  const WeftCardStyle({this.radius = WeftRadius.allLg});

  final BorderRadius radius;
}

/// How the groups of a menu are kept apart.
enum WeftMenuBreak {
  /// A hairline.
  line,

  /// Room.
  space,
}

/// Menus, in both their shapes: the popup at what opened it, and on a phone
/// the sheet from below. Touch surfaces only for the corners: a Mac's menu has
/// the system's.
@immutable
class WeftMenuStyle {
  const WeftMenuStyle({
    this.radius = WeftRadius.lg,
    this.groups = WeftMenuBreak.line,
    this.accentIcons = false,
    this.weight,
    this.longAsSheet = true,
  });

  /// The popup's corners, those of the design's cards.
  final Radius radius;
  final WeftMenuBreak groups;

  /// Whether the icons are in the accent rather than the quiet ink.
  final bool accentIcons;

  /// The weight of an entry's name, or null for the body text's.
  final FontWeight? weight;

  /// Whether a phone shows a long menu from below, in reach of the thumb.
  final bool longAsSheet;
}

/// Suggested replies in a chat.
@immutable
class WeftReplyStyle {
  const WeftReplyStyle({this.outlined = false});

  /// Pills with an edge, the last of them for a longer draft, rather than
  /// chips after a sparkle.
  final bool outlined;
}

/// How something found in a chat is offered, such as a date for the calendar.
enum WeftSuggestionForm {
  /// A chip under its message.
  strip,

  /// A gradient card, as wide as the conversation.
  gradient,

  /// A large card in a loud colour, the date and the title in big type.
  large,
}

/// See [WeftSuggestionForm].
@immutable
class WeftSuggestionStyle {
  const WeftSuggestionStyle({
    this.form = WeftSuggestionForm.strip,
    this.radius = WeftRadius.allLg,
  });

  final WeftSuggestionForm form;

  /// A card's corners.
  final BorderRadius radius;
}

/// The bar over a conversation.
enum WeftBarForm {
  /// One surface across the top.
  flat,

  /// A round back button, a pill with who it is and a round call button, each
  /// floating over the messages.
  pills,

  /// Round buttons on the page either side of the name, with a line under
  /// them.
  discs,
}

/// See [WeftBarForm]. Touch surfaces only: a Mac's bar is its toolbar.
@immutable
class WeftBarStyle {
  const WeftBarStyle({
    this.form = WeftBarForm.flat,
    this.avatarShape,
    this.countsNetworks = false,
  });

  final WeftBarForm form;

  /// Whether the line under the name of a merged chat says how many networks
  /// it is on rather than which, where there is less room for it.
  final bool countsNetworks;

  /// The face in the bar, where the design's own shape would not fit into
  /// what surrounds it. Null for [WeftDesignTokens.avatarShape].
  final WeftAvatarShape? avatarShape;
}

/// Where a message is written.
enum WeftComposerForm {
  /// Buttons beside a field, across the bottom.
  flat,

  /// A round button, a pill with the field and a round send button, each
  /// floating over the messages.
  pills,

  /// Everything in one floating pill.
  pill,
}

/// See [WeftComposerForm]. Touch surfaces only.
@immutable
class WeftComposerStyle {
  const WeftComposerStyle({
    this.form = WeftComposerForm.flat,
    this.gradientSend = false,
  });

  final WeftComposerForm form;

  /// Whether the floating forms' send button has the hero card's gradient
  /// rather than one colour.
  final bool gradientSend;
}

/// The quick filters and labels over the chat list.
enum WeftFilterForm {
  /// Outlined chips.
  chips,

  /// Words, with a line under the chosen one.
  tabs,
}

/// How the page with the to-do points and the leaderboard is drawn.
enum WeftBoardForm {
  /// Tinted cards, the first three on steps, the chart in the colours of the
  /// to-do cards.
  steps,

  /// Plain sheets with room around them, faces in rings, one accent.
  rings,

  /// Large blocks in loud colours, the numbers in big type.
  blocks,

  /// A deck of cards that say one thing at a time, and rows under it.
  deck,
}

/// What the chosen design sets beyond colours and type.
///
/// Says how things look, never which design is on: a widget asks for the
/// frame a message gets, so a new design is a new set of values and no widget
/// has to know it. There is deliberately no name in here to compare with.
@immutable
class WeftDesignTokens extends ThemeExtension<WeftDesignTokens> {
  const WeftDesignTokens({
    this.avatarShape = WeftAvatarShape.circle,
    this.chatRow = const WeftChatRowStyle(),
    this.message = const WeftMessageStyle(),
    this.hero = const WeftHeroStyle(),
    this.card = const WeftCardStyle(),
    this.menu = const WeftMenuStyle(),
    this.section = const WeftSectionStyle(),
    this.nav = const WeftNavStyle(),
    this.suggestion = const WeftSuggestionStyle(),
    this.replies = const WeftReplyStyle(),
    this.bar = const WeftBarStyle(),
    this.composer = const WeftComposerStyle(),
    this.filters = WeftFilterForm.chips,
    this.board = WeftBoardForm.steps,
    this.chatByTopic = false,
  });

  final WeftAvatarShape avatarShape;
  final WeftChatRowStyle chatRow;
  final WeftMessageStyle message;
  final WeftHeroStyle hero;
  final WeftCardStyle card;
  final WeftMenuStyle menu;
  final WeftSectionStyle section;
  final WeftNavStyle nav;
  final WeftSuggestionStyle suggestion;
  final WeftReplyStyle replies;
  final WeftBarStyle bar;
  final WeftComposerStyle composer;
  final WeftFilterForm filters;
  final WeftBoardForm board;

  /// Whether a chat has chips over its messages to look at only some of them,
  /// and marks the question the user has not answered.
  final bool chatByTopic;

  @override
  WeftDesignTokens copyWith({
    WeftAvatarShape? avatarShape,
    WeftChatRowStyle? chatRow,
    WeftMessageStyle? message,
    WeftHeroStyle? hero,
    WeftCardStyle? card,
    WeftMenuStyle? menu,
    WeftSectionStyle? section,
    WeftNavStyle? nav,
    WeftSuggestionStyle? suggestion,
    WeftReplyStyle? replies,
    WeftBarStyle? bar,
    WeftComposerStyle? composer,
    WeftFilterForm? filters,
    WeftBoardForm? board,
    bool? chatByTopic,
  }) => WeftDesignTokens(
    avatarShape: avatarShape ?? this.avatarShape,
    chatRow: chatRow ?? this.chatRow,
    message: message ?? this.message,
    hero: hero ?? this.hero,
    card: card ?? this.card,
    menu: menu ?? this.menu,
    section: section ?? this.section,
    nav: nav ?? this.nav,
    suggestion: suggestion ?? this.suggestion,
    replies: replies ?? this.replies,
    bar: bar ?? this.bar,
    composer: composer ?? this.composer,
    filters: filters ?? this.filters,
    board: board ?? this.board,
    chatByTopic: chatByTopic ?? this.chatByTopic,
  );

  /// Shapes have no midpoint worth drawing, so this snaps.
  @override
  WeftDesignTokens lerp(ThemeExtension<WeftDesignTokens>? other, double t) =>
      other is WeftDesignTokens && t >= 0.5 ? other : this;
}

extension WeftDesignTokensContext on BuildContext {
  WeftDesignTokens get design =>
      Theme.of(this).extension<WeftDesignTokens>() ?? const WeftDesignTokens();
}
