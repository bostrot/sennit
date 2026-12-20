import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/companion_providers.dart';
import '../../app/localisation.dart';
import '../../services/companion/companion.dart';
import '../../services/companion/companion_prompt.dart' show CompanionFailure;
import '../../services/companion/crisis.dart';
import '../settings/companion_screen.dart';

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

/// The conversation with the companion: a chat like the others, said to be
/// with an AI in its bar, its banner and its first message.
class CompanionChatScreen extends ConsumerStatefulWidget {
  const CompanionChatScreen({super.key});

  @override
  ConsumerState<CompanionChatScreen> createState() =>
      _CompanionChatScreenState();
}

class _CompanionChatScreenState extends ConsumerState<CompanionChatScreen> {
  final _text = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(companionServiceProvider).markRead();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    _text.clear();
    unawaited(ref.read(companionServiceProvider).send(text));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = ref.watch(companionStateProvider);
    final on = ref.watch(companionOnProvider);
    final name = state.settings.nameOr(l10n.companionDefaultName);
    ref.listen(companionStateProvider, (previous, next) {
      if (previous?.conversation.length != next.conversation.length) {
        ref.read(companionServiceProvider).markRead();
      }
    });
    final messages = state.conversation.reversed.toList();
    return Scaffold(
      appBar: WeftAppBar(
        title: Row(
          children: [
            CompanionAvatar(name: name, size: 36),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(
                    l10n.companionAiLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.labelSmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: l10n.companionSettingsTitle,
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const CompanionScreen()),
            ),
          ),
        ],
      ),
      body: WeftReadingPane(
        child: Column(
          children: [
            Expanded(
              child: ListView.builder(
                controller: _scroll,
                reverse: true,
                padding: const EdgeInsets.all(WeftSpace.lg),
                itemCount: messages.length + 2,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return _Status(
                      name: name,
                      thinking: state.thinking,
                      failure: state.failure,
                    );
                  }
                  if (i == messages.length + 1) return _Banner(name: name);
                  final message = messages[i - 1];
                  if (message.kind == CompanionMessageKind.crisisResources) {
                    return const CrisisResourcesCard();
                  }
                  return _Bubble(message: message);
                },
              ),
            ),
            if (on)
              _Composer(controller: _text, name: name, onSend: _send)
            else
              Padding(
                padding: const EdgeInsets.all(WeftSpace.lg),
                child: Text(
                  l10n.companionOffNotice,
                  textAlign: TextAlign.center,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Says at the top of the chat that this is an AI and where the
/// conversation stays.
class _Banner extends StatelessWidget {
  const _Banner({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => Padding(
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
              context.l10n.companionBanner(name),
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

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});

  final CompanionMessage message;

  @override
  Widget build(BuildContext context) {
    final own = !message.fromCompanion;
    final palette = context.palette;
    final time = DateFormat.Hm(
      context.l10n.localeName,
    ).format(message.at.toLocal());
    return Align(
      alignment: own
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: WeftSpace.xxs + 1),
        constraints: const BoxConstraints(maxWidth: 520),
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.md,
          vertical: WeftSpace.sm,
        ),
        decoration: BoxDecoration(
          color: own ? palette.ownBubble : palette.peerBubble,
          borderRadius: BorderRadiusDirectional.only(
            topStart: WeftRadius.lg,
            topEnd: WeftRadius.lg,
            bottomStart: own ? WeftRadius.lg : WeftRadius.xs,
            bottomEnd: own ? WeftRadius.xs : WeftRadius.lg,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: double.infinity,
              child: SelectableText(
                message.text,
                style: context.text.bodyLarge?.copyWith(
                  color: own ? palette.ownBubbleText : palette.peerBubbleText,
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.xxs),
            Text(
              time,
              style: context.text.labelSmall?.copyWith(
                color: (own ? palette.ownBubbleText : palette.peerBubbleText)
                    .withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Robin is writing…", or why no answer came and a way to ask again.
class _Status extends ConsumerWidget {
  const _Status({
    required this.name,
    required this.thinking,
    required this.failure,
  });

  final String name;
  final bool thinking;
  final CompanionFailure? failure;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    if (thinking) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
        child: Row(
          children: [
            const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: WeftSpace.sm),
            Text(
              l10n.companionThinking(name),
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    if (failure == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: context.colors.error),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Text(
              failure == CompanionFailure.notConfigured
                  ? l10n.aiFeatureHintNoAi
                  : l10n.companionFailed,
              style: context.text.bodySmall,
            ),
          ),
          TextButton(
            onPressed: () =>
                unawaited(ref.read(companionServiceProvider).retry()),
            child: Text(l10n.commonRetry),
          ),
        ],
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.name,
    required this.onSend,
  });

  final TextEditingController controller;
  final String name;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.md,
        WeftSpace.xs,
        WeftSpace.md,
        WeftSpace.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('companion-composer'),
              controller: controller,
              minLines: 1,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.send,
              inputFormatters: const [TabMovesFocusFormatter()],
              onSubmitted: (_) => onSend(),
              decoration: InputDecoration(
                hintText: context.l10n.companionComposerHint(name),
                filled: true,
                border: const OutlineInputBorder(
                  borderRadius: WeftRadius.allXl,
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.lg,
                  vertical: WeftSpace.md,
                ),
              ),
            ),
          ),
          const SizedBox(width: WeftSpace.sm),
          IconButton.filled(
            key: const ValueKey('companion-send'),
            tooltip: context.l10n.commonSend,
            icon: const Icon(Icons.send_rounded),
            onPressed: onSend,
          ),
        ],
      ),
    ),
  );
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
