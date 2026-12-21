import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../inbox/inbox_shortcut_bar.dart';
import 'settings_section.dart';

/// What the top of the chat list shows: its title, and which shortcut icons
/// sit beside it in which order — the way a browser lets extensions be pinned
/// to its toolbar.
class MainScreenSettingsScreen extends ConsumerStatefulWidget {
  const MainScreenSettingsScreen({super.key});

  @override
  ConsumerState<MainScreenSettingsScreen> createState() =>
      _MainScreenSettingsScreenState();
}

class _MainScreenSettingsScreenState
    extends ConsumerState<MainScreenSettingsScreen> {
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
    final pinned = ref.watch(inboxShortcutsProvider);
    final unpinned = [
      for (final s in InboxShortcut.values)
        if (!pinned.contains(s)) s,
    ];

    void reorder(int oldIndex, int newIndex) {
      final next = [...pinned];
      final moved = next.removeAt(oldIndex);
      next.insert(newIndex.clamp(0, next.length), moved);
      writeInboxShortcuts(ref, next);
    }

    String? unavailable(InboxShortcut s) => s.availableIn(ref)
        ? null
        : s == InboxShortcut.companion
        ? l10n.mainScreenShortcutCompanionOff
        : l10n.mainScreenShortcutUnavailable;

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.mainScreenSettingsTitle)),
      body: WeftReadingPane(
        child: ReorderableListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
          buildDefaultDragHandles: false,
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: WeftSpace.lg),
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
                      subtitle: Text(l10n.inboxTitleConversations),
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
                          maxLength: kInboxTitleMaxLength,
                          inputFormatters: const [TabMovesFocusFormatter()],
                          textInputAction: TextInputAction.done,
                          decoration: InputDecoration(
                            labelText: l10n.mainScreenTitleField,
                            hintText: l10n.inboxTitleConversations,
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
              const SizedBox(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: l10n.mainScreenShortcutsHeading,
                subtitle: l10n.mainScreenShortcutsSubtitle,
              ),
              if (pinned.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                  child: Text(
                    l10n.mainScreenShortcutsNone,
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
          itemCount: pinned.length,
          onReorderItem: reorder,
          itemBuilder: (context, index) {
            final s = pinned[index];
            final note = unavailable(s);
            return ListTile(
              key: ValueKey('main-screen-pinned-${s.id}'),
              contentPadding: EdgeInsets.zero,
              leading: Icon(s.icon),
              title: Text(s.label(context)),
              subtitle: note == null ? null : Text(note),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: l10n.mainScreenShortcutRemove(s.label(context)),
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                    onPressed: () => writeInboxShortcuts(ref, [
                      for (final p in pinned)
                        if (p != s) p,
                    ]),
                  ),
                  ReorderableDragStartListener(
                    index: index,
                    child: Tooltip(
                      message: l10n.mainScreenShortcutDrag,
                      child: const Padding(
                        padding: EdgeInsets.all(WeftSpace.md),
                        child: Icon(Icons.drag_handle_rounded),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (unpinned.isNotEmpty) ...[
                const SizedBox(height: WeftSpace.lg),
                Semantics(
                  header: true,
                  child: Text(
                    l10n.mainScreenShortcutsMore,
                    style: context.text.labelLarge,
                  ),
                ),
                for (final s in unpinned)
                  ListTile(
                    key: ValueKey('main-screen-unpinned-${s.id}'),
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(s.icon),
                    title: Text(s.label(context)),
                    subtitle: unavailable(s) == null
                        ? null
                        : Text(unavailable(s)!),
                    trailing: IconButton(
                      tooltip: l10n.mainScreenShortcutAdd(s.label(context)),
                      icon: const Icon(Icons.add_circle_outline_rounded),
                      onPressed: () => writeInboxShortcuts(ref, [...pinned, s]),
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
                  onPressed: () =>
                      writeInboxShortcuts(ref, kDefaultInboxShortcuts),
                ),
              ),
              const SizedBox(height: WeftSpace.xl),
            ],
          ),
        ),
      ),
    );
  }
}
