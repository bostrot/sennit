/// The contents of a bubble that carries a file.
///
/// Split out of `chat_view.dart` because "what a photo looks like" and "what a
/// PDF looks like" are different enough to be worth naming, and because the
/// upload bubble has to render the *same* shapes before there is an event to
/// fetch bytes for. Every colour, radius and gap here comes from `weft_design`:
/// a bubble that invents its own padding stops matching the ones above it the
/// first time the scale changes.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'package:weft_richtext/weft_richtext.dart';

import '../../app/a11y.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/media_recovery.dart';
import '../../app/providers.dart';
import '../../app/text_size.dart';
import '../../services/messenger_link/messenger_opener.dart';
import '../../services/attachments/attachment_byte_cache.dart';
import '../../services/attachments/local_media_storage.dart';
import '../../services/attachments/media_exporter.dart';
import '../../services/attachments/media_store.dart';
import '../../services/attachments/video_preview.dart';
import '../../services/attachments/video_surface.dart';
import '../../services/audio/voice_player.dart';
import '../../services/models/model_transport.dart';
import 'media_save_failure.dart';
import 'missing_media.dart';
import 'rich_text_view.dart';
import 'voice_playback_problem.dart';

/// The hero tag joining a bubble's thumbnail to its full-screen self.
///
/// Published here, where the flight starts, so the viewer has one place to read
/// it from and the two cannot drift into two different strings — a hero whose
/// ends disagree does not fail, it simply stops animating, which is the kind of
/// bug nobody files.
///
/// Keyed by room *and* event: a merged conversation draws messages from several
/// rooms at once, and two servers issuing the same event id — unlikely, but
/// nothing forbids it — would make Flutter throw on a duplicate tag.
String mediaHeroTag(WeftMessage message) =>
    'attachment:${message.roomId}/${message.eventId}';

/// Kinds that render as an attachment rather than as their `body` text.
///
/// [MessageKind.voice] is deliberately absent: a voice note has its own bubble
/// with a waveform, and it is a recording rather than a file the user chose.
const Set<MessageKind> kAttachmentKinds = {
  MessageKind.image,
  MessageKind.video,
  MessageKind.sticker,
  MessageKind.audio,
  MessageKind.file,
};

/// Whether [message] should draw an [AttachmentBubble].
///
/// The `attachmentUrl` check is what separates a real `m.file` event from a
/// text message that merely mentions one — `mapEvent` only sets it when the
/// event actually carries a `url` or a `file` block.
bool rendersAsAttachment(WeftMessage message) =>
    message.attachmentUrl != null && kAttachmentKinds.contains(message.kind);

/// The user's caption for an attachment, or null when there is nothing worth
/// showing under it.
///
/// Bridges label a forwarded picture "Forwarded", and a client that predates
/// MSC2530 captions puts the *filename* in `body` — so the naive reading shows
/// `IMG_4021.jpg` under a photo of a dog. Both are noise rather than captions.
/// Lifted out of the old inline heuristic so the file bubble, which shows the
/// name deliberately, does not have to re-derive the same rule backwards.
///
/// A sender who wrote [WeftMessage.attachmentName] said which key is which, and
/// is believed without further argument. Running the heuristic over a body that
/// has already been declared a caption can only lose: a one-word caption naming
/// a file — "screenshot.png", typed by a person, under a screenshot — would be
/// thrown away for looking like the thing the sender explicitly said it is not.
String? attachmentCaption(WeftMessage message) {
  final caption = message.body.trim();
  if (caption.isEmpty) return null;
  if (message.attachmentName != null) return caption;
  if (caption.toLowerCase() == 'forwarded') return null;
  // A body that is exactly the filename is a filename, not a caption. The same
  // rule the save path uses to decide whether that body is worth writing the
  // file under, so the two cannot disagree about what is a name.
  if (looksLikeFilename(caption)) return null;
  return caption;
}

/// What to call the file in a bubble that shows a name: a PDF, an archive, an
/// audio file, a contact card.
///
/// [WeftMessage.attachmentName] when the sender separated the two keys, and
/// [WeftMessage.body] otherwise — which is the same fallback every client that
/// predates MSC2530 makes, and correct there because without a caption `body`
/// *is* the name. Empty when there is neither, which the callers word for
/// themselves rather than being handed an invented placeholder to render.
String attachmentFilename(WeftMessage message) =>
    message.attachmentName ?? message.body;

/// Playback length as `m:ss`, or null when the sender never announced one.
String? formatMediaDuration(int? milliseconds) {
  if (milliseconds == null || milliseconds <= 0) return null;
  final total = Duration(milliseconds: milliseconds);
  final minutes = total.inMinutes;
  final seconds = total.inSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// The body of a bubble carrying an attachment.
///
/// Dispatches on [WeftMessage.kind] rather than on the mime type: the mapping
/// from `m.image`/`m.video`/`m.audio`/`m.file` to a kind already happened in
/// `weft_matrix`, and re-deciding it here is how the two drift apart.
class AttachmentBubble extends StatelessWidget {
  const AttachmentBubble({
    super.key,
    required this.message,
    required this.own,
    this.onOpen,
    this.transcribing = false,
    this.onTranscribe,
    this.transcriptionError,
    this.transcriptionNeedsSetup = false,
    this.onRetranscribe,
    this.accent,
    this.onTapLink,
    this.onTapMention,
  });

  final WeftMessage message;

  /// Own messages sit on a different bubble colour, so everything drawn on top
  /// of them needs the matching foreground.
  final bool own;

  /// Opens the full-screen viewer. Null until it exists, which is why the
  /// bubble is tappable only when there is somewhere to go.
  final VoidCallback? onOpen;

  final bool transcribing;
  final VoidCallback? onTranscribe;

  /// Why the last transcription of this message failed, shown with a
  /// retry; null when it did not.
  final String? transcriptionError;

  /// Whether it failed because nothing is set up to transcribe: the line
  /// says so and [onTranscribe] sets it up instead of retrying.
  final bool transcriptionNeedsSetup;
  final VoidCallback? onRetranscribe;

  /// Link and mention colour for a caption, matching the text bubble's. Null
  /// falls back to the bubble's own foreground, which is what an own bubble
  /// uses anyway.
  final Color? accent;

  /// The same handlers the text bubble passes to [RichTextView]. A caption is
  /// message text that happens to sit under a picture: a link in one has to open
  /// the same way a link in the other does, and a mention of the reader has to
  /// resolve to the same person.
  final void Function(String url, String label)? onTapLink;
  final void Function(RichMention mention)? onTapMention;

  @override
  Widget build(BuildContext context) {
    return switch (message.kind) {
      MessageKind.image ||
      MessageKind.video ||
      MessageKind.sticker => MediaAttachment(
        message: message,
        own: own,
        onOpen: onOpen,
        accent: accent,
        onTapLink: onTapLink,
        onTapMention: onTapMention,
      ),
      MessageKind.audio => _AudioAttachment(
        message: message,
        own: own,
        transcribing: transcribing,
        onTranscribe: onTranscribe,
        transcriptionError: transcriptionError,
        transcriptionNeedsSetup: transcriptionNeedsSetup,
        onRetranscribe: onRetranscribe,
        accent: accent,
        onTapLink: onTapLink,
        onTapMention: onTapMention,
      ),
      _ when _isContactCard(message) => _ContactAttachment(
        message: message,
        own: own,
        onOpen: onOpen,
      ),
      _ => _FileAttachment(
        message: message,
        own: own,
        onOpen: onOpen,
        accent: accent,
        onTapLink: onTapLink,
        onTapMention: onTapMention,
      ),
    };
  }

  /// A vCard riding as a file — how every bridge relays "shared a contact".
  ///
  /// Reads the *name*, not the body: a captioned vCard puts the sender's words
  /// in `body`, and a caption that happened to end in ".vcf" would otherwise
  /// decide the bubble's whole shape.
  static bool _isContactCard(WeftMessage message) {
    final name = attachmentFilename(message).toLowerCase();
    return name.endsWith('.vcf') || name.endsWith('.vcard');
  }
}

/// A shared contact: WhatsApp and friends send these as .vcf files, and a
/// bubble reading "IMG_0001.vcf · 1.2 KB" buried what it was. Opening hands
/// the card to the OS, whose contacts app owns the import.
class _ContactAttachment extends StatelessWidget {
  const _ContactAttachment({
    required this.message,
    required this.own,
    this.onOpen,
  });

  final WeftMessage message;
  final bool own;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    // "Anna Maven.vcf" → "Anna Maven".
    final name = attachmentFilename(
      message,
    ).replaceFirst(RegExp(r'\.(vcf|vcard)$', caseSensitive: false), '');

    return WeftFocusable(
      button: onOpen != null,
      onTap: onOpen,
      label: semanticsSentence([
        context.l10n.attachmentContactCard,
        name,
        if (onOpen != null) context.l10n.attachmentContactOpensToSave,
      ]),
      borderRadius: WeftRadius.allSm,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: onBubble.withValues(alpha: 0.15),
            child: Icon(Icons.person_rounded, color: onBubble),
          ),
          const SizedBox(width: WeftSpace.sm),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name.isEmpty
                    ? context.l10n.attachmentContactFallbackName
                    : name,
                style: context.text.bodyMedium?.copyWith(
                  color: onBubble,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                context.l10n.attachmentContactSubtitle,
                style: context.text.labelSmall?.copyWith(
                  color: palette.mutedOnBubble(own),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// An image, video poster or sticker, loaded through the repository so an
/// encrypted attachment is decrypted locally before display.
///
/// Without this an image message rendered as its `body` — often just the
/// filename, or "Forwarded" for a forwarded picture — which looked like the
/// picture had been lost.
class MediaAttachment extends ConsumerStatefulWidget {
  const MediaAttachment({
    super.key,
    required this.message,
    this.own = true,
    this.onOpen,
    this.accent,
    this.onTapLink,
    this.onTapMention,
  });

  final WeftMessage message;

  /// Which bubble fill the caption is read against. Defaults to the own bubble
  /// because the pre-send preview — the one caller that has no message yet — is
  /// always drawing the user's own photo.
  final bool own;

  final VoidCallback? onOpen;
  final Color? accent;
  final void Function(String url, String label)? onTapLink;
  final void Function(RichMention mention)? onTapMention;

  @override
  ConsumerState<MediaAttachment> createState() => _MediaAttachmentState();
}

class _MediaAttachmentState extends ConsumerState<MediaAttachment> {
  Uint8List? _bytes;
  bool _failed = false;

  /// The video itself, once staged — what a GIF loops from.
  File? _video;

  /// A poster frame or a GIF's file is still on its way, so an empty box is
  /// "loading" rather than "nothing to show".
  bool _videoPending = false;

  /// Automatic download is off and nothing has been fetched yet: the box
  /// waits for a tap instead of a download.
  bool _onDemand = false;

  /// The reader tapped a held-still GIF or animated sticker to see it move.
  bool _playing = false;

  /// The reader paused this moving GIF or animated sticker. Wins over
  /// autoplay; a tap on it, or its play badge, sets it going again.
  bool _paused = false;

  String get _cacheKey =>
      AttachmentByteCache.keyFor(widget.message.roomId, widget.message.eventId);

  @override
  void initState() {
    super.initState();
    // Synchronous cache hit first: a row scrolling back into view must get its
    // pixels in the same frame it is built, or the timeline reflows under the
    // reader's thumb — which is what "scrolling back down keeps jumping" was.
    final cached = ref.read(attachmentByteCacheProvider).get(_cacheKey);
    if (cached != null) {
      _bytes = cached;
      // The poster is cached; the loop is not. A GIF scrolled back into view
      // still needs its file to move.
      if (widget.message.loopsInline && previewDownloadsVideo(widget.message)) {
        _videoPending = true;
        _loadWhenSettled(() async {
          if (_moves) return _loadVideo();
          setState(() => _videoPending = false);
        });
      }
    } else if (widget.message.kind != MessageKind.sticker &&
        !ref.read(mediaAutoDownloadProvider)) {
      // A sticker is a few kilobytes and meaningless as a grey box; everything
      // else waits to be asked for.
      _onDemand = true;
    } else {
      _loadWhenSettled(_load);
    }
  }

  void _loadOnDemand() {
    setState(() => _onDemand = false);
    unawaited(_load());
  }

  /// Starts the download once the list has stopped flinging past this row.
  ///
  /// A fling through history builds every row it crosses for a frame or two,
  /// and each one used to start fetching — and, in an encrypted room,
  /// decrypting — its full original on the spot, for a picture that was
  /// gone before it arrived. The same rule `Image` applies to its own
  /// decoding: while the scrollable says loading should wait, wait a frame
  /// and ask again.
  void _loadWhenSettled(Future<void> Function() load) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (Scrollable.recommendDeferredLoadingForContext(context)) {
        SchedulerBinding.instance.scheduleFrame();
        _loadWhenSettled(load);
        return;
      }
      unawaited(load());
    });
  }

  /// Whether this picture may move: autoplay is on and the system asks for
  /// no reduced motion, or the reader tapped it. A loop that may not move is
  /// not downloaded either — holding a GIF still is also a data saver.
  bool get _moves => !_paused && (_playing || WeftAutoplay.of(context));

  /// What [isAnimatedImageBytes] said about the bytes last asked about.
  /// A GIF is scanned once, not on every rebuild of the row.
  (Uint8List, bool)? _sniffed;

  bool _animatedBytes(Uint8List? bytes) {
    if (bytes == null) return false;
    final sniffed = _sniffed;
    if (sniffed != null && identical(sniffed.$1, bytes)) return sniffed.$2;
    final animated = isAnimatedImageBytes(bytes);
    _sniffed = (bytes, animated);
    return animated;
  }

  /// Plays a held-still GIF in place; its loop is fetched now if it was not.
  void _play() {
    setState(() {
      _playing = true;
      _paused = false;
    });
    final message = widget.message;
    if (message.loopsInline && _video == null && !_videoPending) {
      setState(() => _videoPending = true);
      unawaited(_loadVideo());
    }
  }

  /// Holds a moving GIF or animated sticker on the frame it shows now.
  void _pause() => setState(() {
    _paused = true;
    _playing = false;
  });

  Future<void> _load() async {
    final message = widget.message;
    final bytes = await ref
        .read(chatRepositoryProvider)
        .attachmentBytes(
          message.roomId,
          message.eventId,
          // A GIF's thumbnail is one still frame of it; the bubble wants the
          // GIF. `Image` itself holds the animation still under reduce motion.
          thumbnail: !previewUsesOriginal(message),
        );
    if (bytes != null) {
      ref.read(attachmentByteCacheProvider).put(_cacheKey, bytes);
    }
    if (!mounted) return;
    // Bridged videos carry no thumbnail at all — the mautrix bridges relay the
    // film, its size and its shape and nothing else — so the poster has to
    // come out of the film. A GIF wants its file even with a poster in hand,
    // because the file is what loops.
    final wantsVideo =
        previewDownloadsVideo(message) &&
        (bytes == null || (message.loopsInline && _moves));
    setState(() {
      _bytes = bytes;
      _failed = bytes == null;
      _videoPending = wantsVideo;
    });
    if (wantsVideo) {
      await _loadVideo();
    } else if (bytes == null && _shouldHaveBytes) {
      _checkMissing();
    }
  }

  /// Whether nothing to show means that something is wrong. A video too large
  /// to fetch for its poster and a sticker that is a film are left out of the
  /// timeline on purpose.
  bool get _shouldHaveBytes => switch (widget.message.kind) {
    MessageKind.video => previewDownloadsVideo(widget.message),
    MessageKind.sticker =>
      widget.message.mediaMimeType?.startsWith('image/') ?? true,
    _ => true,
  };

  void _checkMissing() =>
      unawaited(ref.read(mediaRecoveryProvider.notifier).check(widget.message));

  /// The file is back: load it like any other.
  void _loadRecovered() {
    if (_bytes != null) return;
    setState(() => _failed = false);
    unawaited(_load());
  }

  Future<void> _loadVideo() async {
    final preview = await ref.read(videoPreviewLoaderProvider)(
      widget.message,
      ref.read(chatRepositoryProvider),
    );
    final poster = preview?.poster;
    if (poster != null && _bytes == null) {
      ref.read(attachmentByteCacheProvider).put(_cacheKey, poster);
    }
    if (!mounted) return;
    setState(() {
      _videoPending = false;
      _video = preview?.file;
      if (poster != null && _bytes == null) {
        _bytes = poster;
        _failed = false;
      }
    });
    if (preview == null && _bytes == null) _checkMissing();
  }

  @override
  Widget build(BuildContext context) {
    final caption = attachmentCaption(widget.message);
    final isVideo = widget.message.kind == MessageKind.video;
    final isSticker = widget.message.kind == MessageKind.sticker;
    final recoveryOf = mediaRecoveryProvider.select(
      (phases) => phases[MediaRecovery.keyOf(widget.message)],
    );
    ref.listen(recoveryOf, (_, phase) {
      if (phase == MediaRecoveryPhase.ready) _loadRecovered();
    });
    // Why there is nothing to show, once the server said it has no such file.
    final missing = _failed && !_videoPending && _bytes == null
        ? ref.watch(recoveryOf)
        : null;
    final route = watchMessengerRoute(ref, widget.message, missing);
    final video = _video;
    final loops = video != null && widget.message.loopsInline && _moves;
    // A GIF or animated sticker held on its first frame: a play badge over it,
    // and a tap that starts it here rather than opening the viewer.
    final bytes = _bytes;
    final heldStill =
        !_onDemand &&
        !_moves &&
        (widget.message.loopsInline ||
            ((widget.message.isAnimatedImage || isSticker) &&
                _animatedBytes(bytes)));
    // A GIF or animated sticker that is moving right now gets a pause control.
    // A looping video counts once its loop is on screen; until then there is
    // nothing moving to pause.
    final pausable =
        !_onDemand &&
        _moves &&
        (widget.message.loopsInline
            ? loops
            : (widget.message.isAnimatedImage || isSticker) &&
                  _animatedBytes(bytes));
    // A video opens whether or not it has a poster: the poster is the sending
    // client's courtesy, not the video. Bridged videos never have one, and
    // gating the tap on it left every WhatsApp video in the timeline unplayable.
    // A photo with no bytes has nothing to open.
    final openable =
        !_onDemand &&
        missing == null &&
        widget.onOpen != null &&
        (_bytes != null || isVideo);

    // One node for the whole picture: what it is, what the sender wrote under
    // it, and whether there is anything there yet. A photo previously announced
    // *nothing at all* — an `Image.memory` under a bare `GestureDetector` has
    // no semantics of its own — and the caption was a second, unattached node.
    final pauseLabel = isSticker
        ? context.l10n.attachmentPauseSticker
        : context.l10n.attachmentPauseGif;
    return WeftFocusable(
      image: true,
      button:
          openable ||
          _onDemand ||
          (missing?.canLoad ?? (missing == null && heldStill)),
      onTap: _onDemand
          ? _loadOnDemand
          : missing != null
          ? (missing.canLoad
                ? () => unawaited(
                    ref
                        .read(mediaRecoveryProvider.notifier)
                        .load(widget.message),
                  )
                : null)
          : heldStill
          ? _play
          : (openable ? widget.onOpen : null),
      label: semanticsSentence([
        context.l10n.messageKind(widget.message.kind),
        caption,
        if (_onDemand)
          context.l10n.attachmentTapToLoad
        else if (missing != null) ...[
          missingMediaText(
            context.l10n,
            missing,
            widget.message.network,
            retryAt: ref
                .read(mediaRecoveryProvider.notifier)
                .retryAtOf(widget.message),
          ),
          missingMediaAction(context.l10n, missing, widget.message.network),
          if (route != null)
            messengerReachNote(context.l10n, route, widget.message.timestamp),
        ] else if (heldStill)
          context.l10n.attachmentTapToPlay
        else if (_failed && !_videoPending)
          context.l10n.attachmentCouldNotLoad
        else if (_bytes == null)
          context.l10n.attachmentLoading,
      ]),
      // The pause and "Open in…" buttons below are inside this node's excluded
      // subtree, so a screen reader gets them here, as actions on the picture
      // itself.
      customSemanticsActions: pausable
          ? {CustomSemanticsAction(label: pauseLabel): _pause}
          : route != null
          ? {
              CustomSemanticsAction(
                label: context.l10n.attachmentOpenIn(route.network.label),
              ): () =>
                  unawaited(openInMessenger(context, ref, route)),
            }
          : null,
      borderRadius: WeftRadius.allSm,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.all(context.design.message.picture),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320, minWidth: 140),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // The flight the viewer lands: the same decoded bytes on both
                  // ends, so the picture the user tapped is visibly the picture
                  // that fills the screen. Only wrapped once there *are* bytes —
                  // a hero whose source is a grey placeholder animates a grey
                  // box into a photo, which reads as a glitch.
                  //
                  // No tap of its own any more: the focusable above owns it, and
                  // a second recogniser on the same pixels was only ever a
                  // duplicate of the one the keyboard also has to be able to
                  // reach.
                  switch ((_bytes, _failed && !_videoPending)) {
                    (final Uint8List bytes, _) => Hero(
                      tag: mediaHeroTag(widget.message),
                      // Exactly the placeholder's box, so the swap from grey to
                      // pixels changes *nothing* about layout. Any difference
                      // here reflows every row below it — in a reversed list,
                      // that is a shove against the direction the reader is
                      // scrolling. `cacheWidth` bounds the decode to what the
                      // box can show; a 12-megapixel original decoded in full
                      // on the UI thread was most of the remaining jank.
                      child: SizedBox(
                        width: _boxWidth,
                        height: _boxHeight,
                        child: _loopOver(
                          loops ? video : null,
                          WeftMotionGate(
                            playing: _playing,
                            paused: _paused,
                            child: Image.memory(
                              bytes,
                              // A photo fills its box; a sticker is a
                              // transparent cutout and has to fit inside one.
                              // Cropping a photo to the bubble's shape is the
                              // intended look, but doing it to a sticker
                              // slices the parrot's head off whenever the
                              // bridge sent no dimensions and the box fell
                              // back to a landscape default.
                              fit: isSticker ? BoxFit.contain : BoxFit.cover,
                              cacheWidth:
                                  (_boxWidth *
                                          MediaQuery.devicePixelRatioOf(
                                            context,
                                          ))
                                      .round(),
                              errorBuilder: (_, _, _) =>
                                  _placeholder(context, broken: true),
                            ),
                          ),
                        ),
                      ),
                    ),
                    (_, final broken) => _loopOver(
                      loops ? video : null,
                      _placeholder(
                        context,
                        broken: broken,
                        missing: missing,
                        route: route,
                      ),
                    ),
                  },
                  // Over the picture rather than under it: a poster with a
                  // caption line reading "Video" is indistinguishable from a
                  // still at a glance, which is the one thing the badge exists to
                  // prevent. A GIF that is already moving needs no badge to say
                  // so, and every bridge flags it `hide_controls` besides.
                  if (missing == null &&
                      ((isVideo && !loops && !_onDemand) || heldStill))
                    const PlayBadge(),
                  // Its own button, so a tap on it pauses while a tap anywhere
                  // else on the picture still opens the viewer, and Tab can
                  // land on it.
                  if (pausable)
                    PositionedDirectional(
                      top: 0,
                      end: 0,
                      child: _PauseControl(
                        label: pauseLabel,
                        onPressed: _pause,
                      ),
                    ),
                ],
              ),
            ),
          ),
          AttachmentCaption(
            message: widget.message,
            own: widget.own,
            accent: widget.accent,
            onTapLink: widget.onTapLink,
            onTapMention: widget.onTapMention,
          ),
        ],
      ),
    );
  }

  /// [still] with the GIF looping over it once [video] is there to play.
  Widget _loopOver(File? video, Widget still) {
    if (video == null) return still;
    return SizedBox(
      width: _boxWidth,
      height: _boxHeight,
      child: ref.watch(inlineVideoProvider)(context, video, still),
    );
  }

  /// One box for both states. The placeholder reserves it and the loaded
  /// image fills it, so the timeline's geometry is settled the moment the row
  /// is built and never changes again.
  static const double _boxWidth = 220;

  double get _boxHeight {
    final ratio = widget.message.mediaAspectRatio;
    return ratio == null ? 140.0 : (_boxWidth / ratio).clamp(90.0, 320.0);
  }

  /// Reserves the attachment's own shape while the bytes are still coming.
  ///
  /// [WeftMessage.mediaAspectRatio] is used when the sender announced one, so an
  /// encrypted photo does not lay out as a squat grey box and then reflow the
  /// whole timeline under the reader's thumb when it decodes.
  Widget _placeholder(
    BuildContext context, {
    required bool broken,
    MediaRecoveryPhase? missing,
    MessengerRoute? route,
  }) {
    // A video whose event carried no thumbnail has nothing to show and nothing
    // wrong with it: the sender's client simply did not make one, which is
    // ordinary on several bridges. A broken-image glyph says the opposite —
    // that something failed — so a poster says what is actually true. The
    // play control is drawn over this by the caller either way.
    //
    // A sticker is the same story for a different reason. The timeline declines
    // to fetch one whose file is not a picture — Telegram's animated stickers
    // are WebM wearing an `m.sticker` msgtype, see [attachmentServesAsThumbnail]
    // — and a decline is not a failure. Refusing the file and *then* drawing the
    // broken-image glyph over it would leave the timeline looking exactly as
    // broken as it did before any of this was fixed.
    final isVideo = widget.message.kind == MessageKind.video;
    final isSticker = widget.message.kind == MessageKind.sticker;
    final missingByDesign = broken && (isVideo || isSticker);

    return Container(
      width: _boxWidth,
      height: _boxHeight,
      color: missingByDesign
          ? context.colors.surfaceContainerHigh
          : context.colors.surfaceContainerHighest,
      alignment: Alignment.center,
      child: switch ((broken, missingByDesign, isVideo)) {
        _ when _onDemand => _DownloadPrompt(
          sizeBytes: widget.message.mediaSizeBytes,
        ),
        _ when missing != null => MissingMediaView(
          phase: missing,
          network: widget.message.network,
          retryAt: ref
              .read(mediaRecoveryProvider.notifier)
              .retryAtOf(widget.message),
          route: route,
          sentAt: widget.message.timestamp,
          onOpen: route == null
              ? null
              : () => unawaited(openInMessenger(context, ref, route)),
        ),
        // Nothing at all: the caller draws a play control over this, dead
        // centre, and a film glyph behind it is two symbols stacked on the
        // same pixels saying the same thing.
        (_, true, true) => const SizedBox.shrink(),
        // A sticker gets no badge drawn over it, so the same empty box would be
        // a mystery rather than a restraint. Its own glyph names what is
        // missing without claiming the fetch went wrong.
        (_, true, false) => Icon(
          Icons.emoji_emotions_outlined,
          color: context.colors.onSurfaceVariant,
        ),
        (true, _, _) => Icon(
          Icons.broken_image_outlined,
          color: context.colors.onSurfaceVariant,
        ),
        _ => const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      },
    );
  }
}

/// The small pause button in the corner of a moving GIF or animated sticker.
///
/// A 40dp target around a 28dp disc, so it stays out of the picture's way
/// while still being easy to hit.
class _PauseControl extends StatelessWidget {
  const _PauseControl({required this.label, required this.onPressed});

  static const double size = 40;

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: IconButton(
        key: const ValueKey('attachment-pause'),
        padding: EdgeInsets.zero,
        tooltip: label,
        onPressed: onPressed,
        icon: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: context.colors.scrim.withValues(alpha: 0.55),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.pause_rounded, size: 18, color: Colors.white),
        ),
      ),
    );
  }
}

/// What a picture shows while it waits for a tap: a download glyph and, when
/// the sender said, how big the download is.
class _DownloadPrompt extends StatelessWidget {
  const _DownloadPrompt({required this.sizeBytes});

  final int? sizeBytes;

  @override
  Widget build(BuildContext context) {
    final size = sizeBytes;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.download_rounded, color: context.colors.onSurfaceVariant),
        if (size != null && size > 0)
          Text(
            formatAttachmentSize(size),
            style: context.text.labelSmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// The sender's words under an attachment, or nothing when they wrote none.
///
/// Rendered through [RichTextView], not as a bare `Text`, and that is the point
/// of the widget rather than a detail of it. A caption **is** message text: it
/// carries the sender's `formatted_body` when they wrote one, and a link or a
/// mention inside it has to behave exactly as it would three bubbles up. Drawn
/// as plain text it showed the markup source — `**at the beach**`, asterisks and
/// all — and a mention pill arrived as a bare user id.
///
/// Shared by all three attachment shapes because a caption on a PDF is the same
/// thing as a caption on a photo, and the version that existed only under
/// pictures meant a captioned file bubble simply lost the sentence.
class AttachmentCaption extends StatelessWidget {
  const AttachmentCaption({
    super.key,
    required this.message,
    required this.own,
    this.accent,
    this.onTapLink,
    this.onTapMention,
  });

  final WeftMessage message;
  final bool own;
  final Color? accent;
  final void Function(String url, String label)? onTapLink;
  final void Function(RichMention mention)? onTapMention;

  @override
  Widget build(BuildContext context) {
    // Gated on `attachmentCaption`, not on a non-empty body: for an attachment
    // with no MSC2530 `filename` the body is the *name*, and rendering it here
    // prints `IMG_4021.jpg` under the photo it names.
    if (attachmentCaption(message) == null) return const SizedBox.shrink();

    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;

    // Excluded because every caller already folds the caption into one sentence
    // about the whole attachment — "Photo, at the beach". Without this a reader
    // hears the words twice, once in that sentence and once on their own.
    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.xs),
      child: ExcludeSemantics(
        child: MessageTextScale(
          child: RichTextView.message(
            message: message,
            baseStyle:
                context.text.bodyMedium?.copyWith(color: onBubble) ??
                TextStyle(color: onBubble),
            // Same rule as the text bubble: an own-bubble link takes the
            // bubble's own ink, because the accent it is derived from is
            // invisible against the primary fill.
            accent: own ? onBubble : (accent ?? onBubble),
            onTapLink: onTapLink,
            onTapMention: onTapMention,
          ),
        ),
      ),
    );
  }
}

/// The play affordance on a video poster.
///
/// Its own scrim disc rather than a bare icon: a white glyph vanishes on a
/// bright frame and a dark one vanishes on a night shot.
class PlayBadge extends StatelessWidget {
  const PlayBadge({super.key, this.size = 48});

  /// The disc's diameter. The glyph inside keeps the same proportion, so a
  /// badge on a thumbnail is the bubble's badge made smaller, not a new one.
  final double size;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: context.colors.scrim.withValues(alpha: 0.55),
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.play_arrow_rounded,
          size: size * 0.625,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// A sound file that is not a voice note: a song, a forwarded clip, an export.
///
/// Rendered as a file with a duration rather than as a waveform — the waveform
/// belongs to voice notes, where it says "someone spoke for this long". The
/// Transcribe action is carried over unchanged, because `canTranscribe` has
/// always covered [MessageKind.audio] and the only reason an audio attachment
/// never offered it is that it used to fall through to plain text.
class _AudioAttachment extends ConsumerWidget {
  const _AudioAttachment({
    required this.message,
    required this.own,
    required this.transcribing,
    this.onTranscribe,
    this.transcriptionError,
    this.transcriptionNeedsSetup = false,
    this.onRetranscribe,
    this.accent,
    this.onTapLink,
    this.onTapMention,
  });

  final WeftMessage message;
  final bool own;
  final bool transcribing;
  final VoidCallback? onTranscribe;

  /// Why the last transcription of this message failed, shown with a
  /// retry; null when it did not.
  final String? transcriptionError;

  /// Whether it failed because nothing is set up to transcribe: the line
  /// says so and [onTranscribe] sets it up instead of retrying.
  final bool transcriptionNeedsSetup;
  final VoidCallback? onRetranscribe;
  final Color? accent;
  final void Function(String url, String label)? onTapLink;
  final void Function(RichMention mention)? onTapMention;

  Future<void> _toggle(BuildContext context, WidgetRef ref) async {
    try {
      await ref.read(voicePlayerProvider.notifier).toggle(message);
    } on Exception catch (e) {
      if (context.mounted) {
        showWeftMessage(context, voicePlaybackFailureText(context.l10n, e));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    final bubble = own ? palette.ownBubble : palette.peerBubble;
    final duration = formatMediaDuration(message.durationMs);
    final name = attachmentFilename(message);

    final playback = ref.watch(voicePlayerProvider);
    final isCurrent = playback.eventId == message.eventId;
    final playing = isCurrent && playback.playing;
    final loading = isCurrent && playback.loading;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The button is its own 48dp semantics node; the name and duration
            // beside it stay a merged label. A label that is also the tap
            // target reads fine and fails every touch-target audit.
            Semantics(
              container: true,
              button: true,
              excludeSemantics: true,
              label: loading
                  ? context.l10n.attachmentAudioLoading
                  : playing
                  ? context.l10n.attachmentAudioPause
                  : context.l10n.attachmentAudioPlay,
              child: SizedBox(
                width: 48,
                height: 48,
                child: loading
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : IconButton(
                        padding: EdgeInsets.zero,
                        tooltip: playing
                            ? context.l10n.commonPause
                            : context.l10n.commonPlay,
                        icon: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 26,
                          color: onBubble,
                        ),
                        onPressed: () => _toggle(context, ref),
                      ),
              ),
            ),
            const SizedBox(width: WeftSpace.sm),
            // "Audio, Interview take 2, 4:31" as one clause. The name and the
            // duration were two nodes and neither said what kind of thing this
            // is — the only signal was a music glyph.
            Flexible(
              child: Semantics(
                container: true,
                excludeSemantics: true,
                label: semanticsSentence([
                  context.l10n.messageKindAudio,
                  name.isEmpty ? null : name,
                  attachmentCaption(message),
                  duration,
                  if (playing) context.l10n.attachmentPlaying,
                ]),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name.isEmpty ? context.l10n.messageKindAudio : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodyMedium?.copyWith(
                        color: onBubble,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (duration != null)
                      Text(
                        duration,
                        style: context.text.labelSmall?.copyWith(
                          color: palette.muted(onBubble, bubble, alpha: 0.7),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        AttachmentCaption(
          message: message,
          own: own,
          accent: accent,
          onTapLink: onTapLink,
          onTapMention: onTapMention,
        ),
        AttachmentTranscript(
          message: message,
          own: own,
          transcribing: transcribing,
          onTranscribe: onTranscribe,
          transcriptionError: transcriptionError,
          transcriptionNeedsSetup: transcriptionNeedsSetup,
          onRetranscribe: onRetranscribe,
        ),
      ],
    );
  }
}

/// The coarse families a file bubble tells apart, each with its own glyph.
enum FileFamily {
  pdf(Icons.picture_as_pdf_rounded),
  document(Icons.description_rounded),
  spreadsheet(Icons.table_chart_rounded),
  presentation(Icons.slideshow_rounded),
  archive(Icons.folder_zip_rounded),
  audio(Icons.audio_file_rounded),
  code(Icons.code_rounded),
  application(Icons.terminal_rounded),
  generic(Icons.insert_drive_file_rounded);

  const FileFamily(this.icon);

  final IconData icon;

  /// The family in words, or null for [generic]: saying "File" twice — once
  /// as the kind and once as the name — is noise, so the sentence joiner
  /// drops it.
  String? label(AppL10n l10n) => switch (this) {
    pdf => l10n.attachmentKindPdf,
    document => l10n.attachmentKindDocument,
    spreadsheet => l10n.attachmentKindSpreadsheet,
    presentation => l10n.attachmentKindPresentation,
    archive => l10n.attachmentKindArchive,
    audio => l10n.attachmentKindAudio,
    code => l10n.attachmentKindCode,
    application => l10n.attachmentKindApplication,
    generic => null,
  };
}

/// Which [FileFamily] a file belongs to: by extension first, then by the
/// sender's mime type for a name that has none or one nobody recognises.
///
/// Deliberately coarse — a handful of families the user recognises at a glance
/// beats a long table nobody reads.
FileFamily fileFamilyOf(String filename, {String? mimeType}) {
  final dot = filename.lastIndexOf('.');
  final extension = dot <= 0 ? '' : filename.substring(dot + 1).toLowerCase();
  final byName = switch (extension) {
    'pdf' => FileFamily.pdf,
    'doc' ||
    'docx' ||
    'odt' ||
    'rtf' ||
    'txt' ||
    'md' ||
    'pages' ||
    'epub' => FileFamily.document,
    'xls' || 'xlsx' || 'ods' || 'csv' || 'numbers' => FileFamily.spreadsheet,
    'ppt' || 'pptx' || 'odp' || 'key' => FileFamily.presentation,
    'zip' ||
    'gz' ||
    'tgz' ||
    'tar' ||
    '7z' ||
    'rar' ||
    'xz' ||
    'bz2' => FileFamily.archive,
    'mp3' ||
    'm4a' ||
    'aac' ||
    'ogg' ||
    'oga' ||
    'opus' ||
    'wav' ||
    'flac' ||
    'aiff' ||
    'wma' => FileFamily.audio,
    'dart' ||
    'py' ||
    'js' ||
    'ts' ||
    'json' ||
    'html' ||
    'css' ||
    'xml' ||
    'yaml' ||
    'yml' ||
    'toml' ||
    'sh' ||
    'c' ||
    'h' ||
    'cpp' ||
    'cs' ||
    'java' ||
    'kt' ||
    'swift' ||
    'go' ||
    'rs' ||
    'rb' ||
    'php' ||
    'sql' => FileFamily.code,
    'apk' ||
    'exe' ||
    'dmg' ||
    'deb' ||
    'msi' ||
    'pkg' => FileFamily.application,
    _ => null,
  };
  if (byName != null) return byName;
  final mime = mimeType?.toLowerCase() ?? '';
  if (mime == 'application/pdf') return FileFamily.pdf;
  if (mime.startsWith('audio/')) return FileFamily.audio;
  if (mime.contains('zip') || mime.contains('compressed')) {
    return FileFamily.archive;
  }
  if (mime.contains('spreadsheet') || mime == 'text/csv') {
    return FileFamily.spreadsheet;
  }
  if (mime.contains('presentation')) return FileFamily.presentation;
  if (mime.contains('wordprocessing') || mime.startsWith('text/')) {
    return FileFamily.document;
  }
  return FileFamily.generic;
}

/// [text] shortened in the middle so it fits [maxWidth] on one line.
///
/// A file name's two ends are the parts that say what it is — "Invoice_2026…"
/// and "….pdf" — and an end ellipsis cuts off exactly the one that tells a
/// PDF from a spreadsheet. The extension is kept whole when there is room for
/// it; what is left of the width is shared between the start and the end of
/// the stem.
String middleEllipsis(
  String text, {
  required double maxWidth,
  TextStyle? style,
  TextScaler textScaler = TextScaler.noScaling,
  TextDirection textDirection = TextDirection.ltr,
}) {
  final painter = TextPainter(
    textDirection: textDirection,
    textScaler: textScaler,
    maxLines: 1,
  );
  bool fits(String candidate) {
    painter.text = TextSpan(text: candidate, style: style);
    painter.layout();
    return painter.width <= maxWidth;
  }

  try {
    if (!maxWidth.isFinite || fits(text)) return text;
    final chars = text.characters.toList();
    final dot = text.lastIndexOf('.');
    // An extension is the last few characters after a dot; anything longer
    // is just a dotted name, and splitting it evenly reads better.
    final extensionLength = dot > 0 && text.length - dot <= 6
        ? text.substring(dot).characters.length
        : 0;
    final tail = chars.sublist(chars.length - extensionLength).join();
    final stem = chars.sublist(0, chars.length - extensionLength);

    String shortened(int keep) {
      final head = (keep + 1) ~/ 2;
      final end = keep - head;
      return '${stem.take(head).join()}…'
          '${stem.sublist(stem.length - end).join()}$tail';
    }

    var low = 0;
    var high = stem.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (fits(shortened(mid))) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return shortened(low);
  } finally {
    painter.dispose();
  }
}

/// One line of text that gives way in the middle instead of at the end.
class MiddleEllipsisText extends StatelessWidget {
  const MiddleEllipsisText(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(this.style);
    return LayoutBuilder(
      builder: (context, constraints) => Text(
        middleEllipsis(
          text,
          maxWidth: constraints.maxWidth,
          style: style,
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
        ),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.clip,
        style: style,
      ),
    );
  }
}

/// Where a file bubble's file is.
enum _FileStatus { checking, remote, downloading, ready, failed }

/// Anything with no better rendering: a PDF, an archive, a spreadsheet, a song
/// sent as a file.
///
/// It says what it is (a glyph per [FileFamily]), what it is called and how big
/// it is, and whether it is on this device yet: a download button while it is
/// not, a ring with a stop button while it is coming, and Save once it is here.
/// Tapping the bubble does whichever of downloading and opening makes sense.
class _FileAttachment extends ConsumerStatefulWidget {
  const _FileAttachment({
    required this.message,
    required this.own,
    this.onOpen,
    this.accent,
    this.onTapLink,
    this.onTapMention,
  });

  final WeftMessage message;
  final bool own;

  /// Opens the downloaded file — the viewer reads a PDF and holds Save and
  /// Share. Null where nothing can be opened, such as a preview, which is
  /// also where the bubble offers no download.
  final VoidCallback? onOpen;
  final Color? accent;
  final void Function(String url, String label)? onTapLink;
  final void Function(RichMention mention)? onTapMention;

  @override
  ConsumerState<_FileAttachment> createState() => _FileAttachmentState();
}

class _FileAttachmentState extends ConsumerState<_FileAttachment> {
  _FileStatus _status = _FileStatus.checking;
  int _received = 0;

  /// The download this bubble is following. A stop replaces it with null, so
  /// a download finishing after the user gave up on it does not flip the
  /// bubble back.
  Object? _attempt;

  /// Set by the stop button and read by the transport between chunks. Not
  /// tied to the widget: a row scrolled out of view is disposed, and that is
  /// not the user cancelling.
  bool _stopped = false;

  bool get _interactive => widget.onOpen != null;

  @override
  void initState() {
    super.initState();
    if (_interactive) unawaited(_check());
  }

  Future<void> _check() async {
    final store = ref.read(mediaFileStoreProvider);
    final running = store.staging(widget.message.eventId);
    if (running != null) {
      unawaited(_follow(running, Object()));
      return;
    }
    File? staged;
    var canStage = true;
    try {
      staged = await store.staged(widget.message);
    } on Object {
      // No staging directory to look in: nothing is staged, and a download
      // would have nowhere to land either, so none starts by itself.
      canStage = false;
    }
    if (!mounted) return;
    if (staged != null) {
      setState(() => _status = _FileStatus.ready);
      return;
    }
    final size = widget.message.mediaSizeBytes;
    final auto =
        canStage &&
        ref.read(mediaAutoDownloadProvider) &&
        size != null &&
        size <= kAutoDownloadFileMaxBytes;
    setState(() => _status = _FileStatus.remote);
    if (auto) _downloadWhenSettled();
  }

  /// The automatic download waits for the list to stop flinging, the way the
  /// picture bubble's does, so a fling through history does not start a
  /// download for every document it crosses.
  void _downloadWhenSettled() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _status != _FileStatus.remote) return;
      if (Scrollable.recommendDeferredLoadingForContext(context)) {
        SchedulerBinding.instance.scheduleFrame();
        _downloadWhenSettled();
        return;
      }
      _download(automatic: true);
    });
  }

  void _download({bool automatic = false}) {
    _stopped = false;
    final attempt = Object();
    final store = ref.read(mediaFileStoreProvider);
    final repository = ref.read(chatRepositoryProvider);
    Future<File> stage() => store.stage(
      widget.message,
      repository: repository,
      // An automatic fetch is small by rule, and must not raise a system
      // download notification for every document scrolled past.
      viaRepository: automatic,
      onBytes: (received) {
        if (mounted && _attempt == attempt) {
          setState(() => _received = received);
        }
      },
      shouldContinue: () async => !_stopped,
    );
    // Only a tap asks the messenger for a file the server no longer has.
    final staging = automatic
        ? stage()
        : ref
              .read(mediaRecoveryProvider.notifier)
              .staged(widget.message, stage);
    unawaited(_follow(staging, attempt, automatic: automatic));
  }

  /// [automatic] downloads fail quietly, back to the download button: the
  /// user never asked for them, and a tap tries again the ordinary way.
  Future<void> _follow(
    Future<File> staging,
    Object attempt, {
    bool automatic = false,
  }) async {
    setState(() {
      _attempt = attempt;
      _received = 0;
      _status = _FileStatus.downloading;
    });
    try {
      await staging;
      if (!mounted || _attempt != attempt) return;
      setState(() => _status = _FileStatus.ready);
    } on DownloadCancelled {
      if (!mounted || _attempt != attempt) return;
      setState(() => _status = _FileStatus.remote);
    } on Object catch (error) {
      debugPrint('weft: file ${widget.message.eventId} failed: $error');
      if (!mounted || _attempt != attempt) return;
      setState(
        () => _status = automatic ? _FileStatus.remote : _FileStatus.failed,
      );
    }
  }

  void _stop() {
    _stopped = true;
    setState(() {
      _attempt = null;
      _status = _FileStatus.remote;
    });
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final message = widget.message;
    final File file;
    try {
      final store = ref.read(mediaFileStoreProvider);
      final repository = ref.read(chatRepositoryProvider);
      file = await ref
          .read(mediaRecoveryProvider.notifier)
          .staged(message, () => store.stage(message, repository: repository));
    } on Object catch (error) {
      _saveFailed(l10n, error, staging: true);
      return;
    }
    try {
      final mimeType = stagedMimeType(file);
      final path = await ref
          .read(mediaExporterProvider)
          .save(
            file,
            suggestedName: attachmentFileName(message, mimeType: mimeType),
            mimeType: mimeType,
          );
      // Null is the user cancelling the dialog, not an outcome to report.
      if (path != null && mounted) {
        showWeftMessage(context, l10n.mediaSavedTo(path));
      }
    } on Object catch (error) {
      _saveFailed(l10n, error, staging: false);
    }
  }

  void _saveFailed(AppL10n l10n, Object error, {required bool staging}) {
    final reason = saveFailureOf(error, staging: staging);
    debugPrint(saveFailureLogLine(error, reason));
    if (mounted) showWeftMessage(context, mediaSaveFailureText(l10n, reason));
  }

  VoidCallback? get _onTap => switch (_status) {
    _ when !_interactive => null,
    _FileStatus.remote || _FileStatus.failed => _download,
    _FileStatus.ready => widget.onOpen,
    _FileStatus.checking || _FileStatus.downloading => null,
  };

  double? get _progress {
    final total = widget.message.mediaSizeBytes;
    if (total == null || total <= 0 || _received <= 0) return null;
    return (_received / total).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final onBubble = widget.own
        ? palette.ownBubbleText
        : palette.peerBubbleText;
    final bubble = widget.own ? palette.ownBubble : palette.peerBubble;
    final muted = palette.muted(onBubble, bubble, alpha: 0.7);
    final message = widget.message;
    final bytes = message.mediaSizeBytes;
    final size = bytes == null ? null : l10n.fileSize(bytes);
    final name = attachmentFilename(message);
    final shownName = name.isEmpty ? l10n.messageKindFile : name;
    final caption = attachmentCaption(message);
    final family = fileFamilyOf(name, mimeType: message.mediaMimeType);
    final progress = _progress;

    // No size line at all when the sender omitted `info.size` and nothing is
    // moving: an invented "0 B" reads as a broken file rather than as a
    // missing field.
    final missing = ref.watch(
      mediaRecoveryProvider.select(
        (phases) => phases[MediaRecovery.keyOf(message)],
      ),
    );
    final detail = switch (_status) {
      _FileStatus.failed when missing != null => missingMediaText(
        l10n,
        missing,
        message.network,
        retryAt: ref.read(mediaRecoveryProvider.notifier).retryAtOf(message),
      ),
      _FileStatus.failed => l10n.fileDownloadFailed,
      _FileStatus.downloading when missing?.asking ?? false => missingMediaText(
        l10n,
        missing!,
        message.network,
      ),
      _FileStatus.downloading when progress != null && size != null =>
        l10n.uploadProgress(l10n.uploadPercent((progress * 100).round()), size),
      _FileStatus.downloading when _received > 0 => l10n.fileSize(_received),
      _ => size,
    };
    final state = !_interactive
        ? null
        : switch (_status) {
            _FileStatus.remote => l10n.fileStateNotDownloaded,
            _FileStatus.downloading => l10n.fileStateDownloading,
            _FileStatus.ready => l10n.fileStateDownloaded,
            _FileStatus.failed => l10n.fileDownloadFailed,
            _FileStatus.checking => null,
          };

    // The kind the glyph is picked from is stated in words. A reader was told
    // "report.pdf, 2.3 MB" and never that it was a PDF — which is the one thing
    // the icon exists to say, and the thing that decides whether the file is
    // worth opening.
    // The row is the tap target and the caption is not: a link inside a caption
    // has its own recogniser, and a wrapping `InkWell` would swallow the tap
    // before the span ever saw it — opening the file instead of the link.
    // The action button sits beside the row rather than inside it, so it
    // keeps a semantics node of its own.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Semantics(
                button: _onTap != null,
                excludeSemantics: true,
                onTap: _onTap,
                label: semanticsSentence([
                  family.label(l10n),
                  shownName,
                  size,
                  state,
                  caption,
                ]),
                child: InkWell(
                  onTap: _onTap,
                  borderRadius: WeftRadius.allSm,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _AttachmentGlyph(
                        icon: family.icon,
                        tint: onBubble,
                        bubble: bubble,
                      ),
                      const SizedBox(width: WeftSpace.sm),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            MiddleEllipsisText(
                              shownName,
                              style: context.text.bodyMedium?.copyWith(
                                color: onBubble,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (detail != null)
                              Text(
                                detail,
                                // The time to try again is at the end.
                                maxLines: _status == _FileStatus.failed ? 3 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.text.labelSmall?.copyWith(
                                  color: _status == _FileStatus.failed
                                      ? WeftContrast.dim(
                                          context.colors.error,
                                          bubble,
                                          minRatio: WeftContrast.bodyText,
                                        )
                                      : muted,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_interactive)
              _FileAction(
                status: _status,
                progress: progress,
                tint: onBubble,
                filename: shownName,
                onDownload: _download,
                onStop: _stop,
                onSave: () => unawaited(_save()),
              ),
          ],
        ),
        AttachmentCaption(
          message: message,
          own: widget.own,
          accent: widget.accent,
          onTapLink: widget.onTapLink,
          onTapMention: widget.onTapMention,
        ),
      ],
    );
  }
}

/// The button at a file bubble's end: download, stop, or save, by status.
class _FileAction extends StatelessWidget {
  const _FileAction({
    required this.status,
    required this.progress,
    required this.tint,
    required this.filename,
    required this.onDownload,
    required this.onStop,
    required this.onSave,
  });

  final _FileStatus status;
  final double? progress;
  final Color tint;
  final String filename;
  final VoidCallback onDownload;
  final VoidCallback onStop;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A fixed box whatever the status, so the bubble does not change width
    // as the download moves through its states.
    return SizedBox.square(
      dimension: 44,
      child: switch (status) {
        _FileStatus.checking => null,
        _FileStatus.remote || _FileStatus.failed => IconButton(
          tooltip: l10n.fileDownload(filename),
          onPressed: onDownload,
          icon: Icon(
            status == _FileStatus.failed
                ? Icons.refresh_rounded
                : Icons.download_rounded,
            color: tint,
          ),
        ),
        _FileStatus.downloading => Stack(
          alignment: Alignment.center,
          children: [
            SizedBox.square(
              dimension: 30,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 2.5,
                color: tint,
                backgroundColor: tint.withValues(alpha: 0.18),
              ),
            ),
            IconButton(
              tooltip: l10n.fileCancelDownload(filename),
              onPressed: onStop,
              iconSize: 16,
              icon: Icon(Icons.close_rounded, color: tint),
            ),
          ],
        ),
        _FileStatus.ready => IconButton(
          tooltip: l10n.fileSave(filename),
          onPressed: onSave,
          icon: Icon(Icons.save_alt_rounded, color: tint),
        ),
      },
    );
  }
}

/// A file bubble's leading icon on its own tinted disc.
class _AttachmentGlyph extends StatelessWidget {
  const _AttachmentGlyph({
    required this.icon,
    required this.tint,
    required this.bubble,
  });

  final IconData icon;
  final Color tint;

  /// The bubble fill behind the disc, so the glyph's contrast is measured
  /// against what is really under it.
  final Color bubble;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.12),
        borderRadius: WeftRadius.allSm,
      ),
      child: Icon(
        icon,
        size: 20,
        // Measured against the disc it sits on rather than the bubble behind
        // it — the 12% tint is what is actually under this glyph.
        color: WeftContrast.dim(
          tint,
          WeftContrast.flatten(tint.withValues(alpha: 0.12), bubble),
          alpha: 0.9,
          minRatio: WeftContrast.uiComponent,
        ),
      ),
    );
  }
}

/// The Transcribe affordance and, once there is one, the transcript.
///
/// Shared by the voice bubble and the audio attachment rather than written
/// twice: they offer the same action against the same `canTranscribe` rule, and
/// a copy would have drifted the moment either gained a state.
class AttachmentTranscript extends StatelessWidget {
  const AttachmentTranscript({
    super.key,
    required this.message,
    required this.own,
    required this.transcribing,
    this.onTranscribe,
    this.transcriptionError,
    this.transcriptionNeedsSetup = false,
    this.onRetranscribe,
  });

  final WeftMessage message;
  final bool own;
  final bool transcribing;
  final VoidCallback? onTranscribe;

  /// Why the last transcription of this message failed, shown with a
  /// retry; null when it did not.
  final String? transcriptionError;

  /// Whether it failed because nothing is set up to transcribe: the line
  /// says so and [onTranscribe] sets it up instead of retrying.
  final bool transcriptionNeedsSetup;

  /// Long-press action on an existing transcript.
  final VoidCallback? onRetranscribe;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    final bubble = own ? palette.ownBubble : palette.peerBubble;
    // The transcript block lays an 8% tint over the bubble, so anything drawn
    // inside it is read against the tint, not against the bubble.
    final transcriptFill = WeftContrast.flatten(
      onBubble.withValues(alpha: 0.08),
      bubble,
    );
    final transcript = message.transcript;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (transcribing)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.xs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: palette.muted(onBubble, bubble, alpha: 0.8),
                  ),
                ),
                const SizedBox(width: WeftSpace.sm),
                Text(
                  context.l10n.attachmentTranscribing,
                  style: context.text.labelSmall?.copyWith(
                    color: palette.muted(onBubble, bubble, alpha: 0.8),
                  ),
                ),
              ],
            ),
          )
        else if (transcript == null &&
            onTranscribe != null &&
            transcriptionError != null)
          // Failed, and said so: an automatic transcription that went wrong
          // used to leave the bubble looking as if nothing had been tried.
          // The reason is the server's or the model's words, so it is the
          // tooltip, and the line itself stays short and translated. With
          // nothing set up to transcribe, the line says that itself and the
          // button goes where it is set up: a retry could not help.
          Tooltip(
            message: transcriptionNeedsSetup ? '' : transcriptionError,
            // A Wrap, not a Row: at a large text size in a narrow bubble the
            // button goes under the line instead of overflowing it.
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: WeftSpace.xs,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 14,
                      color: palette.muted(onBubble, bubble, alpha: 0.8),
                    ),
                    const SizedBox(width: WeftSpace.xs),
                    Flexible(
                      child: Text(
                        transcriptionNeedsSetup
                            ? context.l10n.attachmentTranscriptionNotSetUp
                            : context.l10n.attachmentTranscriptionFailed,
                        style: context.text.labelSmall?.copyWith(
                          color: palette.muted(onBubble, bubble, alpha: 0.8),
                        ),
                      ),
                    ),
                  ],
                ),
                TextButton(
                  key: ValueKey(
                    transcriptionNeedsSetup
                        ? 'transcription-set-up'
                        : 'transcription-retry',
                  ),
                  onPressed: onTranscribe,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: WeftSpace.xs,
                    ),
                    minimumSize: const Size(0, 28),
                  ),
                  child: Text(
                    transcriptionNeedsSetup
                        ? context.l10n.attachmentTranscriptionSetUp
                        : context.l10n.commonRetry,
                    style: context.text.labelSmall?.copyWith(
                      color: onBubble,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          )
        else if (transcript == null && onTranscribe != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: onTranscribe,
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 28),
              ),
              icon: Icon(
                Icons.graphic_eq_rounded,
                size: 14,
                color: palette.muted(onBubble, bubble, alpha: 0.8),
              ),
              label: Text(
                context.l10n.attachmentTranscribe,
                style: context.text.labelSmall?.copyWith(
                  color: palette.muted(onBubble, bubble, alpha: 0.8),
                ),
              ),
            ),
          ),
        if (transcript != null) ...[
          const SizedBox(height: WeftSpace.sm),
          // Re-transcribing is long-press only, and a long-press on a
          // `GestureDetector` with no semantics is an action that does not
          // exist for a screen reader — it is not on any menu and there is no
          // other way to reach it. Naming it on the node is what puts it in the
          // rotor.
          WeftFocusable(
            // Not a button: there is nothing a tap does here. It is a block of
            // text with one long-press action on it, so Tab lands on it and a
            // reader finds "transcribe again" in the rotor, but neither is
            // told it activates.
            button: false,
            label: context.l10n.attachmentTranscriptLabel(transcript),
            onLongPress: onRetranscribe,
            onLongPressHint: context.l10n.attachmentRetranscribeHint,
            borderRadius: WeftRadius.allSm,
            ringInset: 0,
            child: Container(
              padding: const EdgeInsets.all(WeftSpace.sm),
              decoration: BoxDecoration(
                // A tint, not ink — it is the background the transcript is
                // read against, so it stays exactly as faint as it was.
                color: onBubble.withValues(alpha: 0.08),
                borderRadius: WeftRadius.allSm,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.graphic_eq_rounded,
                    size: 13,
                    color: palette.muted(onBubble, transcriptFill, alpha: 0.7),
                  ),
                  const SizedBox(width: WeftSpace.xs),
                  // The one run of message text that does not go through
                  // `RichTextView`, so it states its own line break: without
                  // it a dragged selection welds the transcript onto the
                  // caption above it.
                  Flexible(
                    child: WeftSelectionLine(
                      child: Text(
                        transcript,
                        style: context.text.bodySmall?.copyWith(
                          color: palette.muted(
                            onBubble,
                            transcriptFill,
                            alpha: 0.9,
                          ),
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// An attachment the user has picked but the homeserver has not accepted yet.
///
/// Drawn from the [UploadTask] rather than from a message because there is no
/// message: no event id, nothing to fetch bytes for, and a real chance the
/// whole thing fails. What it owes the user is the two facts a spinner cannot
/// give — *how far* this is, and *a way out* — so the bar is determinate and the
/// cancel button is present from the first frame rather than appearing once the
/// upload is far enough along to be worth abandoning.
class UploadProgressBubble extends StatelessWidget {
  const UploadProgressBubble({
    super.key,
    required this.task,
    required this.own,
    required this.onCancel,
    required this.onRetry,
    this.onResend,
  });

  final UploadTask task;
  final bool own;

  /// Abandons the upload. Also the way a failed one is dismissed: the task is
  /// already terminal, so there is nothing left to stop, only something to
  /// clear off the timeline.
  final VoidCallback onCancel;

  /// Tries again with a fresh attempt budget. Only offered when the queue says
  /// the task can actually be retried.
  final VoidCallback onRetry;

  /// Sends the same file another way: smaller, when it was too large to go,
  /// or at full size, when it could not be made smaller. Null where uploads
  /// cannot do that.
  final void Function({required bool smaller})? onResend;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    final bubble = own ? palette.ownBubble : palette.peerBubble;
    // What there is to do about a failure, besides trying the same again.
    final resendSmaller = switch (task) {
      _ when onResend == null => null,
      UploadTask(rejection: UploadRejection(canShrink: true)) => true,
      UploadTask(shrinkFailed: true) => false,
      _ => null,
    };
    final failed = task.state == UploadState.failed;
    // The own bubble is filled with the primary colour: neither that nor a
    // plain red can be seen on it.
    final error = WeftContrast.beside(
      onBubble,
      context.colors.error,
      bubble,
      minRatio: WeftContrast.bodyText,
    );
    final button = TextButton.styleFrom(
      foregroundColor: onBubble,
      padding: EdgeInsets.zero,
      minimumSize: const Size(0, 28),
    );
    final plan = task.plan;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _AttachmentGlyph(
              icon: failed ? Icons.error_outline_rounded : _kindIcon(plan.kind),
              tint: failed ? error : onBubble,
              bubble: bubble,
            ),
            const SizedBox(width: WeftSpace.sm),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    plan.filename,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodyMedium?.copyWith(
                      color: onBubble,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  // A live region only once the upload has settled. The status
                  // line changes on every progress tick, and a region that
                  // re-announced "31% of 12.4 MB" forty times would make the
                  // conversation unusable — but a failure that is never
                  // announced is a send the user believes went out.
                  Semantics(
                    liveRegion: task.state.isTerminal,
                    child: Text(
                      _statusLine(context, task),
                      style: context.text.labelSmall?.copyWith(
                        color: failed
                            ? error
                            : palette.muted(onBubble, bubble, alpha: 0.75),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: WeftSpace.sm),
            IconButton(
              onPressed: onCancel,
              // No `VisualDensity.compact`: it takes 4dp off each axis of the
              // tap target Material otherwise pads this out to, leaving a 40dp
              // box — and the glyph is already held down to 18 by `iconSize`,
              // so the density was buying nothing the size did not.
              iconSize: 18,
              // Named, because a timeline can hold several uploads at once and
              // "Cancel upload" three times over is three identical buttons
              // with three different consequences.
              tooltip: failed
                  ? context.l10n.attachmentDiscardUpload(plan.filename)
                  : context.l10n.attachmentCancelUpload(plan.filename),
              icon: Icon(
                Icons.close_rounded,
                color: palette.muted(onBubble, bubble, alpha: 0.8),
              ),
            ),
          ],
        ),
        // Determinate on purpose. An indeterminate bar over an upload whose
        // byte count is known says less than nothing: it is the state a stalled
        // 200 MB video and a finished one look identical in.
        Padding(
          padding: const EdgeInsets.only(top: WeftSpace.xs),
          // A `LinearProgressIndicator` carries no semantics of its own, so the
          // determinate bar this widget went out of its way to draw said
          // nothing at all to a reader. `value` is the field a screen reader
          // reads for exactly this.
          child: Semantics(
            value: context.l10n.uploadPercent(
              (task.overallProgress.clamp(0.0, 1.0) * 100).round(),
            ),
            child: ClipRRect(
              borderRadius: WeftRadius.pill,
              child: LinearProgressIndicator(
                value: task.overallProgress.clamp(0.0, 1.0),
                minHeight: 4,
                // The unfilled track behind the bar, not a foreground.
                backgroundColor: onBubble.withValues(alpha: 0.15),
                color: failed
                    ? error
                    : WeftContrast.beside(
                        onBubble,
                        context.colors.primary,
                        bubble,
                      ),
              ),
            ),
          ),
        ),
        // The caption goes with the picture, so it is on screen with it from
        // the moment the user sends, not only once the upload is done.
        if (plan.caption case final caption?)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.sm),
            child: Text(
              caption,
              key: const ValueKey('upload-caption'),
              style: context.text.bodyMedium?.copyWith(color: onBubble),
            ),
          ),
        // Not for a file that cannot go at all: trying again would only be
        // refused again.
        if (resendSmaller != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => onResend!(smaller: resendSmaller),
              style: button,
              icon: const Icon(Icons.send_rounded, size: 14),
              label: Text(
                resendSmaller
                    ? context.l10n.attachmentSendSmaller
                    : context.l10n.attachmentSendFullSize,
              ),
            ),
          )
        else if (failed && task.problem == UploadProblem.tooOld)
          // Nothing went wrong with it: the user only has to say whether it
          // is still wanted.
          Wrap(
            spacing: WeftSpace.lg,
            children: [
              TextButton.icon(
                onPressed: onRetry,
                style: button,
                icon: const Icon(Icons.send_rounded, size: 14),
                label: Text(context.l10n.commonSend),
              ),
              TextButton(
                onPressed: onCancel,
                style: button,
                child: Text(context.l10n.commonDiscard),
              ),
            ],
          )
        else if (task.canRetry &&
            task.rejection == null &&
            task.problem != UploadProblem.fileGone)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: onRetry,
              style: button,
              icon: const Icon(Icons.refresh_rounded, size: 14),
              label: Text(context.l10n.commonRetry),
            ),
          ),
      ],
    );
  }

  /// One line saying what is happening, in the user's terms.
  ///
  /// A percentage only while there is one to report: `hashing` is reading and
  /// encrypting the file, which can take a visible moment on a large video and
  /// during which "0%" would look like a stall.
  static String _statusLine(BuildContext context, UploadTask task) {
    final l10n = context.l10n;
    final size = l10n.fileSize(task.plan.sizeBytes);
    return switch (task.state) {
      UploadState.queued => l10n.uploadWaiting(size),
      UploadState.hashing when task.shrinking => l10n.uploadShrinking(
        l10n.uploadPercent((task.progress * 100).round()),
      ),
      UploadState.hashing => l10n.uploadPreparing(size),
      UploadState.uploading => l10n.uploadProgress(
        l10n.uploadPercent((task.progress * 100).round()),
        size,
      ),
      UploadState.retrying => l10n.uploadRetrying(task.attempts + 1),
      UploadState.sent => l10n.uploadSending,
      UploadState.cancelled => l10n.uploadCancelled,
      UploadState.failed => switch (task) {
        UploadTask(rejection: final rejection?) => l10n.attachmentRejection(
          rejection,
        ),
        UploadTask(shrinkFailed: true) => l10n.uploadShrinkFailed,
        UploadTask(problem: UploadProblem.noSpace) => l10n.uploadNoSpace,
        UploadTask(problem: UploadProblem.fileGone) => l10n.uploadFileGone,
        UploadTask(problem: UploadProblem.tooOld) => l10n.uploadTooOld,
        // Refused for its token even after renewing it: really signed out.
        UploadTask(failureStatusCode: 401) => l10n.uploadFailedSignedOut,
        _ => task.failure ?? l10n.uploadFailed,
      },
    };
  }

  static IconData _kindIcon(MessageKind kind) => switch (kind) {
    MessageKind.image || MessageKind.sticker => Icons.image_rounded,
    MessageKind.video => Icons.movie_rounded,
    MessageKind.audio || MessageKind.voice => Icons.audiotrack_rounded,
    _ => Icons.insert_drive_file_rounded,
  };
}
