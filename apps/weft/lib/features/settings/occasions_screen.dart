import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/ai_features.dart';
import '../../app/contact_greetings_question.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/occasion_providers.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../services/occasions/occasions.dart';
import '../chat_picker/chat_picker.dart';
import '../contact/contact_profile.dart';
import 'ai_features_screen.dart' show aiFeatureHint;
import 'ai_prompt_screen.dart';
import 'pro_screen.dart';
import 'settings_section.dart';

/// "09:00" — a minute of the day as the user's clock shows it.
String occasionTimeLabel(BuildContext context, int minuteOfDay) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay(hour: minuteOfDay ~/ 60, minute: minuteOfDay % 60),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );

/// "14 March" or "14 March 1990" — a birthday as the settings show it.
String yearlyDateLabel(BuildContext context, YearlyDate date) {
  final locale = context.l10n.localeName;
  final day = DateTime(date.year ?? 2000, date.month, date.day);
  return date.year == null
      ? DateFormat.MMMMd(locale).format(day)
      : DateFormat.yMMMMd(locale).format(day);
}

/// Occasions and greetings: birthdays and the holidays the user picks get a
/// greeting prepared on the day, at a set time.
class OccasionsScreen extends ConsumerWidget {
  const OccasionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(occasionSettingsProvider);
    final notifier = ref.read(occasionSettingsProvider.notifier);
    final unlocked = ref.watch(occasionAutoSendUnlockedProvider);
    final abilities = ref.watch(aiAbilitiesProvider);
    final aiOn = ref.watch(aiFeatureOnProvider(AiFeatureSwitch.greetings));
    final introStyle = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    Future<void> pickTime() async {
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(
          hour: settings.minuteOfDay ~/ 60,
          minute: settings.minuteOfDay % 60,
        ),
      );
      if (picked == null) return;
      notifier.edit(
        (s) => s.copyWith(minuteOfDay: picked.hour * 60 + picked.minute),
      );
    }

    Future<void> pickHolidayChats() async {
      final picked = await pushChatPicker(
        context,
        title: l10n.occasionsHolidayChatsTitle,
        initial: settings.holidayChats,
        include: (chat) => !chat.isPendingRequest,
      );
      if (picked == null) return;
      notifier.edit(
        (s) => s.copyWith(holidayChats: {for (final c in picked) c.id}),
      );
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.occasionsTitle)),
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
              child: ShortText(
                l10n.occasionsIntro,
                more: l10n.occasionsMore,
                style: introStyle,
              ),
            ),
            const ShowMoreGap(WeftSpace.lg),
            SwitchListTile(
              key: const ValueKey('occasions-enabled'),
              secondary: const Icon(Icons.cake_outlined),
              title: Text(l10n.occasionsEnableTitle),
              subtitle: Text(l10n.occasionsEnableSubtitle),
              value: settings.enabled,
              onChanged: (on) => notifier.edit((s) => s.copyWith(enabled: on)),
            ),
            if (settings.enabled) ...[
              ListTile(
                key: const ValueKey('occasions-time'),
                leading: const Icon(Icons.schedule_rounded),
                title: Text(l10n.occasionsTimeTitle),
                subtitle: Text(l10n.occasionsTimeSubtitle),
                trailing: Text(
                  occasionTimeLabel(context, settings.minuteOfDay),
                  style: context.text.titleMedium,
                ),
                onTap: () => unawaited(pickTime()),
              ),
              SwitchListTile(
                key: const ValueKey('occasions-ai'),
                secondary: const Icon(Icons.auto_awesome_outlined),
                title: Text(l10n.occasionsAiTitle),
                subtitle: Text(
                  abilities.chat
                      ? l10n.aiFeatureGreetingsBody
                      : aiFeatureHint(l10n, AiNeed.chat, chat: false),
                ),
                value: aiOn && abilities.chat,
                onChanged: abilities.chat
                    ? (on) {
                        AiFeatureSwitch.greetings.write(
                          ref.read(storesProvider).settings,
                          on: on,
                        );
                        ref.read(settingsRevisionProvider.notifier).bump();
                      }
                    : null,
              ),
              if (abilities.chat && aiOn)
                ListTile(
                  leading: const Icon(Icons.edit_note_rounded),
                  title: Text(l10n.occasionsEditPrompt),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AiPromptScreen(
                        feature: AiFeatureSwitch.greetings,
                      ),
                    ),
                  ),
                ),
              SwitchListTile(
                key: const ValueKey('occasions-auto-send'),
                secondary: const Icon(Icons.send_rounded),
                title: Row(
                  children: [
                    Flexible(child: Text(l10n.occasionsAutoSendTitle)),
                    if (!unlocked) ...[
                      const SizedBox(width: WeftSpace.sm),
                      const ProBadge(),
                    ],
                  ],
                ),
                subtitle: Text(l10n.occasionsAutoSendSubtitle),
                value: unlocked && settings.autoSend,
                onChanged: (on) {
                  if (!unlocked) {
                    pushProScreen(context);
                    return;
                  }
                  notifier.edit(
                    (s) => s.copyWith(
                      autoSend: on,
                      // The global switch decides again for everyone.
                      autoSendChats: const {},
                      manualOnlyChats: const {},
                    ),
                  );
                },
              ),
              ShowMore(
                l10n.occasionsAutoSendMore,
                about: l10n.occasionsAutoSendTitle,
                start: ShowMore.besideIcon(context),
              ),
              const ContactGreetingsQuestion(),
              const Divider(height: WeftSpace.xl),
              _Header(
                title: l10n.occasionsHolidaysTitle,
                subtitle: l10n.occasionsHolidaysSubtitle,
              ),
              for (final holiday in Holiday.values)
                SwitchListTile(
                  key: ValueKey('occasions-holiday-${holiday.id}'),
                  title: Text(l10n.holidayName(holiday)),
                  subtitle: Text(
                    _holidayDate(context, holiday.dayIn(clock.now().year)),
                  ),
                  value: settings.holidays.contains(holiday),
                  onChanged: (on) => notifier.edit(
                    (s) => s.copyWith(
                      holidays: on
                          ? {...s.holidays, holiday}
                          : ({...s.holidays}..remove(holiday)),
                    ),
                  ),
                ),
              ListTile(
                key: const ValueKey('occasions-holiday-chats'),
                leading: const Icon(Icons.groups_outlined),
                title: Text(l10n.occasionsHolidayChatsTitle),
                subtitle: Text(
                  l10n.occasionsHolidayChatsCount(settings.holidayChats.length),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => unawaited(pickHolidayChats()),
              ),
              const Divider(height: WeftSpace.xl),
              _Header(
                title: l10n.occasionsTemplatesTitle,
                subtitle: l10n.occasionsTemplatesSubtitle,
              ),
              _TemplateTile(kind: OccasionKind.birthday, settings: settings),
              for (final holiday in Holiday.values)
                _TemplateTile(
                  kind: OccasionKind.holiday,
                  holiday: holiday,
                  settings: settings,
                ),
              const Divider(height: WeftSpace.xl),
              _Header(
                title: l10n.occasionsUpcomingTitle,
                subtitle: l10n.occasionsUpcomingSubtitle,
                more: l10n.occasionsUpcomingMore,
              ),
              const _UpcomingBirthdays(),
            ],
          ],
        ),
      ),
    );
  }

  static String _holidayDate(BuildContext context, CalendarDay day) =>
      DateFormat.MMMMd(
        context.l10n.localeName,
      ).format(DateTime(day.year, day.month, day.day));
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.subtitle, this.more});

  final String title;
  final String subtitle;
  final String? more;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
    child: SettingsSectionHeader(title: title, subtitle: subtitle, more: more),
  );
}

/// One occasion's template, and the way to rewrite it.
class _TemplateTile extends ConsumerWidget {
  const _TemplateTile({
    required this.kind,
    required this.settings,
    this.holiday,
  });

  final OccasionKind kind;
  final Holiday? holiday;
  final OccasionSettings settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final own = settings.templateFor(kind, holiday: holiday);
    final text = own ?? defaultGreetingTemplate(l10n, kind, holiday: holiday);
    final title = kind == OccasionKind.birthday
        ? l10n.occasionsBirthday
        : l10n.holidayName(holiday!);
    return ListTile(
      key: ValueKey(
        'occasions-template-${occasionTemplateId(kind, holiday: holiday)}',
      ),
      leading: const Icon(Icons.text_snippet_outlined),
      title: Text(title),
      subtitle: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.edit_outlined),
      onTap: () async {
        final edited = await showDialog<_TemplateEdit>(
          context: context,
          builder: (_) => _TemplateDialog(title: title, initial: text),
        );
        if (edited == null) return;
        ref
            .read(occasionSettingsProvider.notifier)
            .edit(
              (s) => s.withTemplate(
                kind,
                holiday: holiday,
                text: edited.reset ? null : edited.text,
              ),
            );
      },
    );
  }
}

typedef _TemplateEdit = ({String text, bool reset});

class _TemplateDialog extends StatefulWidget {
  const _TemplateDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_TemplateDialog> createState() => _TemplateDialogState();
}

class _TemplateDialogState extends State<_TemplateDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _text,
        autofocus: true,
        inputFormatters: const [TabMovesFocusFormatter()],
        minLines: 2,
        maxLines: 5,
        decoration: InputDecoration(
          helperText: l10n.occasionsTemplateHelper('{name}'),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop((text: '', reset: true)),
          child: Text(l10n.occasionsTemplateReset),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop((text: _text.text, reset: false)),
          child: Text(MaterialLocalizations.of(context).saveButtonLabel),
        ),
      ],
    );
  }
}

/// The birthdays of the next two months, soonest first.
class _UpcomingBirthdays extends ConsumerWidget {
  const _UpcomingBirthdays();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final upcoming = ref.watch(upcomingBirthdaysProvider);
    final chats = {
      for (final chat in ref.watch(chatsProvider).value ?? const <Chat>[])
        chat.id: chat,
    };
    if (upcoming.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.lg,
          vertical: WeftSpace.sm,
        ),
        child: Text(
          l10n.occasionsUpcomingEmpty,
          style: context.text.bodyMedium?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      );
    }
    final today = CalendarDay.of(clock.now());
    return Column(
      children: [
        for (final entry in upcoming)
          if (chats[entry.chatId] case final chat?)
            ListTile(
              key: ValueKey('occasions-upcoming-${chat.id}'),
              leading: WeftAvatar(
                label: chat.title,
                imageUrl: chat.avatarUrl,
                size: 40,
                networks: chat.networks,
              ),
              title: Text(chat.title),
              subtitle: Text(_when(context, today, entry)),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ContactProfileScreen(chatId: chat.id),
                ),
              ),
            ),
      ],
    );
  }

  static String _when(
    BuildContext context,
    CalendarDay today,
    UpcomingBirthday entry,
  ) {
    final l10n = context.l10n;
    final days = today.daysUntil(entry.day);
    final date = DateFormat.MMMMEEEEd(
      l10n.localeName,
    ).format(DateTime(entry.day.year, entry.day.month, entry.day.day));
    final when = switch (days) {
      0 => l10n.occasionsToday,
      1 => l10n.occasionsTomorrow,
      _ => date,
    };
    final age = entry.age;
    return age == null ? when : l10n.occasionsTurnsAge(when, age);
  }
}
