import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../inbox/inbox_shortcut_bar.dart';
import 'settings_section.dart';

/// What the row that opens [MainScreenSettingsScreen] says under its title.
String mainScreenSettingsSubtitle(BuildContext context, WidgetRef ref) =>
    designHasHomeBar(ref)
    ? context.l10n.mainScreenSettingsSubtitleBar
    : context.l10n.mainScreenSettingsSubtitle;

/// Whether the design in use has a bar below the chats to arrange.
bool designHasHomeBar(WidgetRef ref) => homeBarOf(ref) != null;

/// The page around [MainScreenSettings].
class MainScreenSettingsScreen extends StatelessWidget {
  const MainScreenSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: WeftAppBar(title: Text(context.l10n.mainScreenSettingsTitle)),
    body: const WeftReadingPane(child: MainScreenSettings()),
  );
}

enum _Bar { bottom, top }

/// What stands around the chat list: the places in the floating bar of a
/// design that has one, the icons beside the title, and the title — the way a
/// browser lets extensions be pinned to its toolbar.
///
/// Needs only a height to scroll in, so any page can hold it.
class MainScreenSettings extends ConsumerStatefulWidget {
  const MainScreenSettings({super.key});

  @override
  ConsumerState<MainScreenSettings> createState() => _MainScreenSettingsState();
}

class _MainScreenSettingsState extends ConsumerState<MainScreenSettings> {
  _Bar? _chosen;

  /// What was chosen here, before that the bar search leads to.
  _Bar _shownIn(BuildContext context) {
    final l10n = context.l10n;
    final wanted = SettingsTarget.maybeOf(context)?.titles.first;
    return _chosen ??
        (wanted == l10n.mainScreenTitleHeading ||
                wanted == l10n.mainScreenShortcutsHeading
            ? _Bar.top
            : _Bar.bottom);
  }

  @override
  Widget build(BuildContext context) {
    final bar = homeBarOf(ref);
    if (bar == null) {
      return CustomScrollView(
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: WeftSpace.lg)),
          const _Inset(child: _TitleSetting()),
          const SliverToBoxAdapter(child: SizedBox(height: WeftSpace.xl)),
          ..._header(
            context,
            icons: ref.watch(inboxShortcutsProvider),
            write: (next) => writeInboxShortcuts(ref, next),
            standard: kDefaultInboxShortcuts,
          ),
          const _BottomInset(),
        ],
      );
    }
    final l10n = context.l10n;
    final shown = _shownIn(context);
    // Stays in view while the lists scroll, where there is height for both.
    final stays =
        MediaQuery.sizeOf(context).height >= 700 &&
        MediaQuery.textScalerOf(context).scale(10) <= 13;
    const preview = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.sm,
      ),
      child: Center(heightFactor: 1, child: MainScreenPreview()),
    );
    return Column(
      children: [
        if (stays) preview,
        Expanded(
          child: CustomScrollView(
            slivers: [
              if (!stays) const SliverToBoxAdapter(child: preview),
              _Inset(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                  child: SegmentedButton<_Bar>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: _Bar.bottom,
                        label: Text(l10n.mainScreenBarHeading),
                      ),
                      ButtonSegment(
                        value: _Bar.top,
                        label: Text(l10n.mainScreenTopHeading),
                      ),
                    ],
                    selected: {shown},
                    onSelectionChanged: (chosen) =>
                        setState(() => _chosen = chosen.single),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: WeftSpace.sm)),
              if (shown == _Bar.bottom)
                ..._places(context, bar)
              else ...[
                ..._header(
                  context,
                  icons: ref.watch(homeBarProvider(bar)).top,
                  write: (next) => writeHomeBarHeader(ref, bar, next),
                  below: ref.watch(homeBarProvider(bar)).bottom,
                  standard: [
                    for (final s in HomeBar.header)
                      if (!ref
                          .watch(homeBarProvider(bar))
                          .bottom
                          .contains(s.id))
                        s,
                  ],
                ),
                const _Inset(child: _TitleSetting()),
                const SliverToBoxAdapter(child: SizedBox(height: WeftSpace.xl)),
              ],
              const _BottomInset(),
            ],
          ),
        ),
      ],
    );
  }

  /// Why [s] is not to be seen where it was put. Null when it is.
  String? _unavailable(InboxShortcut? s) => s == null || s.availableIn(ref)
      ? null
      : s == InboxShortcut.companion
      ? context.l10n.mainScreenShortcutCompanionOff
      : context.l10n.mainScreenShortcutUnavailable;

  /// The places in the floating bar.
  List<Widget> _places(BuildContext context, HomeBar bar) {
    final l10n = context.l10n;
    final chosen = ref.watch(homeBarProvider(bar)).bottom;
    final full = chosen.length >= HomeBar.limit;

    _Entry? entry(String id) => switch (homePlaceLook(context, ref, id)) {
      null => null,
      final look => (
        id: id,
        icon: look.icon,
        label: look.label,
        note: id == kChatsTab
            ? l10n.mainScreenBarAlways
            : _unavailable(look.shortcut),
        fixed: id == kChatsTab,
      ),
    };

    return _list(
      context,
      heading: SettingsSectionHeader(
        title: l10n.mainScreenBarCount(chosen.length, HomeBar.limit),
        subtitle: [
          l10n.mainScreenBarSubtitle,
          if (bar.features.contains('now')) l10n.mainScreenBarStart,
        ].join(' '),
      ),
      chosen: [for (final id in chosen) ?entry(id)],
      others: [
        for (final id in bar.offered)
          if (!chosen.contains(id)) ?entry(id),
      ],
      othersNote: full ? l10n.mainScreenBarFull : null,
      canAdd: !full,
      write: (ids) => writeHomeBar(ref, bar, ids),
      reset: () => writeHomeBar(ref, bar, null),
    );
  }

  /// The icons beside the title.
  List<Widget> _header(
    BuildContext context, {
    required List<InboxShortcut> icons,
    required ValueChanged<List<InboxShortcut>> write,
    required List<InboxShortcut> standard,
    List<String> below = const [],
  }) {
    final l10n = context.l10n;
    _Entry entry(InboxShortcut s) => (
      id: s.id,
      icon: s.icon,
      label: s.label(context),
      note:
          _unavailable(s) ??
          (below.contains(s.id) ? l10n.mainScreenTopAlsoBelow : null),
      fixed: false,
    );
    return _list(
      context,
      heading: SettingsSectionHeader(
        title: l10n.mainScreenShortcutsHeading,
        subtitle: l10n.mainScreenShortcutsSubtitle,
      ),
      chosen: icons.map(entry).toList(),
      others: [
        for (final s in InboxShortcut.values)
          if (!icons.contains(s)) entry(s),
      ],
      none: l10n.mainScreenShortcutsNone,
      write: (ids) => write([for (final id in ids) ?InboxShortcut.byId(id)]),
      reset: () => write(standard),
    );
  }

  /// What is chosen, to sort and take out, and under it the rest to add.
  List<Widget> _list(
    BuildContext context, {
    required Widget heading,
    required List<_Entry> chosen,
    required List<_Entry> others,
    required ValueChanged<List<String>> write,
    required VoidCallback reset,
    String? none,
    String? othersNote,
    bool canAdd = true,
  }) {
    final l10n = context.l10n;
    final ids = [for (final entry in chosen) entry.id];
    void move(int from, int to) {
      final next = [...ids];
      final moved = next.removeAt(from);
      next.insert(to.clamp(0, next.length), moved);
      write(next);
    }

    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return [
      _Inset(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading,
            if (chosen.isEmpty && none != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                child: Text(none, style: quiet),
              ),
          ],
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
        sliver: SliverReorderableList(
          itemCount: chosen.length,
          onReorderItem: move,
          proxyDecorator: (child, _, _) => Material(
            elevation: 6,
            borderRadius: WeftRadius.allMd,
            child: child,
          ),
          itemBuilder: (context, index) {
            final entry = chosen[index];
            return Material(
              key: ValueKey('main-screen-pinned-${entry.id}'),
              type: MaterialType.transparency,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(entry.icon),
                title: Text(entry.label),
                subtitle: entry.note == null ? null : Text(entry.note!),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!entry.fixed)
                      IconButton(
                        tooltip: l10n.mainScreenShortcutRemove(entry.label),
                        icon: const Icon(Icons.remove_circle_outline_rounded),
                        onPressed: () => write([
                          for (final id in ids)
                            if (id != entry.id) id,
                        ]),
                      ),
                    // Dragged, or tapped for the same without a drag.
                    ReorderableDragStartListener(
                      index: index,
                      child: WeftMenuButton<int>(
                        tooltip: l10n.mainScreenShortcutMove(entry.label),
                        icon: const Icon(Icons.drag_handle_rounded),
                        enabled: chosen.length > 1,
                        onSelected: (by) => move(index, index + by),
                        groups: (_) => [
                          [
                            WeftMenuEntry(
                              value: -1,
                              icon: Icons.arrow_upward_rounded,
                              label: l10n.inboxMenuMoveUp,
                              enabled: index > 0,
                            ),
                            WeftMenuEntry(
                              value: 1,
                              icon: Icons.arrow_downward_rounded,
                              label: l10n.inboxMenuMoveDown,
                              enabled: index < chosen.length - 1,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      _Inset(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (others.isNotEmpty) ...[
              const SizedBox(height: WeftSpace.lg),
              Semantics(
                header: true,
                child: Text(
                  l10n.mainScreenShortcutsNotPinned,
                  style: context.text.labelLarge,
                ),
              ),
              if (othersNote != null) Text(othersNote, style: quiet),
              for (final entry in others)
                ListTile(
                  key: ValueKey('main-screen-unpinned-${entry.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(entry.icon),
                  title: Text(entry.label),
                  subtitle: entry.note == null ? null : Text(entry.note!),
                  trailing: IconButton(
                    tooltip: l10n.mainScreenShortcutAdd(entry.label),
                    icon: const Icon(Icons.add_circle_outline_rounded),
                    onPressed: canAdd ? () => write([...ids, entry.id]) : null,
                  ),
                ),
            ],
            const SizedBox(height: WeftSpace.md),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('main-screen-shortcuts-reset'),
                icon: const Icon(Icons.restart_alt_rounded),
                label: Text(l10n.mainScreenShortcutsReset),
                onPressed: reset,
              ),
            ),
            const SizedBox(height: WeftSpace.xl),
          ],
        ),
      ),
    ];
  }
}

/// A row of one of the lists.
typedef _Entry = ({
  String id,
  IconData icon,
  String label,

  /// What there is to know about it, such as why it does not show.
  String? note,

  /// Whether it cannot be taken out.
  bool fixed,
});

class _Inset extends StatelessWidget {
  const _Inset({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
    sliver: SliverToBoxAdapter(child: child),
  );
}

/// The system's own room at the bottom edge, which a list keeps by itself.
class _BottomInset extends StatelessWidget {
  const _BottomInset();

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
  );
}

/// What the header over the chats says.
class _TitleSetting extends ConsumerStatefulWidget {
  const _TitleSetting();

  @override
  ConsumerState<_TitleSetting> createState() => _TitleSettingState();
}

class _TitleSettingState extends ConsumerState<_TitleSetting> {
  late final TextEditingController _title;

  /// The mode as picked here, which may be "custom" before any words are
  /// typed — the header itself reads that as the standard title.
  late InboxTitleMode _mode;

  @override
  void initState() {
    super.initState();
    SettingsStore? settings;
    try {
      settings = ref.read(storesProvider).settings;
    } on Object catch (_) {
      // No database yet: the defaults, as the header shows them.
    }
    final stored = settings?.getString(WeftSettings.inboxTitleMode);
    _mode = InboxTitleMode.values.firstWhere(
      (m) => m.id == stored,
      orElse: () => InboxTitleMode.standard,
    );
    _title = TextEditingController(
      text: settings?.getString(WeftSettings.inboxTitleText) ?? '',
    );
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _setMode(InboxTitleMode? mode) {
    if (mode == null) return;
    setState(() => _mode = mode);
    writeInboxTitle(ref, mode: mode);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionHeader(
          title: l10n.mainScreenTitleHeading,
          subtitle: l10n.mainScreenTitleHeadingSubtitle,
        ),
        RadioGroup<InboxTitleMode>(
          groupValue: _mode,
          onChanged: _setMode,
          child: Column(
            children: [
              RadioListTile<InboxTitleMode>(
                key: const ValueKey('main-screen-title-standard'),
                contentPadding: EdgeInsets.zero,
                value: InboxTitleMode.standard,
                title: Text(l10n.mainScreenTitleStandard),
                subtitle: Text(l10n.greetingMorning),
              ),
              RadioListTile<InboxTitleMode>(
                key: const ValueKey('main-screen-title-custom'),
                contentPadding: EdgeInsets.zero,
                value: InboxTitleMode.custom,
                title: Text(l10n.mainScreenTitleCustom),
              ),
              if (_mode == InboxTitleMode.custom)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: WeftSpace.xxl,
                    bottom: WeftSpace.sm,
                  ),
                  child: TextField(
                    key: const ValueKey('main-screen-title-field'),
                    controller: _title,
                    textCapitalization: TextCapitalization.sentences,
                    maxLength: kInboxTitleMaxLength,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: l10n.mainScreenTitleField,
                      hintText: l10n.greetingMorning,
                    ),
                    onChanged: (text) => writeInboxTitle(ref, text: text),
                  ),
                ),
              RadioListTile<InboxTitleMode>(
                key: const ValueKey('main-screen-title-hidden'),
                contentPadding: EdgeInsets.zero,
                value: InboxTitleMode.hidden,
                title: Text(l10n.mainScreenTitleHidden),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
