import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/chat_target.dart';
import '../../app/companion_providers.dart';
import '../../app/companion_tool_texts.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../../app/outgoing_card.dart';
import '../../services/companion/companion.dart';
import '../../services/companion/companion_prompt.dart' show CompanionFailure;
import '../../services/companion/companion_service.dart';
import '../../services/companion/crisis.dart';
import '../settings/companion_screen.dart';
import 'companion_messages.dart';
import 'companion_tool_cards.dart';

/// The companion's picture: a spark on the accent, with an "AI" tag on its
/// corner wherever it shows, so it is never taken for a person.
class CompanionAvatar extends StatelessWidget {
  const CompanionAvatar({super.key, required this.name, this.size = 48});

  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final badge = context.l10n.companionAiBadge;
    return Semantics(
      label: context.l10n.companionAvatarSemantics(name),
      image: true,
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [colors.primary, colors.tertiary],
                ),
              ),
              child: Icon(
                Icons.auto_awesome_rounded,
                size: size * 0.5,
                color: colors.onPrimary,
              ),
            ),
            PositionedDirectional(
              end: -2,
              bottom: -2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: WeftRadius.pill,
                  border: Border.all(color: colors.surface, width: 1.5),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    fontSize: size < 40 ? 8 : 10,
                    fontWeight: FontWeight.w700,
                    color: colors.onSecondaryContainer,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The companion's row in the inbox, above the conversations while it is on.
class CompanionEntry extends ConsumerWidget {
  const CompanionEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(companionOnProvider)) return const SizedBox.shrink();
    final state = ref.watch(companionStateProvider);
    final l10n = context.l10n;
    final name = state.settings.nameOr(l10n.companionDefaultName);
    final last = state.conversation.isEmpty ? null : state.conversation.last;
    final preview = last == null
        ? l10n.companionAiLabel
        : last.kind == CompanionMessageKind.crisisResources
        ? l10n.companionCrisisTitle
        : last.card != null
        ? outgoingCardTitle(l10n, last.card!)
        : last.text.replaceAll(RegExp(r'\s+'), ' ');
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: WeftFocusable(
        key: const ValueKey('companion-entry'),
        label: semanticsSentence([
          l10n.companionAvatarSemantics(name),
          if (state.unread) l10n.companionUnread,
          preview,
        ]),
        onTap: () => openCompanionChat(context),
        borderRadius: WeftRadius.allMd,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.md,
            vertical: WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: context.colors.surfaceContainerHigh,
            borderRadius: WeftRadius.allMd,
          ),
          child: Row(
            children: [
              CompanionAvatar(name: name, size: 40),
              const SizedBox(width: WeftSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodySmall?.copyWith(
                        color: state.unread
                            ? context.colors.onSurface
                            : context.colors.onSurfaceVariant,
                        fontWeight: state.unread ? FontWeight.w600 : null,
                      ),
                    ),
                  ],
                ),
              ),
              if (state.unread)
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsetsDirectional.only(start: WeftSpace.sm),
                  decoration: BoxDecoration(
                    color: context.colors.primary,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the companion's chat.
void openCompanionChat(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const CompanionChatScreen()));

/// The conversation with the companion: the parts of a normal chat with a
/// [ChatTarget] in place of a room, said to be with an AI in its bar, its
/// banner and its first message.
class CompanionChatScreen extends ConsumerStatefulWidget {
  const CompanionChatScreen({super.key});

  @override
  ConsumerState<CompanionChatScreen> createState() =>
      _CompanionChatScreenState();
}

class _CompanionChatScreenState extends ConsumerState<CompanionChatScreen> {
  final _messages = CompanionMessageAdapter();

  /// Whether the conversation is in view. As a tab it stays built behind the
  /// others, and what arrives there has not been read.
  bool _inView = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inView = TickerMode.valuesOf(context).enabled;
    if (inView == _inView) return;
    _inView = inView;
    if (!inView) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(companionServiceProvider).markRead();
    });
  }

  void _openSettings() => unawaited(
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const CompanionScreen())),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = ref.watch(companionStateProvider);
    final on = ref.watch(companionOnProvider);
    final service = ref.watch(companionServiceProvider);
    final name = state.settings.nameOr(l10n.companionDefaultName);
    ref.listen(companionStateProvider, (previous, next) {
      if (_inView &&
          previous?.conversation.length != next.conversation.length) {
        ref.read(companionServiceProvider).markRead();
      }
    });
    final byId = {for (final m in state.conversation) m.id: m};
    return ref.watch(chatTargetViewProvider)(
      ChatTarget(
        id: kCompanionTargetId,
        name: name,
        subtitle: l10n.companionAiLabel,
        avatar: (size) => CompanionAvatar(name: name, size: size),
        openHint: l10n.companionSettingsTitle,
        onOpen: _openSettings,
        actions: [
          (
            icon: Icons.tune_rounded,
            tooltip: l10n.companionSettingsTitle,
            onPressed: _openSettings,
          ),
        ],
        messages: _messages.adapt(
          state.conversation,
          name: name,
          you: l10n.commonYou,
        ),
        typing: state.thinking ? l10n.companionThinking(name) : null,
        notice: _Banner(name: name),
        rowBuilder: (context, id) => switch (byId[id]) {
          CompanionMessage(kind: CompanionMessageKind.crisisResources) =>
            const CrisisResourcesCard(),
          CompanionMessage(:final id, :final text, :final at, :final card?) =>
            OutgoingCardView(
              id: id,
              text: text,
              at: at,
              card: card,
              outbox: ref.watch(companionOutboxProvider),
            ),
          _ => null,
        },
        belowNewest: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (state.failure case final failure? when !state.thinking)
              _Failure(name: name, failure: failure),
            CompanionToolStatus(name: name),
          ],
        ),
        aboveComposer: on ? const CompanionModeChip() : null,
        insteadOfComposer: on ? null : const _OffNotice(),
        composerLabel: l10n.companionComposerHint(name),
        onSend: (text, {replyTo}) =>
            unawaited(service.send(text, replyTo: replyTo)),
        canDelete: (id) => switch (byId[id]) {
          final message? => CompanionService.canDelete(message),
          null => false,
        },
        onDelete: (id) => unawaited(service.deleteMessage(id)),
        deleteBody: l10n.companionDeleteMessageBody(name),
        draft: service.draft,
        saveDraft: service.saveDraft,
      ),
    );
  }
}

/// In the composer's place while the companion is off.
class _OffNotice extends StatelessWidget {
  const _OffNotice();

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.all(WeftSpace.lg),
      child: Text(
        context.l10n.companionOffNotice,
        textAlign: TextAlign.center,
        style: context.text.bodyMedium?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
    ),
  );
}

/// Says at the top of the chat that this is an AI and where the
/// conversation stays.
class _Banner extends ConsumerWidget {
  const _Banner({required this.name});

  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.only(bottom: WeftSpace.lg),
    child: Container(
      padding: const EdgeInsets.all(WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.secondaryContainer,
        borderRadius: WeftRadius.allMd,
      ),
      child: Row(
        children: [
          Icon(
            Icons.smart_toy_outlined,
            color: context.colors.onSecondaryContainer,
          ),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Text(
              [
                if (ref.watch(companionBackendProvider) ==
                    CompanionBackend.onDevice)
                  context.l10n.companionBanner(name)
                else
                  context.l10n.companionBannerRemote(name),
                if (ref.watch(companionToolsActiveProvider))
                  ...companionToolsPrivacy(
                    context.l10n,
                    name,
                    ref.watch(companionToolSettingsProvider),
                  ),
              ].join(' '),
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Why no answer came, and a way to ask again.
class _Failure extends ConsumerWidget {
  const _Failure({required this.name, required this.failure});

  final String name;
  final CompanionFailure failure;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: context.colors.error),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            // The button goes under the words where both do not fit: large
            // text, or a long language.
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(switch (failure) {
                  CompanionFailure.notConfigured => l10n.aiFeatureHintNoAi,
                  CompanionFailure.stopped => l10n.companionStopped,
                  CompanionFailure.toolLimit => l10n.companionToolLimit(name),
                  _ => l10n.companionFailed,
                }, style: context.text.bodySmall),
                TextButton(
                  onPressed: () =>
                      unawaited(ref.read(companionServiceProvider).retry()),
                  child: Text(l10n.commonRetry),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The helplines for the user's country, shown in the chat whenever a
/// message reads like a crisis.
class CrisisResourcesCard extends StatelessWidget {
  const CrisisResourcesCard({super.key, this.resources});

  /// The lines to show; the user's own country's when null.
  final CrisisResources? resources;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final lines = resources ?? companionCrisisResources();
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
      child: Container(
        key: const ValueKey('companion-crisis-card'),
        padding: const EdgeInsets.all(WeftSpace.lg),
        decoration: BoxDecoration(
          color: colors.tertiaryContainer,
          borderRadius: WeftRadius.allLg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.favorite_rounded, color: colors.onTertiaryContainer),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      l10n.companionCrisisTitle,
                      style: context.text.titleSmall?.copyWith(
                        color: colors.onTertiaryContainer,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.sm),
            Text(
              lines.lines.isEmpty
                  ? l10n.companionCrisisBodyFallback
                  : l10n.companionCrisisBody,
              style: context.text.bodyMedium?.copyWith(
                color: colors.onTertiaryContainer,
              ),
            ),
            for (final line in lines.lines)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  line.name,
                  style: TextStyle(color: colors.onTertiaryContainer),
                ),
                subtitle: Text(
                  line.note == null
                      ? line.number
                      // l10n-ignore: a helpline's number and its own note.
                      : '${line.number} · ${line.note}',
                  style: TextStyle(color: colors.onTertiaryContainer),
                ),
                trailing: IconButton.filledTonal(
                  tooltip: l10n.companionCrisisCall(line.name),
                  icon: const Icon(Icons.call_rounded),
                  onPressed: () =>
                      unawaited(launchUrl(Uri(scheme: 'tel', path: line.dial))),
                ),
              ),
            if (lines.lines.isEmpty)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: Text(l10n.companionCrisisFindLine),
                  onPressed: () => unawaited(
                    launchUrl(
                      Uri.parse(kFindAHelplineUrl),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: WeftSpace.xs),
            Text(
              lines.emergency.isEmpty
                  ? l10n.companionCrisisEmergencyLocal
                  : l10n.companionCrisisEmergency(lines.emergency),
              style: context.text.bodySmall?.copyWith(
                color: colors.onTertiaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
