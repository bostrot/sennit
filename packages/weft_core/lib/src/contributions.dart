import 'package:flutter/widgets.dart';

/// The settings screen a [SettingsEntry] sits on.
///
/// Each has a fixed place on its screen and in settings search, so entries
/// from the registry keep the order the screen had when they were written by
/// hand.
enum SettingsSection {
  /// Settings › Notifications, below the notification rows.
  notifications,

  /// Settings › AI › AI features.
  aiFeatures,

  /// The settings' start page itself, above Help & about.
  start,
}

/// One row of settings search: a title and, when fixed, its description.
typedef SettingsSearchRow = ({String title, String? subtitle});

/// A feature's settings page and the ways into it.
@immutable
class SettingsEntry {
  const SettingsEntry({
    required this.id,
    required this.section,
    required this.icon,
    required this.title,
    required this.page,
    this.tile,
    this.summary,
    this.searchRows,
  });

  /// Stable id, `<featureId>/<page>`.
  final String id;

  /// The screen the entry sits on.
  final SettingsSection section;

  /// The icon settings search shows beside its rows.
  final IconData icon;

  /// The page's title, which is also the last step of its search trail.
  final String Function(BuildContext context) title;

  /// The page itself.
  final WidgetBuilder page;

  /// The row on [section]'s screen that opens [page], when it has one. A row
  /// may say whether the feature is on, so it is the feature's to draw.
  final WidgetBuilder? tile;

  /// What stands under [title] on [SettingsSection.start], a line that may
  /// change with the feature's state.
  final WidgetBuilder? summary;

  /// The rows on [page] settings search can find. Only words that are fixed:
  /// a description that changes with the value would match one state only.
  final List<SettingsSearchRow> Function(BuildContext context)? searchRows;
}

/// A named screen another part of the app can open without importing it.
@immutable
class FeatureRoute {
  const FeatureRoute({required this.name, required this.builder});

  /// `<featureId>/<screen>`, for example `todo/list`.
  final String name;

  final WidgetBuilder builder;
}

/// Where an [InboxAction] shows.
enum InboxSlot { appBar, overflow, rail, macSidebar }

/// A way into a feature from the inbox.
@immutable
class InboxAction {
  const InboxAction({
    required this.id,
    required this.slot,
    required this.icon,
    required this.label,
    required this.route,
  });

  final String id;
  final InboxSlot slot;
  final IconData icon;
  final String Function(BuildContext context) label;

  /// The [FeatureRoute.name] it opens.
  final String route;
}

/// A place of the app beside its chats: a tab in the inbox's floating bar, or
/// a row in a Mac's sidebar.
///
/// Having one is the feature's; whether and where it shows is the design's,
/// whose inbox layout names the ids it wants.
@immutable
class HomePlace {
  const HomePlace({
    required this.id,
    required this.icon,
    required this.label,
    required this.page,
  });

  final String id;
  final IconData icon;
  final String Function(BuildContext context) label;

  /// The page, without a bar at its bottom. Built when it is first opened.
  final WidgetBuilder page;
}
