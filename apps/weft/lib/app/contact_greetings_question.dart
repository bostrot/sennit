import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';
import 'occasion_providers.dart';

/// Asks whether the people whose birthday was found in the address book are
/// greeted automatically too, as the settings say for everyone: yes, no, or
/// only some. Until then they are not. Nothing when there is nobody to ask
/// about.
class ContactGreetingsQuestion extends ConsumerWidget {
  const ContactGreetingsQuestion({super.key});

  /// How many are named; the rest are counted, and listed behind "Choose".
  static const int _named = 3;

  Future<void> _choose(
    BuildContext context,
    WidgetRef ref,
    List<BirthdayPerson> people,
  ) async {
    final answers = ref.read(contactGreetingsProvider.notifier);
    final chosen = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _ChoosePeople(people: people),
    );
    if (chosen == null) return;
    answers.answer(
      yes: people.where((person) => chosen.contains(person.chat.id)),
      no: people.where((person) => !chosen.contains(person.chat.id)),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final people = ref.watch(contactGreetingsToAskProvider);
    if (people.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n;
    final answers = ref.read(contactGreetingsProvider.notifier);
    final names = people.take(_named).map((person) => person.title).join(', ');
    final more = people.length - _named;
    final quiet = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    // As wide as its label, so that the first one starts under the text.
    final button = TextButton.styleFrom(
      minimumSize: const Size(48, 40),
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: Container(
        key: const ValueKey('contact-greetings-question'),
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.md,
          WeftSpace.sm,
          WeftSpace.md,
          WeftSpace.xs,
        ),
        decoration: BoxDecoration(
          color: context.colors.surfaceContainerHigh,
          borderRadius: WeftRadius.allMd,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.cake_outlined, size: 20, color: context.colors.primary),
            const SizedBox(width: WeftSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.contactGreetingsFound(people.length),
                    style: context.text.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    more > 0 ? l10n.contactGreetingsMore(names, more) : names,
                    style: quiet,
                  ),
                  Text(l10n.contactGreetingsAsk(people.length), style: quiet),
                  // The labels in line with the text above them.
                  Transform.translate(
                    offset: Offset(
                      Directionality.of(context) == TextDirection.rtl
                          ? WeftSpace.md
                          : -WeftSpace.md,
                      0,
                    ),
                    child: Wrap(
                      children: [
                        TextButton(
                          key: const ValueKey('contact-greetings-yes'),
                          style: button,
                          onPressed: () => answers.answer(yes: people),
                          child: Text(l10n.contactGreetingsYes),
                        ),
                        if (people.length > 1)
                          TextButton(
                            key: const ValueKey('contact-greetings-choose'),
                            style: button,
                            onPressed: () =>
                                unawaited(_choose(context, ref, people)),
                            child: Text(l10n.contactGreetingsChoose),
                          ),
                        TextButton(
                          key: const ValueKey('contact-greetings-no'),
                          style: button,
                          onPressed: () => answers.answer(no: people),
                          child: Text(l10n.contactGreetingsNo),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Everyone asked about, nobody ticked: whoever is not stays a draft.
class _ChoosePeople extends StatefulWidget {
  const _ChoosePeople({required this.people});

  final List<BirthdayPerson> people;

  @override
  State<_ChoosePeople> createState() => _ChoosePeopleState();
}

class _ChoosePeopleState extends State<_ChoosePeople> {
  final Set<String> _chosen = {};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.contactGreetingsChooseTitle),
    contentPadding: const EdgeInsets.symmetric(vertical: WeftSpace.md),
    content: SizedBox(
      width: 400,
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final chat in widget.people.map((person) => person.chat))
            CheckboxListTile(
              key: ValueKey('contact-greetings-person-${chat.id}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(chat.title),
              value: _chosen.contains(chat.id),
              onChanged: (on) => setState(
                () => on ?? false
                    ? _chosen.add(chat.id)
                    : _chosen.remove(chat.id),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        key: const ValueKey('contact-greetings-save'),
        onPressed: () => Navigator.of(context).pop(_chosen),
        child: Text(MaterialLocalizations.of(context).saveButtonLabel),
      ),
    ],
  );
}
