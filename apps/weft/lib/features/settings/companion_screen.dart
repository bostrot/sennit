import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/advanced_settings.dart';
import '../../app/ai_features.dart';
import '../../app/companion_avatar.dart';
import '../../app/companion_providers.dart';
import '../../app/companion_row.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../../app/session_providers.dart' show kRemoteClient;
import '../../services/companion/companion.dart';
import '../companion/companion_chat_screen.dart';
import 'ai_features_screen.dart' show aiFeatureHint;
import 'ai_prompt_screen.dart';
import 'companion_tools_section.dart';
import 'occasions_screen.dart' show occasionTimeLabel;
import 'pro_screen.dart';
import 'settings_section.dart';

/// The AI companion's settings: the switch, who it is, how often it writes,
/// its quiet hours, and what it remembers.
class CompanionScreen extends ConsumerWidget {
  const CompanionScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(companionStateProvider);
    final settings = state.settings;
    final unlocked = ref.watch(companionUnlockedProvider);
    final abilities = ref.watch(aiAbilitiesProvider);
    final on = ref.watch(companionOnProvider);
    final name = settings.nameOr(l10n.companionDefaultName);
    final service = ref.read(companionServiceProvider);
    final tools = on && ref.watch(companionToolsActiveProvider);
    final listed = !ref.watch(companionHiddenProvider);
    final introStyle = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    void edit(CompanionSettings Function(CompanionSettings) change) =>
        unawaited(service.updateSettings(change(service.settings)));

    Future<void> pickName() async {
      final picked = await showDialog<String>(
        context: context,
        builder: (_) => _TextDialog(
          title: l10n.companionNameTitle,
          initial: settings.name.isEmpty ? name : settings.name,
          maxLength: kCompanionMaxNameChars,
        ),
      );
      if (picked == null) return;
      edit((s) => s.copyWith(name: picked.trim()));
    }

    Future<void> pickCustom() async {
      final picked = await showDialog<String>(
        context: context,
        builder: (_) => _TextDialog(
          title: l10n.companionPersonalityCustom,
          initial: settings.customPersonality,
          hint: l10n.companionPersonalityCustomHint,
          maxLength: kCompanionMaxPersonalityChars,
          lines: 4,
        ),
      );
      if (picked == null) return;
      edit(
        (s) => s.copyWith(
          personality: CompanionPersonality.custom,
          customPersonality: picked.trim(),
        ),
      );
    }

    Future<void> pickQuiet({required bool start}) async {
      final minute = start ? settings.quietStart : settings.quietEnd;
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
      );
      if (picked == null) return;
      final value = picked.hour * 60 + picked.minute;
      edit(
        (s) =>
            start ? s.copyWith(quietStart: value) : s.copyWith(quietEnd: value),
      );
    }

    final String? cannot = !unlocked
        ? null
        : abilities.chat
        ? null
        : aiFeatureHint(l10n, AiNeed.chat, chat: false);

    // Who gets the messages always stands here; where they are kept unfolds.
    final uses = tools ? ref.watch(companionToolSettingsProvider) : null;
    final (goesTo, kept) = switch ((
      ref.watch(companionBackendProvider),
      tools,
    )) {
      (CompanionBackend.sennitAi, false) => (
        l10n.companionPrivacySennitAi(name),
        l10n.companionPrivacySennitAiMore(name),
      ),
      (CompanionBackend.sennitAi, true) => (
        l10n.companionPrivacySennitAi(name),
        l10n.companionPrivacySennitAiToolsMore(name),
      ),
      (CompanionBackend.onDevice, _) => (
        l10n.companionPrivacyOnDevice(name),
        l10n.companionPrivacyOnDeviceMore(name),
      ),
      (CompanionBackend.server, false) => (
        l10n.companionPrivacyServer(name),
        l10n.companionPrivacyServerMore(name),
      ),
      (CompanionBackend.server, true) => (
        l10n.companionPrivacyServer(name),
        l10n.companionPrivacyServerToolsMore(name),
      ),
    };
    final privacy = [
      goesTo,
      if (uses != null && uses.read) l10n.companionPrivacyReadShort,
      if (uses != null && uses.usesServers)
        l10n.companionPrivacyServersShort(name),
    ].join(' ');
    final privacyMore = [
      if (uses != null && uses.write) l10n.companionPrivacyWrite(name),
      if (uses != null && uses.usesServers) l10n.companionPrivacyServers(name),
      kept,
    ].join(' ');

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.companionTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.lg,
                WeftSpace.lg,
                0,
              ),
              child: Text(l10n.companionSettingsIntro, style: introStyle),
            ),
            const SizedBox(height: WeftSpace.lg),
            SwitchListTile(
              key: const ValueKey('companion-enabled'),
              secondary: const Icon(Icons.auto_awesome_rounded),
              title: Row(
                children: [
                  Flexible(child: Text(l10n.companionEnableTitle)),
                  if (!unlocked) ...[
                    const SizedBox(width: WeftSpace.sm),
                    const ProBadge(),
                  ],
                ],
              ),
              subtitle: Text(
                cannot ??
                    (on
                        ? l10n.companionEnabledSubtitle
                        : l10n.companionEnableSubtitle),
              ),
              value: on,
              onChanged: (value) {
                if (!unlocked) {
                  pushProScreen(context);
                  return;
                }
                if (!abilities.chat) return;
                setCompanionOn(ref, on: value);
              },
            ),
            ShortText(
              privacy,
              more: privacyMore,
              style: introStyle,
              frame: (words) => Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.lg,
                  vertical: WeftSpace.sm,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.lock_outline_rounded,
                      size: 18,
                      color: context.colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    Expanded(child: words),
                  ],
                ),
              ),
            ),
            if (on) ...[
              ListTile(
                key: const ValueKey('companion-open'),
                leading: CompanionAvatar(name: name, size: 40),
                title: Text(l10n.companionOpenChat),
                subtitle: Text(name),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => openCompanionChat(context),
              ),
              SwitchListTile(
                key: const ValueKey('companion-listed'),
                secondary: const Icon(Icons.view_list_outlined),
                title: Text(l10n.companionShowInList),
                subtitle: Text(l10n.companionShowInListBody),
                value: listed,
                onChanged: (value) => setCompanionHidden(
                  ProviderScope.containerOf(context, listen: false),
                  hidden: !value,
                ),
              ),
              SwitchListTile(
                key: const ValueKey('companion-on-top'),
                secondary: const Icon(Icons.push_pin_outlined),
                title: Text(l10n.companionKeepOnTop),
                subtitle: Text(l10n.companionKeepOnTopBody),
                value: ref.watch(companionKeptOnTopProvider),
                // Nothing to keep there while it is not in the list.
                onChanged: listed
                    ? (value) => setCompanionKeptOnTop(
                        ProviderScope.containerOf(context, listen: false),
                        kept: value,
                      )
                    : null,
              ),
              if (abilities.freeRequests &&
                  settings.frequency != CompanionFrequency.never)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: WeftSpace.lg,
                    vertical: WeftSpace.xs,
                  ),
                  child: Text(
                    l10n.companionFreeRequestsHint(name),
                    style: context.text.labelMedium?.copyWith(
                      color: context.colors.tertiary,
                    ),
                  ),
                ),
              const Divider(height: WeftSpace.xl),
              ListTile(
                key: const ValueKey('companion-name'),
                leading: const Icon(Icons.badge_outlined),
                title: Text(l10n.companionNameTitle),
                subtitle: Text(name),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => unawaited(pickName()),
              ),
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                inset: true,
                title: l10n.companionPersonalityTitle,
                subtitle: l10n.companionPersonalitySubtitle,
              ),
              RadioGroup<CompanionPersonality>(
                groupValue: settings.personality,
                onChanged: (value) {
                  if (value == null) return;
                  if (value == CompanionPersonality.custom &&
                      settings.customPersonality.isEmpty) {
                    unawaited(pickCustom());
                    return;
                  }
                  edit((s) => s.copyWith(personality: value));
                },
                child: Column(
                  children: [
                    for (final p in CompanionPersonality.values)
                      RadioListTile<CompanionPersonality>(
                        key: ValueKey('companion-personality-${p.id}'),
                        value: p,
                        title: Text(companionPersonalityLabel(l10n, p)),
                        subtitle:
                            p == CompanionPersonality.custom &&
                                settings.customPersonality.isNotEmpty
                            ? Text(
                                settings.customPersonality,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        secondary: p == CompanionPersonality.custom
                            ? IconButton(
                                tooltip: l10n.companionPersonalityCustom,
                                icon: const Icon(Icons.edit_outlined),
                                onPressed: () => unawaited(pickCustom()),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                inset: true,
                title: l10n.companionReachOutTitle,
                subtitle: l10n.companionReachOutSubtitle,
              ),
              RadioGroup<CompanionFrequency>(
                groupValue: settings.frequency,
                onChanged: (value) {
                  if (value != null) edit((s) => s.copyWith(frequency: value));
                },
                child: Column(
                  children: [
                    for (final f in CompanionFrequency.values)
                      RadioListTile<CompanionFrequency>(
                        key: ValueKey('companion-frequency-${f.id}'),
                        value: f,
                        title: Text(companionFrequencyLabel(l10n, f)),
                      ),
                  ],
                ),
              ),
              if (settings.frequency != CompanionFrequency.never) ...[
                ListTile(
                  key: const ValueKey('companion-quiet-start'),
                  leading: const Icon(Icons.bedtime_outlined),
                  title: Text(l10n.companionQuietFrom),
                  subtitle: Text(l10n.companionQuietSubtitle),
                  trailing: Text(
                    occasionTimeLabel(context, settings.quietStart),
                    style: context.text.titleMedium,
                  ),
                  onTap: () => unawaited(pickQuiet(start: true)),
                ),
                ListTile(
                  key: const ValueKey('companion-quiet-end'),
                  leading: const Icon(Icons.wb_sunny_outlined),
                  title: Text(l10n.companionQuietTo),
                  trailing: Text(
                    occasionTimeLabel(context, settings.quietEnd),
                    style: context.text.titleMedium,
                  ),
                  onTap: () => unawaited(pickQuiet(start: false)),
                ),
              ],
              const Divider(height: WeftSpace.xl),
              ListTile(
                key: const ValueKey('companion-memory'),
                leading: const Icon(Icons.psychology_outlined),
                title: Text(l10n.companionMemoryTitle(name)),
                subtitle: Text(l10n.companionMemoryCount(state.notes.length)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const CompanionMemoryScreen(),
                  ),
                ),
              ),
              SettingsAdvanced(
                area: AdvancedArea.companion,
                summary: l10n.settingsAdvancedCompanionSummary,
                children: [
                  // Sennit Web has the phone's chats and none of its tools.
                  if (!kRemoteClient) CompanionToolsSection(name: name),
                  ListTile(
                    key: const ValueKey('companion-prompt'),
                    leading: const Icon(Icons.edit_note_rounded),
                    title: Text(l10n.occasionsEditPrompt),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AiPromptScreen(
                          feature: AiFeatureSwitch.companion,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A personality's name in the settings.
String companionPersonalityLabel(AppL10n l10n, CompanionPersonality p) =>
    switch (p) {
      CompanionPersonality.warm => l10n.companionPersonalityWarm,
      CompanionPersonality.cheerful => l10n.companionPersonalityCheerful,
      CompanionPersonality.calm => l10n.companionPersonalityCalm,
      CompanionPersonality.curious => l10n.companionPersonalityCurious,
      CompanionPersonality.custom => l10n.companionPersonalityCustom,
    };

/// A frequency's name in the settings.
String companionFrequencyLabel(AppL10n l10n, CompanionFrequency f) =>
    switch (f) {
      CompanionFrequency.never => l10n.companionFrequencyNever,
      CompanionFrequency.rarely => l10n.companionFrequencyRarely,
      CompanionFrequency.fewTimesAWeek => l10n.companionFrequencyFew,
      CompanionFrequency.daily => l10n.companionFrequencyDaily,
    };

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.initial,
    required this.maxLength,
    this.hint,
    this.lines = 1,
  });

  final String title;
  final String initial;
  final String? hint;
  final int maxLength;
  final int lines;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      maxLength: widget.maxLength,
      minLines: widget.lines,
      maxLines: widget.lines,
      inputFormatters: const [TabMovesFocusFormatter()],
      decoration: InputDecoration(hintText: widget.hint),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_text.text),
        child: Text(MaterialLocalizations.of(context).saveButtonLabel),
      ),
    ],
  );
}

/// What the companion remembers, one note per row, each to forget; and the
/// way to delete the whole conversation.
class CompanionMemoryScreen extends ConsumerWidget {
  const CompanionMemoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(companionStateProvider);
    final name = state.settings.nameOr(l10n.companionDefaultName);
    final service = ref.read(companionServiceProvider);

    Future<void> deleteAll() async {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.companionDeleteAllTitle),
          content: Text(l10n.companionDeleteAllConfirm(name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              key: const ValueKey('companion-delete-all-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: context.colors.error,
                foregroundColor: context.colors.onError,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.commonDelete),
            ),
          ],
        ),
      );
      if (sure ?? false) await service.deleteAll();
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.companionMemoryTitle(name))),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: ShortText(
                l10n.companionMemoryIntro(name),
                more: l10n.companionMemoryMore(name),
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            if (state.notes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.lg,
                  vertical: WeftSpace.sm,
                ),
                child: Text(
                  l10n.companionMemoryEmpty,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            for (final note in state.notes.reversed)
              ListTile(
                key: ValueKey('companion-note-${note.id}'),
                leading: const Icon(Icons.sticky_note_2_outlined),
                title: Text(note.text),
                trailing: IconButton(
                  tooltip: l10n.companionMemoryForget,
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: () => service.deleteNote(note.id),
                ),
              ),
            const Divider(height: WeftSpace.xl),
            ListTile(
              key: const ValueKey('companion-delete-all'),
              leading: Icon(
                Icons.delete_forever_outlined,
                color: context.colors.error,
              ),
              title: Text(
                l10n.companionDeleteAllTitle,
                style: TextStyle(color: context.colors.error),
              ),
              subtitle: Text(l10n.companionDeleteAllSubtitle),
              onTap: () => unawaited(deleteAll()),
            ),
          ],
        ),
      ),
    );
  }
}
