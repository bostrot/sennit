import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart'
    show TabMovesFocusFormatter, WeftDropdownField, WeftThemeContext;
import 'package:weft_domain/weft_domain.dart';

import '../../app/contacts_access.dart';
import '../../app/localisation.dart';
import '../../app/occasion_providers.dart';
import '../../services/contacts/contact_book.dart' show ContactBirthdayOption;
import '../../services/occasions/occasions.dart';
import '../settings/occasions_screen.dart';
import '../settings/pro_screen.dart';

/// The person page's occasion rows: the birthday, whether the chat gets
/// holiday greetings, and whether its greetings are sent by themselves.
List<Widget> occasionTiles(BuildContext context, WidgetRef ref, Chat chat) {
  final l10n = context.l10n;
  final settings = ref.watch(occasionSettingsProvider);
  final unlocked = ref.watch(occasionAutoSendUnlockedProvider);
  final notifier = ref.read(occasionSettingsProvider.notifier);
  final person = ref.watch(birthdayPersonProvider(chat));
  final fromContacts =
      person?.source == BirthdaySource.contacts && person!.maySend;
  final sends =
      person?.sendsAutomatically(settings) ??
      settings.sendsAutomatically(chat.id);
  return [
    if (!chat.isGroup) BirthdayTile(chat: chat),
    if (settings.enabled && settings.holidays.isNotEmpty)
      SwitchListTile(
        key: const ValueKey('contact-holiday-greetings'),
        secondary: const Icon(Icons.celebration_outlined),
        title: Text(l10n.contactHolidayGreetingsTitle),
        subtitle: Text(l10n.contactHolidayGreetingsSubtitle),
        value: settings.holidayChats.contains(chat.id),
        onChanged: (on) =>
            notifier.edit((s) => s.withHolidayChat(chat.id, on: on)),
      ),
    if (settings.enabled)
      SwitchListTile(
        key: const ValueKey('contact-greetings-auto-send'),
        secondary: const Icon(Icons.send_rounded),
        title: Row(
          children: [
            Flexible(child: Text(l10n.contactGreetingsAutoSendTitle)),
            if (!unlocked) ...[const SizedBox(width: 8), const ProBadge()],
          ],
        ),
        subtitle: Text(l10n.contactGreetingsAutoSendSubtitle),
        value: unlocked && sends,
        onChanged: (on) {
          if (!unlocked) {
            pushProScreen(context);
            return;
          }
          // Said for this one person, who is on the screen: also a yes to
          // the birthday above. Turned off, that yes is gone again.
          final answers = ref.read(contactGreetingsProvider.notifier);
          if (on && fromContacts) {
            answers.answer(yes: [person]);
          } else if (!on &&
              person != null &&
              ref.read(contactGreetingsProvider).of(person) == true) {
            answers.answer(forget: [person]);
          }
          notifier.edit(
            (s) => (person?.everyChat ?? [chat]).fold(
              s,
              (s, chat) => s.withChatAutoSend(chat.id, on: on),
            ),
          );
        },
      ),
    if (settings.enabled && unlocked && fromContacts && sends)
      SwitchListTile(
        key: const ValueKey('contact-greetings-birthday'),
        secondary: const SizedBox.shrink(),
        title: Text(l10n.contactGreetingsBirthdayTitle),
        subtitle: Text(l10n.contactGreetingsBirthdaySubtitle),
        value: ref.watch(contactGreetingsProvider).of(person) ?? false,
        onChanged: (on) => ref
            .read(contactGreetingsProvider.notifier)
            .answer(yes: [if (on) person], no: [if (!on) person]),
      ),
  ];
}

/// The person's birthday: what the user entered, or what the address book
/// says, and the way to set or change it.
///
/// Where the address book leaves a doubt it is asked about here, and where it
/// is not read yet it is offered. Nothing of that asks for anything before a
/// tap.
class BirthdayTile extends ConsumerWidget {
  const BirthdayTile({super.key, required this.chat});

  final Chat chat;

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    YearlyDate? initial,
  ) async {
    final result = await showDialog<_BirthdayEdit>(
      context: context,
      builder: (_) =>
          BirthdayDialog(initial: initial, canRemove: initial != null),
    );
    if (result == null || !context.mounted) return;
    // Saved as it was: a contact's birthday is still the contact's.
    if (result.date != null && result.date == initial) return;
    setChatBirthday(ref, chat, result.date);
  }

  Future<void> _choose(
    BuildContext context,
    WidgetRef ref,
    List<ContactBirthdayOption> options,
  ) async {
    final choice = await showDialog<_BirthdayEdit>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(context.l10n.occasionsBirthday),
        children: [
          for (final (index, option) in options.indexed)
            ListTile(
              key: ValueKey('birthday-choice-$index'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(yearlyDateLabel(context, option.date)),
              subtitle: Text(option.name),
              onTap: () => Navigator.of(context).pop((date: option.date)),
            ),
          ListTile(
            key: const ValueKey('birthday-choice-other'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(context.l10n.contactBirthdayChooseOther),
            onTap: () => Navigator.of(context).pop((date: null)),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice.date case final date?) {
      setChatBirthday(ref, chat, date, fromContacts: true);
    } else {
      await _edit(context, ref, null);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final birthday = ref.watch(chatBirthdayProvider(chat));
    final offer = ref.watch(chatBirthdayOfferProvider(chat));
    final single = offer != null && offer.length == 1 ? offer.single : null;
    final String subtitle;
    if (birthday != null) {
      final date = yearlyDateLabel(context, birthday.date);
      subtitle = birthday.source == BirthdaySource.contacts
          ? l10n.contactBirthdayFromContacts(date)
          : date;
    } else if (single != null) {
      subtitle = l10n.contactBirthdayOffer(
        single.name,
        yearlyDateLabel(context, single.date),
      );
    } else if (offer != null) {
      subtitle = l10n.contactBirthdayChoose;
    } else {
      subtitle = l10n.contactBirthdayAdd;
    }
    final row = ListTile(
      key: const ValueKey('contact-birthday'),
      leading: const Icon(Icons.cake_outlined),
      title: Text(l10n.occasionsBirthday),
      subtitle: Text(subtitle),
      trailing: single == null
          ? const Icon(Icons.chevron_right_rounded)
          : TextButton(
              key: const ValueKey('contact-birthday-use'),
              onPressed: () =>
                  setChatBirthday(ref, chat, single.date, fromContacts: true),
              child: Text(l10n.contactBirthdayUse),
            ),
      onTap: () => offer != null && single == null
          ? _choose(context, ref, offer)
          : _edit(context, ref, birthday?.date),
    );
    if (birthday != null ||
        offer != null ||
        !ref.watch(contactBirthdaysOfferedProvider(chat))) {
      return row;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          // Under the text of the row above, past its icon.
          padding: const EdgeInsetsDirectional.only(start: 56, end: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.contactBirthdayUseContacts,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
              TextButton(
                key: const ValueKey('contact-birthday-contacts'),
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => unawaited(requestDeviceContacts(context, ref)),
                child: Text(l10n.setupContactsAction),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

typedef _BirthdayEdit = ({YearlyDate? date});

/// Month, day and — optionally — year. A date picker would demand a year,
/// which for most birthdays nobody knows.
class BirthdayDialog extends StatefulWidget {
  const BirthdayDialog({super.key, this.initial, this.canRemove = false});

  final YearlyDate? initial;
  final bool canRemove;

  @override
  State<BirthdayDialog> createState() => _BirthdayDialogState();
}

class _BirthdayDialogState extends State<BirthdayDialog> {
  late int _month = widget.initial?.month ?? clock.now().month;
  late int _day = widget.initial?.day ?? clock.now().day;
  late final TextEditingController _year = TextEditingController(
    text: widget.initial?.year?.toString() ?? '',
  );

  @override
  void dispose() {
    _year.dispose();
    super.dispose();
  }

  YearlyDate? get _date {
    final yearText = _year.text.trim();
    final year = yearText.isEmpty ? null : int.tryParse(yearText);
    if (yearText.isNotEmpty &&
        (year == null || year < 1900 || year > clock.now().year)) {
      return null;
    }
    return YearlyDate.parse(YearlyDate(_month, _day, year: year).encode());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final months = DateFormat.MMMM(l10n.localeName);
    // Checked against a leap year when no year is given: February 29 is a
    // birthday too.
    final daysInMonth = DateTime.utc(
      int.tryParse(_year.text.trim()) ?? 2000,
      _month + 1,
      0,
    ).day;
    if (_day > daysInMonth) _day = daysInMonth;
    final date = _date;
    return AlertDialog(
      title: Text(l10n.occasionsBirthday),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: WeftDropdownField<int>(
                  key: const ValueKey('birthday-month'),
                  initialValue: _month,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.contactBirthdayMonth,
                  ),
                  items: [
                    for (var m = 1; m <= 12; m++)
                      DropdownMenuItem(
                        value: m,
                        child: Text(months.format(DateTime(2000, m))),
                      ),
                  ],
                  onChanged: (m) => setState(() => _month = m ?? _month),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: WeftDropdownField<int>(
                  key: ValueKey('birthday-day-$_month-$daysInMonth'),
                  initialValue: _day,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.contactBirthdayDay,
                  ),
                  items: [
                    for (var d = 1; d <= daysInMonth; d++)
                      DropdownMenuItem(value: d, child: Text('$d')),
                  ],
                  onChanged: (d) => setState(() => _day = d ?? _day),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('birthday-year'),
            controller: _year,
            keyboardType: TextInputType.number,
            inputFormatters: [
              const TabMovesFocusFormatter(),
              FilteringTextInputFormatter.digitsOnly,
            ],
            maxLength: 4,
            decoration: InputDecoration(
              labelText: l10n.contactBirthdayYear,
              helperText: l10n.contactBirthdayYearHelper,
              errorText: date == null ? l10n.contactBirthdayYearInvalid : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        if (widget.canRemove)
          TextButton(
            onPressed: () => Navigator.of(context).pop((date: null)),
            child: Text(l10n.contactBirthdayRemove),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          key: const ValueKey('birthday-save'),
          onPressed: date == null
              ? null
              : () => Navigator.of(context).pop((date: date)),
          child: Text(MaterialLocalizations.of(context).saveButtonLabel),
        ),
      ],
    );
  }
}
