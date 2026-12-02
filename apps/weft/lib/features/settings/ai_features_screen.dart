import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/reply_draft_providers.dart' show aiComposerButtonWanted;
import '../../app/stores.dart';
import 'auto_reply_screen.dart';
import 'person_memory_settings_screen.dart';
import 'quick_messages_screen.dart';

/// What the AI does, apart from where it runs: the switches for the
/// features that work on their own, and the doors to the ones with settings
/// of their own.
///
/// The two switches also live where they are first looked for — the reply
/// chips with the notifications, the composer button on the settings list
/// for someone without Pro — and are the same settings there.
class AiFeaturesScreen extends ConsumerWidget {
  const AiFeaturesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesProvider).settings;

    void push(Widget screen) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));

    void setBool(String key, bool value) {
      settings.setBool(key, value: value);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    Widget tile({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required Widget screen,
    }) => ListTile(
      key: key,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => push(screen),
    );

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.aiFeaturesTitle)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: Text(
                l10n.aiFeaturesIntro,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            SwitchListTile(
              key: const ValueKey('ai-feature-composer'),
              secondary: const Icon(Icons.auto_awesome_rounded),
              title: Text(l10n.aiComposerButtonTitle),
              subtitle: Text(l10n.aiComposerButtonSubtitle),
              value: aiComposerButtonWanted(settings),
              onChanged: (v) => setBool(WeftSettings.aiComposerButton, v),
            ),
            SwitchListTile(
              key: const ValueKey('ai-feature-smart-replies'),
              secondary: const Icon(Icons.quickreply_outlined),
              title: Text(l10n.notificationsSmartRepliesTitle),
              subtitle: Text(l10n.notificationsSmartRepliesSubtitle),
              value: settings.getBool(
                WeftSettings.notifySmartReplies,
                fallback: true,
              ),
              onChanged: (v) => setBool(WeftSettings.notifySmartReplies, v),
            ),
            tile(
              key: const ValueKey('ai-feature-quick-messages'),
              icon: Icons.bolt_rounded,
              title: l10n.quickMessageSheetTitle,
              subtitle: l10n.quickMessagesSettingsSubtitle,
              screen: const QuickMessagesScreen(),
            ),
            tile(
              key: const ValueKey('ai-feature-memory'),
              icon: Icons.sticky_note_2_outlined,
              title: l10n.personMemorySettingsTitle,
              subtitle: l10n.personMemorySettingsSubtitle,
              screen: const PersonMemorySettingsScreen(),
            ),
            tile(
              key: const ValueKey('ai-feature-auto-reply'),
              icon: Icons.smart_toy_outlined,
              title: l10n.settingsAutoReplyTitle,
              subtitle: l10n.settingsAutoReplySubtitle,
              screen: const AutoReplyScreen(),
            ),
          ],
        ),
      ),
    );
  }
}
