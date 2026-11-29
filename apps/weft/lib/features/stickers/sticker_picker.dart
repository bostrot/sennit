import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/localisation.dart';
import '../chat/emoji_picker_sheet.dart';
import 'sticker_image.dart';
import 'sticker_providers.dart';
import 'stickers_screen.dart';

/// What the composer's emoji-and-stickers panel was closed with.
sealed class ComposerPick {
  const ComposerPick();
}

/// An emoji to put into the message at the caret.
class EmojiPick extends ComposerPick {
  const EmojiPick(this.emoji);
  final String emoji;
}

/// A sticker to send at once, on its own.
class StickerPick extends ComposerPick {
  const StickerPick(this.sticker);
  final Sticker sticker;
}

/// The composer's panel: an Emoji tab and, where a sticker can be sent, a
/// Stickers tab. [roomId] is the room the next message goes to; its own packs
/// are offered alongside the user's, as MSC2545 has it.
Future<ComposerPick?> showComposerPicker(
  BuildContext context, {
  BuildContext? anchorContext,
  String? roomId,
  bool stickers = true,
}) {
  return showWeftPanel<ComposerPick>(
    context: context,
    anchorContext: anchorContext,
    showDragHandle: true,
    isScrollControlled: true,
    width: 360,
    builder: (_) => ComposerPicker(roomId: roomId, stickers: stickers),
  );
}

class ComposerPicker extends StatelessWidget {
  const ComposerPicker({super.key, this.roomId, this.stickers = true});

  final String? roomId;
  final bool stickers;

  @override
  Widget build(BuildContext context) {
    final height = context.isDesktop
        ? 440.0
        : MediaQuery.sizeOf(context).height * 0.6;
    void pick(ComposerPick pick) => Navigator.of(context).pop(pick);
    if (!stickers) {
      return EmojiPicker(onPick: (e) => pick(EmojiPick(e)), height: height);
    }
    final l10n = context.l10n;
    return DefaultTabController(
      length: 2,
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            TabBar(
              tabs: [
                Tab(text: l10n.composerPickerEmoji),
                Tab(text: l10n.composerPickerStickers),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  EmojiPicker(onPick: (e) => pick(EmojiPick(e))),
                  StickerPicker(
                    roomId: roomId,
                    onPick: (s) => pick(StickerPick(s)),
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

/// The user's recent stickers and packs, one tab each.
class StickerPicker extends ConsumerStatefulWidget {
  const StickerPicker({super.key, this.roomId, required this.onPick});

  final String? roomId;
  final ValueChanged<Sticker> onPick;

  @override
  ConsumerState<StickerPicker> createState() => _StickerPickerState();
}

class _StickerPickerState extends ConsumerState<StickerPicker> {
  /// The selected pack's id; null is the recents.
  String? _tab;
  bool _chosen = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final packs = ref.watch(stickerPacksInProvider(widget.roomId));
    final recents = ref.watch(stickerRecentsProvider);
    final download = ref.watch(stickerDownloadProvider);

    if (packs.isEmpty && recents.isEmpty) {
      return _Empty(onManage: () => _openSettings(context));
    }

    // The recents first when there are any, else the first pack — until the
    // user picks a tab, then theirs for as long as it is there.
    final ids = <String?>[
      if (recents.isNotEmpty) null,
      ...packs.map((p) => p.id),
    ];
    final tab = _chosen && ids.contains(_tab) ? _tab : ids.first;
    final pack = packs.where((p) => p.id == tab).firstOrNull;
    final shown = pack?.stickers ?? recents;
    final heading = pack == null
        ? l10n.emojiGroupRecent
        : stickerPackName(context, pack);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm),
          child: Row(
            children: [
              if (recents.isNotEmpty)
                IconButton(
                  tooltip: l10n.emojiGroupRecent,
                  isSelected: tab == null,
                  color: context.colors.onSurfaceVariant,
                  selectedIcon: Icon(
                    Icons.history_rounded,
                    color: context.colors.primary,
                  ),
                  icon: const Icon(Icons.history_rounded),
                  onPressed: () => setState(() {
                    _chosen = true;
                    _tab = null;
                  }),
                ),
              for (final p in packs)
                IconButton(
                  tooltip: stickerPackName(context, p),
                  isSelected: tab == p.id,
                  style: IconButton.styleFrom(
                    backgroundColor: tab == p.id
                        ? context.colors.secondaryContainer
                        : null,
                  ),
                  icon: StickerImage(p.coverUrl, size: 28),
                  onPressed: () => setState(() {
                    _chosen = true;
                    _tab = p.id;
                  }),
                ),
              IconButton(
                tooltip: l10n.stickersManage,
                color: context.colors.onSurfaceVariant,
                icon: const Icon(Icons.tune_rounded),
                onPressed: () => _openSettings(context),
              ),
            ],
          ),
        ),
        if (!download)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.lg,
              0,
              WeftSpace.sm,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.stickersAutoDownloadOff,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      ref.read(stickerDownloadAllowedProvider.notifier).allow(),
                  child: Text(l10n.stickersLoad),
                ),
              ],
            ),
          ),
        Expanded(
          child: _StickerGrid(
            key: ValueKey(tab),
            heading: heading,
            stickers: shown,
            onPick: (sticker) {
              ref.read(stickerRecentsProvider.notifier).note(sticker);
              widget.onPick(sticker);
            },
          ),
        ),
      ],
    );
  }

  void _openSettings(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const StickersScreen()));
  }
}

/// [pack]'s name, the user's own pack called what this language calls it
/// unless they named it.
String stickerPackName(BuildContext context, StickerPack pack) =>
    pack.name.trim().isEmpty ? context.l10n.stickersPersonalPack : pack.name;

class _Empty extends StatelessWidget {
  const _Empty({required this.onManage});

  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sticky_note_2_outlined,
              size: 48,
              color: context.colors.outline,
            ),
            const SizedBox(height: WeftSpace.md),
            Text(
              l10n.stickersEmptyTitle,
              style: context.text.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: WeftSpace.xs),
            Text(
              l10n.stickersEmptyBody,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: WeftSpace.md),
            OutlinedButton(
              onPressed: onManage,
              child: Text(l10n.stickersManage),
            ),
          ],
        ),
      ),
    );
  }
}

/// The smallest a sticker cell is allowed to be.
const double _cell = 80;

class _StickerGrid extends StatelessWidget {
  const _StickerGrid({
    super.key,
    required this.heading,
    required this.stickers,
    required this.onPick,
  });

  final String heading;
  final List<Sticker> stickers;
  final ValueChanged<Sticker> onPick;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.lg,
              WeftSpace.xs,
              WeftSpace.lg,
              WeftSpace.xs,
            ),
            sliver: SliverToBoxAdapter(
              child: Semantics(
                header: true,
                child: Text(
                  heading,
                  style: context.text.labelMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.md,
              0,
              WeftSpace.md,
              WeftSpace.lg,
            ),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: math.max(
                  1,
                  (constraints.maxWidth - 2 * WeftSpace.md) ~/ _cell,
                ),
              ),
              itemCount: stickers.length,
              itemBuilder: (context, i) {
                final sticker = stickers[i];
                return Semantics(
                  button: true,
                  label: sticker.label,
                  excludeSemantics: true,
                  onTap: () => onPick(sticker),
                  child: Tooltip(
                    message: sticker.label,
                    child: InkWell(
                      onTap: () => onPick(sticker),
                      borderRadius: WeftRadius.allSm,
                      child: Padding(
                        padding: const EdgeInsets.all(WeftSpace.xs),
                        child: StickerImage(sticker.url, size: _cell),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
