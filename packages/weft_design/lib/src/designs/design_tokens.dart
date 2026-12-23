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
  });

  final WeftHeroForm form;
  final BorderRadius radius;
  final EdgeInsetsGeometry padding;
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

  /// Whether the places are words rather than icons, where they fit.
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
    this.section = const WeftSectionStyle(),
    this.nav = const WeftNavStyle(),
  });

  final WeftAvatarShape avatarShape;
  final WeftChatRowStyle chatRow;
  final WeftMessageStyle message;
  final WeftHeroStyle hero;
  final WeftCardStyle card;
  final WeftSectionStyle section;
  final WeftNavStyle nav;

  @override
  WeftDesignTokens copyWith({
    WeftAvatarShape? avatarShape,
    WeftChatRowStyle? chatRow,
    WeftMessageStyle? message,
    WeftHeroStyle? hero,
    WeftCardStyle? card,
    WeftSectionStyle? section,
    WeftNavStyle? nav,
  }) => WeftDesignTokens(
    avatarShape: avatarShape ?? this.avatarShape,
    chatRow: chatRow ?? this.chatRow,
    message: message ?? this.message,
    hero: hero ?? this.hero,
    card: card ?? this.card,
    section: section ?? this.section,
    nav: nav ?? this.nav,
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
