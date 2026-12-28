/// Several photos sent together, drawn as one bubble with a grid in it.
///
/// A batch of thirteen pictures used to be thirteen full-size bubbles, which
/// pushed everything said around them off the screen. Every phone messenger
/// folds such a batch into one album — two by two, with a "+9" over the last
/// tile — and that is the shape a reader expects when they scroll past one.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/media_recovery.dart';
import '../../app/providers.dart';
import '../../services/attachments/attachment_byte_cache.dart';
import 'attachment_bubble.dart';
import 'missing_media.dart';

/// How many photos in a row it takes to make an album.
///
/// Four, as WhatsApp does: it is the smallest batch that fills the grid, and
/// two or three pictures read perfectly well as bubbles of their own.
const int kGalleryMinimum = 4;

/// The longest pause between two photos of one batch.
///
/// Generous because the photos are separate events: a slow upload, or a bridge
/// relaying one picture at a time, spaces them out by seconds, not minutes.
const Duration kGalleryGap = Duration(minutes: 2);

/// One album: the photos it holds and where it sits in the list.
class GalleryRun {
  const GalleryRun({required this.items, required this.oldestIndex});

  /// The photos in reading order, oldest first — the order they were sent in.
  final List<WeftMessage> items;

  /// Index of [items.first] in the newest-first list the run came from.
  final int oldestIndex;
}

/// Where the albums are in a newest-first timeline.
class GalleryLayout {
  const GalleryLayout({required this.runs, required this.hidden});

  /// Keyed by the index of each album's *newest* photo, which is the row that
  /// draws it: the read marker and the ticks belong to the latest message.
  final Map<int, GalleryRun> runs;

  /// The rows whose photo is drawn by an album further down.
  final Set<int> hidden;

  static const GalleryLayout none = GalleryLayout(runs: {}, hidden: {});
}

/// Whether [message] can sit in an album at all.
///
/// Only a plain photo. A caption, a reply, a reaction or a thread is something
/// said about *that* picture, and folded into a grid it would either vanish or
/// appear to be about the whole batch. A photo that failed to send stands
/// alone too: the album shows one set of ticks, its newest photo's, and the
/// failure mark is the one thing about the batch that must not be hidden.
bool galleryEligible(WeftMessage message) =>
    message.kind == MessageKind.image &&
    rendersAsAttachment(message) &&
    !message.redacted &&
    message.deliveryState != DeliveryState.failed &&
    message.replyToEventId == null &&
    message.threadRootId == null &&
    message.reactions.isEmpty &&
    attachmentCaption(message) == null;

/// Finds the batches of photos in [newestFirst] that make an album.
///
/// A batch is [kGalleryMinimum] or more [galleryEligible] photos in a row, from
/// one sender on one network and in one room, on the same day and never more
/// than [kGalleryGap] apart. [standsAlone] keeps out anything the caller knows
/// more about — a photo with a thread hanging off it, say.
GalleryLayout galleryLayout(
  List<WeftMessage> newestFirst, {
  bool Function(WeftMessage message)? standsAlone,
}) {
  bool fits(WeftMessage m) =>
      galleryEligible(m) && !(standsAlone?.call(m) ?? false);

  final runs = <int, GalleryRun>{};
  final hidden = <int>{};
  var start = 0;
  while (start < newestFirst.length) {
    if (!fits(newestFirst[start])) {
      start++;
      continue;
    }
    var end = start;
    while (end + 1 < newestFirst.length &&
        fits(newestFirst[end + 1]) &&
        _sameBatch(newestFirst[end + 1], newestFirst[end])) {
      end++;
    }
    if (end - start + 1 >= kGalleryMinimum) {
      runs[start] = GalleryRun(
        items: newestFirst.sublist(start, end + 1).reversed.toList(),
        oldestIndex: end,
      );
      hidden.addAll([for (var i = start + 1; i <= end; i++) i]);
    }
    start = end + 1;
  }
  return runs.isEmpty
      ? GalleryLayout.none
      : GalleryLayout(runs: runs, hidden: hidden);
}

bool _sameBatch(WeftMessage older, WeftMessage newer) {
  final a = older.timestamp.toLocal();
  final b = newer.timestamp.toLocal();
  return older.senderId == newer.senderId &&
      older.isOwn == newer.isOwn &&
      older.network == newer.network &&
      older.roomId == newer.roomId &&
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day &&
      newer.timestamp.difference(older.timestamp).abs() <= kGalleryGap;
}

/// The album itself: up to four square tiles, the last one carrying "+N" when
/// there are more photos than tiles.
///
/// Each tile is its own control. Tapping one opens that photo in the viewer,
/// which already pages through every picture in the conversation — so the
/// photos behind "+N" are a swipe away rather than hidden.
class MediaGallery extends StatelessWidget {
  const MediaGallery({
    super.key,
    required this.items,
    this.onOpen,
    this.onActions,
    this.onActionsAt,
  });

  /// Oldest first, as [GalleryRun.items] gives them.
  final List<WeftMessage> items;

  final ValueChanged<WeftMessage>? onOpen;

  /// Long-press on a tile: the actions for that one photo, so a single picture
  /// can still be deleted, forwarded or replied to.
  final ValueChanged<WeftMessage>? onActions;

  /// Right-click on a tile, at the pointer: the same actions as a menu. Without
  /// it the click falls through to the bubble, whose menu is the newest
  /// photo's, whichever tile was under the pointer.
  final void Function(WeftMessage message, Offset globalPosition)? onActionsAt;

  /// Square tiles, wider together than a lone photo's 220 so the grid does not
  /// shrink each picture to a thumbnail.
  static const double tileSize = 124;
  static const double gap = 3;

  /// The corners of tile [i] of [count]: the album's own on its outside, the
  /// others where two tiles meet.
  static BorderRadiusGeometry _corners(BuildContext context, int i, int count) {
    final outer = context.design.message.picture;
    final inner = context.design.message.pictureInner;
    final rows = (count / 2).ceil();
    final top = i < 2;
    final bottom = i ~/ 2 == rows - 1;
    final start = i.isEven;
    // The last tile of an odd album has nothing beside it.
    final end = i.isOdd || i == count - 1;
    return BorderRadiusDirectional.only(
      topStart: top && start ? outer : inner,
      topEnd: top && end ? outer : inner,
      bottomStart: bottom && start ? outer : inner,
      bottomEnd: bottom && end ? outer : inner,
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = items.take(4).toList();
    final more = items.length - shown.length;
    // Scaled down rather than clipped on a screen too narrow for two full
    // tiles beside an avatar; at its natural size everywhere else.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: tileSize * 2 + gap,
        child: Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < shown.length; i++)
              MediaTile(
                key: ValueKey(mediaHeroTag(shown[i])),
                message: shown[i],
                corners: _corners(context, i, shown.length),
                label: context.l10n.chatGalleryItem(i + 1, items.length),
                more: i == shown.length - 1 ? more : 0,
                onOpen: onOpen == null ? null : () => onOpen!(shown[i]),
                onActions: onActions == null
                    ? null
                    : () => onActions!(shown[i]),
                onActionsAt: onActionsAt == null
                    ? null
                    : (position) => onActionsAt!(shown[i], position),
              ),
          ],
        ),
      ),
    );
  }
}

/// One square thumbnail of a photo or a video poster.
///
/// The album's tile, and the chat info screen's too: both are "a small square
/// of this picture that opens it", and two of them would load, cache and hero
/// the bytes two slightly different ways.
class MediaTile extends ConsumerStatefulWidget {
  const MediaTile({
    super.key,
    required this.message,
    required this.label,
    this.size = MediaGallery.tileSize,
    this.more = 0,
    this.corners = WeftRadius.allSm,
    this.onOpen,
    this.onActions,
    this.onActionsAt,
  });

  final WeftMessage message;
  final BorderRadiusGeometry corners;

  /// What a screen reader says this tile is — "Photo 2 of 13", "Video". The
  /// count and the loading state are added to it here.
  final String label;

  final double size;

  /// Photos past the fourth, counted on an album's last tile. Zero everywhere
  /// else.
  final int more;

  final VoidCallback? onOpen;
  final VoidCallback? onActions;

  /// Right-click, with where it landed so the menu opens there.
  final ValueChanged<Offset>? onActionsAt;

  @override
  ConsumerState<MediaTile> createState() => _MediaTileState();
}

/// Loads the same way a lone photo does, through the same cache, so a picture
/// already seen in the viewer or in an earlier layout costs nothing here.
class _MediaTileState extends ConsumerState<MediaTile> {
  Uint8List? _bytes;
  bool _failed = false;

  String get _cacheKey =>
      AttachmentByteCache.keyFor(widget.message.roomId, widget.message.eventId);

  @override
  void initState() {
    super.initState();
    final cached = ref.read(attachmentByteCacheProvider).get(_cacheKey);
    if (cached != null) {
      _bytes = cached;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    final bytes = await ref
        .read(chatRepositoryProvider)
        .attachmentBytes(widget.message.roomId, widget.message.eventId);
    if (bytes != null) {
      ref.read(attachmentByteCacheProvider).put(_cacheKey, bytes);
    }
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _failed = bytes == null;
    });
    if (bytes == null &&
        (widget.message.kind != MessageKind.video ||
            previewDownloadsVideo(widget.message))) {
      unawaited(ref.read(mediaRecoveryProvider.notifier).check(widget.message));
    }
  }

  /// The file is back: load it like any other.
  void _loadRecovered() {
    if (_bytes != null) return;
    setState(() => _failed = false);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final size = widget.size;
    final isVideo = widget.message.kind == MessageKind.video;
    // A video with no poster still plays: the poster is the sender's client's
    // courtesy, not the video. A photo with no bytes has nothing to open.
    final recoveryOf = mediaRecoveryProvider.select(
      (phases) => phases[MediaRecovery.keyOf(widget.message)],
    );
    ref.listen(recoveryOf, (_, phase) {
      if (phase == MediaRecoveryPhase.ready) _loadRecovered();
    });
    final missing = _failed ? ref.watch(recoveryOf) : null;
    final route = watchMessengerRoute(ref, widget.message, missing);
    final openable = _bytes != null || (isVideo && _failed && missing == null);
    final tile = WeftFocusable(
      image: true,
      button:
          (openable && widget.onOpen != null) || (missing?.canLoad ?? false),
      onTap: openable
          ? widget.onOpen
          : missing != null && missing.canLoad
          ? () => unawaited(
              ref.read(mediaRecoveryProvider.notifier).load(widget.message),
            )
          : null,
      onLongPress: widget.onActions,
      customSemanticsActions: route == null
          ? null
          : {
              CustomSemanticsAction(
                label: l10n.attachmentOpenIn(route.network.label),
              ): () =>
                  unawaited(openInMessenger(context, ref, route)),
            },
      label: semanticsSentence([
        widget.label,
        if (widget.more > 0) l10n.chatGalleryMore(widget.more),
        if (missing != null) ...[
          missingMediaText(
            l10n,
            missing,
            widget.message.network,
            retryAt: ref
                .read(mediaRecoveryProvider.notifier)
                .retryAtOf(widget.message),
          ),
          missingMediaAction(l10n, missing, widget.message.network),
          if (route != null)
            messengerReachNote(l10n, route, widget.message.timestamp),
        ] else if (_failed && !isVideo)
          l10n.attachmentCouldNotLoad
        else if (!_failed && _bytes == null)
          l10n.attachmentLoading,
      ]),
      borderRadius: widget.corners,
      child: ClipRRect(
        borderRadius: widget.corners,
        child: SizedBox.square(
          dimension: size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              switch ((_bytes, _failed)) {
                // The same hero tag a lone photo uses, so the viewer flies
                // this tile open exactly as it would the full bubble.
                (final Uint8List bytes, _) => Hero(
                  tag: mediaHeroTag(widget.message),
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                        .round(),
                    errorBuilder: (_, _, _) => _placeholder(broken: true),
                  ),
                ),
                (_, true) when missing != null => ColoredBox(
                  color: context.colors.surfaceContainerHighest,
                  child: Center(
                    child: MissingMediaView(
                      phase: missing,
                      retryAt: ref
                          .read(mediaRecoveryProvider.notifier)
                          .retryAtOf(widget.message),
                      network: widget.message.network,
                      compact: size < 180,
                      route: route,
                      sentAt: widget.message.timestamp,
                      onOpen: route == null
                          ? null
                          : () =>
                                unawaited(openInMessenger(context, ref, route)),
                    ),
                  ),
                ),
                (_, true) => _placeholder(broken: !isVideo),
                _ => _placeholder(broken: false, loading: true),
              },
              // Not while the spinner is up: two marks dead centre on one
              // tile read as neither.
              if (isVideo && missing == null && (_bytes != null || _failed))
                Center(child: PlayBadge(size: (size * 0.36).clamp(24, 48))),
              if (widget.more > 0)
                IgnorePointer(
                  child: ColoredBox(
                    color: context.colors.scrim.withValues(alpha: 0.45),
                    child: Center(
                      // A count, not a sentence: the spoken version above
                      // says it in words.
                      child: ExcludeSemantics(
                        // Left-to-right whatever the UI, or Arabic reads
                        // "9+": a count has no letter to take a direction from.
                        // l10n-ignore: a count, the same in every language this app ships; its screen-reader label is translated.
                        child: Text(
                          '+${widget.more}',
                          textDirection: TextDirection.ltr,
                          style: context.text.headlineMedium?.copyWith(
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final onActionsAt = widget.onActionsAt;
    if (onActionsAt == null) return tile;
    // Silent to a screen reader, as the bubble's own right-click is: the
    // long-press above already names these actions, and only a pointer can
    // raise the menu.
    return GestureDetector(
      excludeFromSemantics: true,
      onSecondaryTapUp: (details) => onActionsAt(details.globalPosition),
      child: tile,
    );
  }

  /// [broken] false and [loading] false is a video with no poster, which is
  /// ordinary rather than a failure — the play badge over it says the rest.
  Widget _placeholder({required bool broken, bool loading = false}) =>
      ColoredBox(
        color: context.colors.surfaceContainerHighest,
        child: Center(
          child: broken
              ? Icon(
                  Icons.broken_image_outlined,
                  color: context.colors.onSurfaceVariant,
                )
              : loading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
        ),
      );
}
