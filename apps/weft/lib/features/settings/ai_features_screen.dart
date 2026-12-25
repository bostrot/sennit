import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/ai_features.dart';
import '../../app/companion_providers.dart' show setCompanionOn;
import '../../app/localisation.dart';
import '../../app/reply_reminder_providers.dart';
import '../../app/sennit_ai_search.dart';
import '../../app/stores.dart';
import '../../services/ai/ai_binding.dart';
import 'ai_advanced_screen.dart';
import 'ai_prompt_screen.dart';
import 'auto_reply_screen.dart';
import 'companion_screen.dart';
import 'occasions_screen.dart';
import 'person_memory_settings_screen.dart';
import 'quick_messages_screen.dart';
import 'reply_reminders_screen.dart';

/// Every AI feature on one list, each with what it does and its own switch,
/// and under Advanced the prompts the user may rewrite.
///
/// Where the AI runs is the AI screen's question; this is what it does. A
/// switch the user never touched is on whenever what the feature needs is set
/// up ([aiFeatureOn]); one that cannot run here says why instead. Several
/// switches also live where they were first looked for — the reply chips with
/// the notifications, the memory on its own screen — and are the same
/// settings there.
class AiFeaturesScreen extends ConsumerWidget {
  const AiFeaturesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesProvider).settings;
    final abilities = ref.watch(aiAbilitiesProvider);

    void push(Widget screen) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));

    void set(AiFeatureSwitch feature, bool on) {
      if (feature == AiFeatureSwitch.replyCheck) {
        // Through the reminders' own settings, which replan on a change.
        ref
            .read(replyReminderSettingsProvider.notifier)
            .edit((s) => s.copyWith(askAi: on));
      } else if (feature == AiFeatureSwitch.companion) {
        // Through its own switch, which lets it introduce itself or take
        // back what it prepared.
        setCompanionOn(ref, on: on);
        return;
      } else {
        feature.write(settings, on: on);
      }
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    final introStyle = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.aiFeaturesTitle)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: Text(l10n.aiFeaturesIntro, style: introStyle),
            ),
            for (final feature in AiFeatureSwitch.values)
              _FeatureTile(
                key: ValueKey('ai-feature-${feature.name}'),
                feature: feature,
                on: aiFeatureOn(settings, feature, abilities),
                abilities: abilities,
                onChanged: (on) => set(feature, on),
                onOpen: switch (_screenFor(feature)) {
                  final screen? => () => push(screen),
                  null => null,
                },
              ),
            const Divider(height: WeftSpace.xl),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.sm,
                WeftSpace.lg,
                WeftSpace.xs,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  l10n.aiPromptsSectionTitle,
                  style: context.text.titleSmall,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                0,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: Text(l10n.aiPromptsSectionIntro, style: introStyle),
            ),
            for (final feature in AiFeatureSwitch.values)
              if (feature.prompt case final prompt?)
                _PromptTile(
                  key: ValueKey('ai-prompt-${prompt.id}'),
                  title: aiFeatureTitle(l10n, feature),
                  status: _promptStatus(
                    l10n,
                    storedAiPrompt(settings.aiPrompts, prompt),
                    prompt,
                  ),
                  broken: _broken(settings, prompt),
                  onTap: () => push(AiPromptScreen(feature: feature)),
                ),
          ],
        ),
      ),
    );
  }

  static bool _broken(SettingsStore settings, AiPrompt prompt) {
    final stored = storedAiPrompt(settings.aiPrompts, prompt);
    return stored != null && validateAiPrompt(prompt, stored) != null;
  }

  static String _promptStatus(AppL10n l10n, String? stored, AiPrompt prompt) {
    if (stored == null) return l10n.aiPromptStatusBuiltIn;
    return validateAiPrompt(prompt, stored) == null
        ? l10n.aiPromptStatusEdited
        : l10n.aiPromptStatusBroken;
  }

  /// The screen with a feature's own settings, when it has one.
  static Widget? _screenFor(AiFeatureSwitch feature) => switch (feature) {
    AiFeatureSwitch.quickMessages => const QuickMessagesScreen(),
    AiFeatureSwitch.autoReply => const AutoReplyScreen(),
    AiFeatureSwitch.greetings => const OccasionsScreen(),
    AiFeatureSwitch.companion => const CompanionScreen(),
    AiFeatureSwitch.replyCheck => const ReplyRemindersScreen(),
    AiFeatureSwitch.personMemory ||
    AiFeatureSwitch.memoryLearning => const PersonMemorySettingsScreen(),
    AiFeatureSwitch.transcription ||
    AiFeatureSwitch.smartSearch => const AiAdvancedScreen(),
    _ => null,
  };
}

/// One feature: what it does, why it cannot run when it cannot, and its
/// switch. A tap opens its own settings when it has some, and otherwise flips
/// the switch.
class _FeatureTile extends ConsumerWidget {
  const _FeatureTile({
    super.key,
    required this.feature,
    required this.on,
    required this.abilities,
    required this.onChanged,
    this.onOpen,
  });

  final AiFeatureSwitch feature;
  final bool on;
  final AiAbilities abilities;
  final ValueChanged<bool> onChanged;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final runs = abilities.canRun(feature.need);
    final hint = abilities.has(feature.need)
        ? null
        // Sennit AI has the model; what is missing is the user's yes.
        : feature.need == AiNeed.search &&
              (ref.watch(searchByMeaningAsksProvider) ||
                  ref.watch(searchByMeaningOffProvider))
        ? l10n.searchMeaningAskTitle
        : aiFeatureHint(l10n, feature.need, chat: abilities.chat);
    return ListTile(
      leading: Icon(_icons[feature]),
      title: Text(aiFeatureTitle(l10n, feature)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(aiFeatureBody(l10n, feature)),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.xs),
              child: Text(
                hint,
                style: context.text.labelMedium?.copyWith(
                  color: context.colors.tertiary,
                ),
              ),
            ),
        ],
      ),
      isThreeLine: hint != null,
      trailing: Switch(value: on && runs, onChanged: runs ? onChanged : null),
      onTap: onOpen ?? (runs ? () => onChanged(!on) : null),
    );
  }

  static const Map<AiFeatureSwitch, IconData> _icons = {
    AiFeatureSwitch.replySuggestions: Icons.quickreply_outlined,
    AiFeatureSwitch.replyDraft: Icons.auto_awesome_rounded,
    AiFeatureSwitch.quickMessages: Icons.bolt_rounded,
    AiFeatureSwitch.greetings: Icons.cake_outlined,
    AiFeatureSwitch.companion: Icons.auto_awesome_rounded,
    AiFeatureSwitch.autoReply: Icons.smart_toy_outlined,
    AiFeatureSwitch.translation: Icons.g_translate_rounded,
    AiFeatureSwitch.replyCheck: Icons.notifications_active_outlined,
    AiFeatureSwitch.goodToKnow: Icons.groups_outlined,
    AiFeatureSwitch.calendarEvents: Icons.event_outlined,
    AiFeatureSwitch.todo: Icons.checklist_rounded,
    AiFeatureSwitch.todoDifficulty: Icons.fitness_center_rounded,
    AiFeatureSwitch.imageDescriptions: Icons.image_search_rounded,
    AiFeatureSwitch.personMemory: Icons.sticky_note_2_outlined,
    AiFeatureSwitch.memoryLearning: Icons.psychology_outlined,
    AiFeatureSwitch.noteSummaries: Icons.compress_rounded,
    AiFeatureSwitch.transcription: Icons.record_voice_over_outlined,
    AiFeatureSwitch.smartSearch: Icons.manage_search_rounded,
  };
}

class _PromptTile extends StatelessWidget {
  const _PromptTile({
    super.key,
    required this.title,
    required this.status,
    required this.broken,
    required this.onTap,
  });

  final String title;
  final String status;
  final bool broken;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(
      broken ? Icons.error_outline_rounded : Icons.edit_note_rounded,
      color: broken ? context.colors.error : null,
    ),
    title: Text(title),
    subtitle: Text(
      status,
      style: broken ? TextStyle(color: context.colors.error) : null,
    ),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: onTap,
  );
}

/// A feature's name on the list and in the prompt editor.
String aiFeatureTitle(AppL10n l10n, AiFeatureSwitch feature) =>
    switch (feature) {
      AiFeatureSwitch.replySuggestions => l10n.notificationsSmartRepliesTitle,
      AiFeatureSwitch.replyDraft => l10n.aiFeatureDraftTitle,
      AiFeatureSwitch.quickMessages => l10n.quickMessageSheetTitle,
      AiFeatureSwitch.greetings => l10n.occasionsTitle,
      AiFeatureSwitch.companion => l10n.companionTitle,
      AiFeatureSwitch.autoReply => l10n.settingsAutoReplyTitle,
      AiFeatureSwitch.translation => l10n.aiFeatureTranslateTitle,
      AiFeatureSwitch.replyCheck => l10n.aiFeatureReplyCheckTitle,
      AiFeatureSwitch.goodToKnow => l10n.nowGoodToKnow,
      AiFeatureSwitch.calendarEvents => l10n.aiFeatureCalendarTitle,
      AiFeatureSwitch.todo => l10n.todoAiTitle,
      AiFeatureSwitch.todoDifficulty => l10n.aiFeatureTodoDifficultyTitle,
      AiFeatureSwitch.imageDescriptions => l10n.aiFeatureImagesTitle,
      AiFeatureSwitch.personMemory => l10n.personMemorySettingsTitle,
      AiFeatureSwitch.memoryLearning => l10n.aiFeatureLearningTitle,
      AiFeatureSwitch.noteSummaries => l10n.aiFeatureNoteSummaryTitle,
      AiFeatureSwitch.transcription => l10n.aiCapabilityVoice,
      AiFeatureSwitch.smartSearch => l10n.aiFeatureSearchTitle,
    };

/// What a feature does, in a line.
String aiFeatureBody(AppL10n l10n, AiFeatureSwitch feature) =>
    switch (feature) {
      AiFeatureSwitch.replySuggestions => l10n.aiFeatureSuggestionsBody,
      AiFeatureSwitch.replyDraft => l10n.aiFeatureDraftBody,
      AiFeatureSwitch.quickMessages => l10n.quickMessagesSettingsSubtitle,
      AiFeatureSwitch.greetings => l10n.aiFeatureGreetingsBody,
      AiFeatureSwitch.companion => l10n.aiFeatureCompanionBody,
      AiFeatureSwitch.autoReply => l10n.settingsAutoReplySubtitle,
      AiFeatureSwitch.translation => l10n.aiFeatureTranslateBody,
      AiFeatureSwitch.replyCheck => l10n.aiFeatureReplyCheckBody,
      AiFeatureSwitch.goodToKnow => l10n.aiFeatureGoodToKnowBody,
      AiFeatureSwitch.calendarEvents => l10n.aiFeatureCalendarBody,
      AiFeatureSwitch.todo => l10n.aiFeatureTodoBody,
      AiFeatureSwitch.todoDifficulty => l10n.aiFeatureTodoDifficultyBody,
      AiFeatureSwitch.imageDescriptions => l10n.aiFeatureImagesBody,
      AiFeatureSwitch.personMemory => l10n.personMemorySettingsSubtitle,
      AiFeatureSwitch.memoryLearning => l10n.aiFeatureLearningBody,
      AiFeatureSwitch.noteSummaries => l10n.aiFeatureNoteSummaryBody,
      AiFeatureSwitch.transcription => l10n.aiCapabilityVoiceSubtitle,
      AiFeatureSwitch.smartSearch => l10n.aiCapabilitySearchSubtitle,
    };

/// Why a feature needing [need] does not run fully here. [chat] is whether a
/// chat model is set up at all — without one, that is the first thing to do.
String aiFeatureHint(AppL10n l10n, AiNeed need, {required bool chat}) {
  if (!chat && need != AiNeed.search && need != AiNeed.voice) {
    return l10n.aiFeatureHintNoAi;
  }
  return switch (need) {
    AiNeed.chat => l10n.aiFeatureHintNoAi,
    AiNeed.vision => l10n.aiFeatureHintVision,
    AiNeed.longContext => l10n.aiFeatureHintLongContext,
    AiNeed.search => l10n.aiFeatureHintSearch,
    AiNeed.voice => l10n.aiFeatureHintVoice,
  };
}
