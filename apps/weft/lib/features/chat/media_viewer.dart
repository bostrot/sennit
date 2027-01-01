/// The full-screen view of an attachment, and the way it leaves the app.
///
/// A picture in a bubble is a thumbnail with a caption under it; this is the
/// picture. The two are joined by a hero flight rather than a page push so the
/// photo the user tapped is visibly the photo that fills the screen — with a
/// cut, the eye has to find it again.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/ai_features.dart';
import '../../app/l10n_labels.dart';
import '../../app/llm_settings.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../services/ai/describe_image.dart';
import '../../services/attachments/media_exporter.dart';
import '../../services/attachments/media_store.dart';
import '../../services/attachments/media_windows.dart';
import '../../services/attachments/video_surface.dart';
import 'attachment_bubble.dart';
import 'image_ai_sheet.dart';
import 'media_save_failure.dart';
import '../../app/media_recovery.dart';
import 'missing_media.dart';

/// Kinds the viewer can actually show a picture of.
///
/// Narrower than [kAttachmentKinds] on purpose: a PDF and a song open in the
/// viewer too — it is where Save and Share live — but they are not part of the
/// gallery a swipe moves through. Sliding from a photo of a dog to a
/// spreadsheet is not a gesture anyone means to make.
const Set<MessageKind> kViewableMediaKinds = {
  MessageKind.image,
  MessageKind.video,
  MessageKind.sticker,
};

/// The conversation's media, oldest first.
///
/// Oldest first because the timeline is held newest-first and a gallery is not:
/// swiping right must move forward in time, the way every photo roll does.
List<WeftMessage> viewableMedia(List<WeftMessage> messages) => [
  for (final message in messages.reversed)
    if (rendersAsAttachment(message) &&
        kViewableMediaKinds.contains(message.kind))
      message,
];

/// Whether the viewer reads [message] as a PDF, before or after it is staged.
bool looksLikePdf(WeftMessage message, {File? file}) =>
    message.body.toLowerCase().endsWith('.pdf') ||
    message.mediaMimeType == 'application/pdf' ||
    (file != null && stagedMimeType(file) == 'application/pdf');

/// Whether [message] can be lifted out into a window of its own: what the
/// viewer can draw — a photo, a video, a sticker, a PDF — and nothing it can
/// only name.
bool opensInWindow(WeftMessage message) =>
    !message.redacted &&
    rendersAsAttachment(message) &&
    (kViewableMediaKinds.contains(message.kind) || looksLikePdf(message));

/// What a media window is handed for [message], staged at [file].
MediaWindowRequest mediaWindowRequest(
  AppL10n l10n,
  WeftMessage message,
  File file,
) {
  final mimeType = stagedMimeType(file);
  return MediaWindowRequest(
    path: file.path,
    kind: message.kind,
    fileName: attachmentFileName(message, mimeType: mimeType),
    sender: message.isOwn ? l10n.commonYou : message.senderName,
    timestamp: message.timestamp,
    mimeType: mimeType,
    caption: attachmentCaption(message),
  );
}

/// Opens [message] in a desktop window of its own, beside the chat.
///
/// Staged first, through the same store the viewer uses, so the window opens
/// the file the cache already holds. [owner] is whatever closes it again —
/// the conversation's screen.
Future<void> openMediaWindow(
  BuildContext context,
  WidgetRef ref,
  WeftMessage message, {
  Object? owner,
}) async {
  final l10n = context.l10n;
  // Read before the download: the chat may close while it runs.
  final store = ref.read(mediaFileStoreProvider);
  final repository = ref.read(chatRepositoryProvider);
  final windows = ref.read(mediaWindowsProvider);
  try {
    final file = await ref
        .read(mediaRecoveryProvider.notifier)
        .staged(message, () => store.stage(message, repository: repository));
    if (!context.mounted) return;
    await windows.open(mediaWindowRequest(l10n, message, file), owner: owner);
  } on MediaUnavailableException {
    if (context.mounted) showWeftMessage(context, l10n.mediaDownloadFailed);
  } on Object catch (error) {
    debugPrint('weft: media window for ${message.eventId} failed: $error');
    if (context.mounted) showWeftMessage(context, l10n.mediaWindowFailed);
  }
}

/// What the conversation lets the viewer do with the item on screen.
///
/// The verbs a reader reaches for while looking at a photo — answer it, pass
/// it on, react to it — without closing the viewer to find its bubble first,
/// which in an album means finding the one tile among thirteen. Each is the
/// conversation's own, so a reply here is the reply the bubble would start.
/// Absent where there is no conversation to act in, such as the shared media
/// of a contact.
class MediaViewerActions {
  const MediaViewerActions({this.onReply, this.onForward, this.onReact});

  /// Called after the viewer has closed: the reply is written in the
  /// composer, which the viewer covers.
  final ValueChanged<WeftMessage>? onReply;

  /// Called over the viewer, which stays open behind the share sheet.
  final ValueChanged<WeftMessage>? onForward;

  /// Called over the viewer, which stays open behind the emoji picker.
  final ValueChanged<WeftMessage>? onReact;

  bool get isEmpty => onReply == null && onForward == null && onReact == null;
}

/// Opens [items] full screen, starting at [initialIndex].
///
/// A [PageRouteBuilder] that fades its black page in rather than a
/// `MaterialPageRoute`: the hero does the motion, and a page transition sliding
/// underneath it competes with the flight instead of supporting it.
///
/// No barrier colour: the black is the viewer's own, so it can thin out while
/// a photo is swiped away and show the chat it is going back to.
Future<void> openMediaViewer(
  BuildContext context, {
  required List<WeftMessage> items,
  required int initialIndex,
  Object? windowOwner,
  MediaViewerActions? actions,
}) {
  if (items.isEmpty) return Future<void>.value();
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: WeftMotion.normal,
      reverseTransitionDuration: WeftMotion.normal,
      pageBuilder: (_, _, _) => MediaViewer(
        items: items,
        initialIndex: initialIndex,
        windowOwner: windowOwner,
        actions: actions,
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// Full-screen media, one page per item.
class MediaViewer extends ConsumerStatefulWidget {
  const MediaViewer({
    super.key,
    required this.items,
    required this.initialIndex,
    this.windowOwner,
    this.actions,
  });

  final List<WeftMessage> items;
  final int initialIndex;

  /// What closes a window opened from here; see [MediaWindows.open].
  final Object? windowOwner;

  /// Reply, forward and react for the item on screen; none when null.
  final MediaViewerActions? actions;

  @override
  ConsumerState<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends ConsumerState<MediaViewer>
    with SingleTickerProviderStateMixin {
  /// How far a photo has to be swiped up or down before letting go closes
  /// the viewer; less springs it back.
  static const double _dismissDistance = 96;

  /// A flick this fast closes it however short it was.
  static const double _dismissVelocity = 700;

  /// How far the photo has been swiped from where it sits, in logical pixels;
  /// zero while it is not being swiped.
  ///
  /// A notifier rather than state: it changes every frame of a drag, and only
  /// the picture and the black behind it have to follow.
  final ValueNotifier<double> _dismissOffset = ValueNotifier(0);

  /// Carries a swipe that was let go too early back to where it started.
  ///
  /// Made in initState rather than lazily: a viewer never swiped would
  /// otherwise first build it in dispose, when there is no ticker to be had.
  late final AnimationController _settle;
  double _settleFrom = 0;

  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

  /// Whether the page on screen is zoomed in. Paging is off while it is, so
  /// a drag pans the picture instead of throwing it away for the next one.
  bool _zoomed = false;

  /// Attachments already on disk, keyed by event id.
  ///
  /// Held for the life of the viewer so swiping back to a video does not fetch
  /// it a second time, and so Share after Save is free.
  final Map<String, File> _staged = {};

  /// Why an item could not be staged. Rendered in place rather than as a
  /// snackbar: the failure belongs to the page it happened on, and a toast over
  /// a black screen leaves nothing behind explaining why it is black.
  final Map<String, String> _failures = {};

  /// Fetches under way, so a rebuild mid-download does not start a second one.
  ///
  /// The *future* rather than a flag, because Save tapped while a video is
  /// still coming down has to wait for that same download rather than give up:
  /// a button that does nothing on the one file slow enough to make the user
  /// reach for it is the worst possible case to fail on.
  final Map<String, Future<File?>> _fetching = {};

  bool _disposed = false;

  WeftMessage get _current => widget.items[_index];

  @override
  void initState() {
    super.initState();
    _settle = AnimationController(vsync: this)
      ..addListener(() {
        final t = Curves.easeOutCubic.transform(_settle.value);
        _dismissOffset.value = _settleFrom * (1 - t);
      });
    unawaited(_stage(_current));
  }

  @override
  void dispose() {
    _disposed = true;
    _pages.dispose();
    _settle.dispose();
    _dismissOffset.dispose();
    super.dispose();
  }

  /// Puts [message]'s attachment on disk, once.
  ///
  /// Returns null when it could not be fetched; the reason is in [_failures] and
  /// on screen by the time this resolves.
  Future<File?> _stage(WeftMessage message) {
    final existing = _staged[message.eventId];
    if (existing != null) return Future.value(existing);
    if (_failures.containsKey(message.eventId)) return Future.value();
    return _fetching[message.eventId] ??= _fetch(message);
  }

  Future<File?> _fetch(WeftMessage message) async {
    try {
      final store = ref.read(mediaFileStoreProvider);
      final repository = ref.read(chatRepositoryProvider);
      final file = await store.stage(
        message,
        repository: repository,
        // Leaving the viewer abandons the download. A user who backs out of
        // a 200 MB video has said what they want, and finishing it anyway
        // spends their data on a file nothing will open.
        shouldContinue: () async => !_disposed,
      );
      if (_disposed) return null;
      setState(() => _staged[message.eventId] = file);
      return file;
    } on MediaUnavailableException {
      if (!_disposed) {
        _checkMissing(message);
        setState(
          () => _failures[message.eventId] = context.l10n.mediaDownloadFailed,
        );
      }
      return null;
    } on Object catch (error) {
      // Deliberately Object: a cancelled download throws, and so does a full
      // disk, and neither should take the viewer down with it.
      debugPrint('weft: staging ${message.eventId} failed: $error');
      if (!_disposed) {
        _checkMissing(message);
        // The reason rides along. "Could not be downloaded" with nothing after
        // it turns every distinct failure — an expired link, a 401, a full
        // disk — into the same unreportable sentence.
        setState(
          () => _failures[message.eventId] =
              '${context.l10n.mediaDownloadFailed}\n$error',
        );
      }
      return null;
    } finally {
      // The removed value is the future this call is already inside, so there
      // is nothing to wait for — only the key needed clearing.
      _fetching.remove(message.eventId)?.ignore();
    }
  }

  /// Finds out whether the server no longer has the file; the page then offers
  /// to load it from the messenger. Never asks for it here: a page comes up by
  /// swiping too, and asking can mean the user's phone.
  void _checkMissing(WeftMessage message) =>
      unawaited(ref.read(mediaRecoveryProvider.notifier).check(message));

  /// The file is back: fetch it like any other.
  void _fetchRecovered(WeftMessage message) {
    if (_failures.remove(message.eventId) == null) return;
    setState(() {});
    unawaited(_stage(message));
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final message = _current;
    final file = await _stage(message);
    if (file == null || !mounted) return;

    final exporter = ref.read(mediaExporterProvider);
    try {
      final mimeType = stagedMimeType(file);
      final path = await exporter.save(
        file,
        suggestedName: attachmentFileName(message, mimeType: mimeType),
        mimeType: mimeType,
      );
      // Null is the user cancelling the dialog, which is not an outcome worth
      // reporting back to them.
      if (path != null) _report(l10n.mediaSavedTo(path));
    } on Object catch (error) {
      final reason = saveFailureOf(error, staging: false);
      debugPrint(saveFailureLogLine(error, reason));
      _report(mediaSaveFailureText(l10n, reason));
    }
  }

  Future<void> _share(Rect? origin) async {
    final l10n = context.l10n;
    final message = _current;
    final file = await _stage(message);
    if (file == null || !mounted) return;

    try {
      await ref
          .read(mediaExporterProvider)
          .share(file, mimeType: stagedMimeType(file), origin: origin);
    } on Object catch (error) {
      debugPrint('weft: sharing ${message.eventId} failed: $error');
      _report(l10n.mediaShareFailed);
    }
  }

  /// Moves the current item into a window of its own and gets out of the
  /// way: the point of the window is the chat behind this screen.
  Future<void> _openInWindow() async {
    final l10n = context.l10n;
    final message = _current;
    final file = await _stage(message);
    if (file == null || !mounted) return;
    final navigator = Navigator.of(context);
    try {
      await ref
          .read(mediaWindowsProvider)
          .open(
            mediaWindowRequest(l10n, message, file),
            owner: widget.windowOwner,
          );
      if (mounted) navigator.pop();
    } on Object catch (error) {
      debugPrint('weft: media window for ${message.eventId} failed: $error');
      _report(l10n.mediaWindowFailed);
    }
  }

  /// Asks Sennit AI's vision model about the picture on screen. Only on the
  /// user's tap, and only this one picture leaves the device.
  Future<void> _askAi(ImageTask task) async {
    final message = _current;
    final file = await _stage(message);
    final stores = _stores();
    if (file == null || stores == null || !mounted) return;
    final vision = ref.read(visionEndpointProvider);
    if (vision == null) return;
    final language = Localizations.localeOf(context).languageCode;
    await showImageAiSheet(
      context,
      file: file,
      task: task,
      ask: (bytes, mimeType) => describeImage(
        baseUrl: vision.baseUrl,
        model: vision.model,
        apiKey: llmApiKeyOf(stores),
        bytes: bytes,
        mimeType: mimeType,
        task: task,
        language: language,
      ),
    );
  }

  /// The stores, or null before they open (and in tests without them).
  WeftStores? _stores() {
    try {
      return ref.read(storesProvider);
    } on Object catch (_) {
      return null;
    }
  }

  void _report(String message) {
    if (!mounted) return;
    // Save and Share report themselves *only* here, and a bare `SnackBar` sets
    // no live region and is gone in four seconds — so "Could not save this
    // file" reached a reader who happened to be elsewhere in the tree as
    // silence, and then as nothing to navigate back to.
    showWeftMessage(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final message = _current;
    final caption = attachmentCaption(message);
    final exporter = ref.watch(mediaExporterProvider);
    final windows = ref.watch(mediaWindowsProvider);
    final busy = _fetching.containsKey(message.eventId);
    // A message that is gone has nothing left to answer or pass on.
    final actions =
        widget.actions == null || widget.actions!.isEmpty || message.redacted
        ? null
        : widget.actions;
    final canAskAi =
        message.kind == MessageKind.image &&
        ref.watch(visionEndpointProvider) != null &&
        !ref.watch(
          aiFeatureSwitchedOffProvider(AiFeatureSwitch.imageDescriptions),
        ) &&
        !_failures.containsKey(message.eventId);

    final appBar = WeftAppBar(
      backgroundColor: Colors.black.withValues(alpha: 0.35),
      elevation: 0,
      foregroundColor: Colors.white,
      title: _ViewerTitle(message: message),
      actions: [
        if (busy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                // A live region, because this spinner is the only sign that
                // Save is waiting on a download rather than ignoring the tap.
                child: Semantics(
                  liveRegion: true,
                  label: context.l10n.mediaDownloadingLabel,
                  child: const CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        if (windows.supported &&
            opensInWindow(message) &&
            !_failures.containsKey(message.eventId))
          IconButton(
            tooltip: context.l10n.mediaOpenInWindow,
            icon: const Icon(Icons.open_in_new_rounded),
            onPressed: _openInWindow,
          ),
        if (canAskAi)
          WeftMenuButton<ImageTask>(
            key: const ValueKey('media-ask-ai'),
            tooltip: context.l10n.imageAiMenu,
            icon: const Icon(Icons.auto_awesome_outlined),
            onSelected: (task) => unawaited(_askAi(task)),
            groups: (context) => [
              [
                WeftMenuEntry(
                  value: ImageTask.describe,
                  icon: Icons.image_search_rounded,
                  label: context.l10n.imageAiDescribe,
                ),
                WeftMenuEntry(
                  value: ImageTask.readText,
                  icon: Icons.document_scanner_outlined,
                  label: context.l10n.imageAiReadText,
                ),
              ],
            ],
          ),
        if (exporter.canSave)
          IconButton(
            tooltip: context.l10n.commonSave,
            icon: const Icon(Icons.download_rounded),
            onPressed: _save,
          ),
        // `Builder` so the rect below is the button's own, not the Scaffold's:
        // it anchors the share popover on iPad and macOS, and the whole-screen
        // rect puts it in the middle with nothing to point at.
        Builder(
          builder: (context) => IconButton(
            tooltip: context.l10n.commonShare,
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: () => _share(_originOf(context)),
          ),
        ),
        const SizedBox(width: WeftSpace.xs),
      ],
    );

    return Scaffold(
      // The black is drawn in the body, so a swipe can thin it out.
      backgroundColor: Colors.transparent,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: appBar.preferredSize,
        child: _FadeWithSwipe(
          offset: _dismissOffset,
          progress: _dismissProgress,
          child: appBar,
        ),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: ValueListenableBuilder<double>(
              valueListenable: _dismissOffset,
              builder: (context, offset, _) => ColoredBox(
                color: Colors.black.withValues(
                  alpha: 1 - _dismissProgress(offset),
                ),
              ),
            ),
          ),
          PageView.builder(
            controller: _pages,
            itemCount: widget.items.length,
            physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
            // Nothing is fetched for a page until it is the page: a
            // conversation with eighty photos in it would otherwise start
            // pulling neighbours the moment the viewer opened.
            onPageChanged: (index) {
              setState(() {
                _index = index;
                // Every page opens at fit.
                _zoomed = false;
              });
              // A swipe replaces the whole screen and says nothing. Position
              // first, because "4 of 9" is the fact a swipe is asking about;
              // the app bar's title node carries who and when for anyone who
              // navigates up to it.
              announce(
                context,
                semanticsSentence([
                  context.l10n.mediaPosition(index + 1, widget.items.length),
                  mediaLabel(context.l10n, widget.items[index]),
                ]),
              );
              unawaited(_stage(widget.items[index]));
            },
            itemBuilder: (context, index) {
              final item = widget.items[index];
              return _MediaPage(
                message: item,
                file: _staged[item.eventId],
                failure: _failures[item.eventId],
                onRecovered: () => _fetchRecovered(item),
                onZoomChanged: (zoomed) {
                  if (index == _index && zoomed != _zoomed) {
                    setState(() => _zoomed = zoomed);
                  }
                },
                onEdgeSwipe: _pagePast,
                swipe: _SwipeToClose(
                  offset: _dismissOffset,
                  onDrag: _dismissDrag,
                  onEnd: _dismissEnd,
                  onCancel: _dismissCancel,
                ),
              );
            },
          ),
          if (caption != null || actions != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _FadeWithSwipe(
                offset: _dismissOffset,
                progress: _dismissProgress,
                child: _CaptionBar(
                  caption: caption,
                  actions: actions == null
                      ? null
                      : _ActionRow(message: message, actions: actions),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Turns the page after a zoomed picture was dragged on past its edge.
  ///
  /// [towardsRight] is the finger's direction on screen. A right-to-left
  /// gallery runs the other way, so the same drag that goes back in English
  /// goes forward in Arabic.
  void _pagePast({required bool towardsRight}) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final forward = towardsRight == rtl;
    final target = _index + (forward ? 1 : -1);
    if (target < 0 || target >= widget.items.length) return;
    unawaited(
      _pages.animateToPage(
        target,
        duration: WeftMotion.normal,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _dismissDrag(double dy) {
    _settle.stop();
    _dismissOffset.value += dy;
  }

  /// Closes the viewer when the swipe went far enough or was a flick in the
  /// direction it went; springs the photo back otherwise.
  void _dismissEnd(double velocity) {
    final offset = _dismissOffset.value;
    final flicked =
        velocity.abs() >= _dismissVelocity &&
        velocity.sign == offset.sign &&
        offset != 0;
    if (offset.abs() >= _dismissDistance || flicked) {
      // The hero flies home from where the photo was let go, and the rest of
      // the page fades out with the route.
      unawaited(Navigator.of(context).maybePop());
      return;
    }
    _dismissCancel();
  }

  void _dismissCancel() {
    if (_dismissOffset.value == 0) return;
    final duration = context.motion.normal;
    if (duration == Duration.zero) {
      _dismissOffset.value = 0;
      return;
    }
    _settleFrom = _dismissOffset.value;
    _settle.duration = duration;
    unawaited(_settle.forward(from: 0));
  }

  /// How far along a swipe is towards closing, from 0 at rest to 1 at the
  /// distance that closes the viewer.
  double _dismissProgress(double offset) =>
      (offset.abs() / (_dismissDistance * 2)).clamp(0.0, 1.0);

  /// The global rect of [context]'s box, or null before it has been laid out.
  static Rect? _originOf(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }
}

/// What this item is, for a reader who cannot see it.
///
/// Kind, sender and caption in that order: on a black screen holding one
/// picture, "Photo" is the first thing there is to say and the caption is the
/// only thing that describes *this* photo rather than any photo.
String mediaLabel(AppL10n l10n, WeftMessage message) => semanticsSentence([
  l10n.messageKind(message.kind),
  message.isOwn ? l10n.mediaFromYou : l10n.mediaFromSender(message.senderName),
  attachmentCaption(message),
]);

/// Who sent it and when, in the app bar.
class _ViewerTitle extends StatelessWidget {
  const _ViewerTitle({required this.message});

  final WeftMessage message;

  @override
  Widget build(BuildContext context) {
    // One node: a name and a date read as two nodes are two stops on the way
    // out of the app bar, and neither half is useful without the other.
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message.isOwn ? context.l10n.commonYou : message.senderName,
            style: context.text.titleSmall?.copyWith(
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            DateFormat.yMMMd().addClock().format(message.timestamp),
            style: context.text.labelSmall?.copyWith(color: Colors.white70),
          ),
        ],
      ),
    );
  }
}

/// The caption, over the picture rather than beside it.
///
/// A scrim behind it because a caption is white text and the thing under it is
/// whatever the sender photographed — over a snow scene, unscrimmed text is
/// simply gone.
class _CaptionBar extends StatelessWidget {
  const _CaptionBar({this.caption, this.actions});

  final String? caption;

  /// Below the caption, on the same scrim: the row of verbs for this item.
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(WeftSpace.lg),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.75)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (caption case final caption?)
              // Excluded rather than labelled: the caption is already the
              // tail of the picture's own label, and a second node over the
              // photo saying the same words is the duplicate this replaces.
              ExcludeSemantics(
                child: Text(
                  caption,
                  style: context.text.bodyMedium?.copyWith(color: Colors.white),
                ),
              ),
            if (caption != null && actions != null)
              const SizedBox(height: WeftSpace.sm),
            ?actions,
          ],
        ),
      ),
    );
  }
}

/// Reply, react and forward for the item on screen, in the order the bubble's
/// own menu puts them.
class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.message, required this.actions});

  final WeftMessage message;
  final MediaViewerActions actions;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onReply = actions.onReply;
    final onReact = actions.onReact;
    final onForward = actions.onForward;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        if (onReply != null)
          IconButton(
            key: const ValueKey('media-reply'),
            tooltip: l10n.messageActionReply,
            color: Colors.white,
            icon: const Icon(Icons.reply_rounded),
            onPressed: () {
              // Closed first: the reply is typed in the composer underneath.
              Navigator.of(context).pop();
              onReply(message);
            },
          ),
        if (onReact != null)
          IconButton(
            key: const ValueKey('media-react'),
            tooltip: l10n.reactionAdd,
            color: Colors.white,
            icon: const Icon(Icons.add_reaction_outlined),
            onPressed: () => onReact(message),
          ),
        if (onForward != null)
          IconButton(
            key: const ValueKey('media-forward'),
            tooltip: l10n.messageActionForward,
            color: Colors.white,
            icon: const Icon(Icons.forward_rounded),
            onPressed: () => onForward(message),
          ),
      ],
    );
  }
}

/// One item, full screen.
///
/// The thumbnail is loaded here and the full file is handed down from the
/// viewer, which is what makes the hero land on a picture instead of on a
/// spinner: the bubble's own bytes are already decoded, so the flight ends on
/// something recognisable and the original replaces it a moment later.
class _MediaPage extends ConsumerStatefulWidget {
  const _MediaPage({
    required this.message,
    this.file,
    this.failure,
    required this.onRecovered,
    required this.onZoomChanged,
    required this.onEdgeSwipe,
    this.swipe,
  });

  final WeftMessage message;

  /// Swiping the picture up or down to close the viewer; see [_SwipeToClose].
  final _SwipeToClose? swipe;

  /// See [_ZoomablePicture.onZoomChanged].
  final ValueChanged<bool> onZoomChanged;

  /// See [_ZoomablePicture.onEdgeSwipe].
  final void Function({required bool towardsRight}) onEdgeSwipe;

  /// The staged original, once it is on disk.
  final File? file;

  /// Why there will never be one.
  final String? failure;

  /// The messenger had a file that the server no longer has.
  final VoidCallback onRecovered;

  @override
  ConsumerState<_MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends ConsumerState<_MediaPage> {
  Uint8List? _preview;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPreview());
  }

  Future<void> _loadPreview() async {
    final bytes = await ref
        .read(chatRepositoryProvider)
        .attachmentBytes(widget.message.roomId, widget.message.eventId);
    if (!mounted || bytes == null) return;
    setState(() => _preview = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final failure = widget.failure;
    final file = widget.file;

    final recoveryOf = mediaRecoveryProvider.select(
      (phases) => phases[MediaRecovery.keyOf(message)],
    );
    ref.listen(recoveryOf, (_, phase) {
      if (phase == MediaRecoveryPhase.ready) widget.onRecovered();
    });
    final missing = failure == null ? null : ref.watch(recoveryOf);

    if (missing != null) {
      final recovery = ref.read(mediaRecoveryProvider.notifier);
      final action = missingMediaAction(context.l10n, missing, message.network);
      final route = watchMessengerRoute(ref, message, missing);
      return Semantics(
        liveRegion: true,
        child: _Message(
          icon: missing.canLoad
              ? Icons.cloud_download_outlined
              : Icons.image_not_supported_outlined,
          busy: missing.busy,
          text: missingMediaText(
            context.l10n,
            missing,
            message.network,
            retryAt: recovery.retryAtOf(message),
          ),
          action: action,
          onAction: () => unawaited(recovery.load(message)),
          note: route == null
              ? null
              : messengerReachNote(context.l10n, route, message.timestamp),
          open: route == null
              ? null
              : context.l10n.attachmentOpenIn(route.network.label),
          onOpen: route == null
              ? null
              : () => unawaited(openInMessenger(context, ref, route)),
        ),
      );
    }
    if (failure != null) {
      // The picture the user tapped never arrives and the screen stays black.
      // A live region is the only thing that says why.
      return Semantics(
        liveRegion: true,
        child: _Message(icon: Icons.error_outline_rounded, text: failure),
      );
    }

    // Video only becomes playable once the whole file is down, so until then the
    // page is the poster with the badge the bubble drew — the same picture, in
    // the same place, which is what the hero flight promised.
    if (message.kind == MessageKind.video && file != null) {
      return StagedMediaView(
        file: file,
        kind: message.kind,
        label: mediaLabel(context.l10n, message),
      );
    }

    // A PDF gets read in place instead of a filename on a black screen.
    if (looksLikePdf(message, file: file)) {
      if (file == null) {
        return Center(
          child: Semantics(
            label: context.l10n.mediaDocumentLoading,
            child: const CircularProgressIndicator(color: Colors.white),
          ),
        );
      }
      return StagedMediaView(
        file: file,
        kind: message.kind,
        label: mediaLabel(context.l10n, message),
        isPdf: true,
      );
    }

    if (!kViewableMediaKinds.contains(message.kind)) {
      return _Message(
        icon: Icons.insert_drive_file_rounded,
        text: message.body.isEmpty
            ? context.l10n.messageKindFile
            : message.body,
        detail: message.mediaSizeBytes == null
            ? null
            : context.l10n.fileSize(message.mediaSizeBytes!),
      );
    }

    final image = file != null
        ? Image.file(file, fit: BoxFit.contain)
        : _preview != null
        ? Image.memory(_preview!, fit: BoxFit.contain)
        : null;

    if (image == null) {
      return Center(
        child: Semantics(
          label: context.l10n.mediaKindLoading(
            context.l10n.messageKind(message.kind),
          ),
          child: const CircularProgressIndicator(color: Colors.white),
        ),
      );
    }

    return Semantics(
      image: true,
      container: true,
      // The caption is drawn as an overlay by the viewer above; it belongs to
      // this picture, so it is said as part of it rather than as a second node
      // floating over a picture that had nothing to say for itself.
      label: mediaLabel(context.l10n, message),
      child: _FollowSwipe(
        swipe: widget.swipe,
        child: Hero(
          tag: mediaHeroTag(message),
          child: _ZoomablePicture(
            onZoomChanged: widget.onZoomChanged,
            onEdgeSwipe: widget.onEdgeSwipe,
            swipe: widget.swipe,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.expand(child: image),
                // Still buffering the file: say the video is coming rather than
                // leaving a play badge that does nothing when tapped.
                if (message.kind == MessageKind.video)
                  const SizedBox(
                    width: 44,
                    height: 44,
                    child: CircularProgressIndicator(color: Colors.white),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A swipe up or down on a picture at fit, which closes the viewer.
///
/// The way out of every phone's photo viewer: the back button is at the top
/// of a tall screen, and the thumb that just looked at the photo is at the
/// bottom. The picture follows the finger and the black behind it thins out
/// to the chat, so it is plain before letting go what letting go will do.
class _SwipeToClose {
  const _SwipeToClose({
    required this.offset,
    required this.onDrag,
    required this.onEnd,
    required this.onCancel,
  });

  /// How far the picture has been swiped, which it follows.
  final ValueListenable<double> offset;

  /// The finger moved this far vertically.
  final ValueChanged<double> onDrag;

  /// The finger lifted at this vertical speed, in logical pixels a second.
  final ValueChanged<double> onEnd;

  /// The swipe became something else, such as a pinch.
  final VoidCallback onCancel;
}

/// Moves [child] with a [_SwipeToClose] under way.
///
/// Outside the [Hero], so the flight back to the bubble starts from where
/// the picture was let go rather than jumping back to the middle first.
class _FollowSwipe extends StatelessWidget {
  const _FollowSwipe({required this.swipe, required this.child});

  final _SwipeToClose? swipe;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final swipe = this.swipe;
    if (swipe == null) return child;
    return ValueListenableBuilder<double>(
      valueListenable: swipe.offset,
      child: child,
      builder: (context, offset, child) =>
          Transform.translate(offset: Offset(0, offset), child: child),
    );
  }
}

/// The viewer's bars, fading out as a swipe to close gets under way, so the
/// picture is the one thing left moving.
class _FadeWithSwipe extends StatelessWidget {
  const _FadeWithSwipe({
    required this.offset,
    required this.progress,
    required this.child,
  });

  final ValueListenable<double> offset;
  final double Function(double offset) progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: offset,
    child: child,
    builder: (context, offset, child) => Opacity(
      // Gone by a third of the way: the bars are not what is being moved.
      opacity: (1 - progress(offset) * 3).clamp(0.0, 1.0),
      child: child,
    ),
  );
}

/// A picture that pinches, double-taps and pans, inside a gallery that pages.
///
/// The gallery stops paging while this is zoomed (see [onZoomChanged]), so a
/// drag moves the picture. Dragging on once the picture's edge is reached
/// still turns the page, through [onEdgeSwipe], the way every photo gallery
/// does.
class _ZoomablePicture extends StatefulWidget {
  const _ZoomablePicture({
    required this.child,
    required this.onZoomChanged,
    required this.onEdgeSwipe,
    this.swipe,
  });

  final Widget child;

  /// Where a one-finger drag on the picture at fit goes: it closes the viewer
  /// when it runs up or down. Sideways, the gallery claims it first.
  final _SwipeToClose? swipe;

  /// Called with true once the picture is zoomed in, and false once it is
  /// back at fit.
  final ValueChanged<bool> onZoomChanged;

  /// Called when a one-finger drag on a zoomed picture carried on past its
  /// edge. [towardsRight] is the finger's direction on screen.
  final void Function({required bool towardsRight}) onEdgeSwipe;

  @override
  State<_ZoomablePicture> createState() => _ZoomablePictureState();
}

class _ZoomablePictureState extends State<_ZoomablePicture>
    with SingleTickerProviderStateMixin {
  static const double _maxScale = 5;
  static const double _doubleTapScale = 2.5;

  /// How far a drag has to carry on past the edge before it turns the page;
  /// less, and touching the edge while panning would throw the picture away.
  static const double _edgeOvershoot = 64;

  final TransformationController _transform = TransformationController();
  // Made in initState rather than lazily: a picture never double-tapped would
  // otherwise first build it in dispose, when there is no ticker to be had.
  late final AnimationController _animation;
  Animation<Matrix4>? _tween;

  bool _zoomed = false;
  Offset _doubleTapAt = Offset.zero;

  // The drag under way: whether it began zoomed, with one finger throughout,
  // how far the finger went and how far the picture followed.
  bool _panning = false;
  double _fingerDx = 0;
  double _startDx = 0;

  // A one-finger drag that began at fit, carrying the picture towards closing.
  bool _swiping = false;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(vsync: this, duration: WeftMotion.normal)
      ..addListener(_step);
    _transform.addListener(_reportZoom);
  }

  @override
  void dispose() {
    _animation.dispose();
    _transform.dispose();
    super.dispose();
  }

  double get _scale => _transform.value.getMaxScaleOnAxis();

  void _reportZoom() {
    // A hair over 1, so the last frame of a pinch back to fit counts as fit.
    final zoomed = _scale > 1.01;
    if (zoomed == _zoomed) return;
    _zoomed = zoomed;
    widget.onZoomChanged(zoomed);
  }

  void _step() {
    final tween = _tween;
    if (tween != null) _transform.value = tween.value;
  }

  void _animateTo(Matrix4 target) {
    _tween = Matrix4Tween(
      begin: _transform.value,
      end: target,
    ).animate(CurvedAnimation(parent: _animation, curve: Curves.easeOutCubic));
    unawaited(_animation.forward(from: 0));
  }

  void _toggleZoom() {
    if (_zoomed) {
      _animateTo(Matrix4.identity());
      return;
    }
    // Zoom in on the spot tapped: it stays under the finger.
    const s = _doubleTapScale;
    final at = _doubleTapAt;
    _animateTo(
      Matrix4.diagonal3Values(s, s, 1)
        ..setTranslationRaw(-at.dx * (s - 1), -at.dy * (s - 1), 0),
    );
  }

  void _onStart(ScaleStartDetails details) {
    _animation.stop();
    _panning = _zoomed && details.pointerCount == 1;
    _swiping = widget.swipe != null && !_zoomed && details.pointerCount == 1;
    _fingerDx = 0;
    _startDx = _transform.value.getTranslation().x;
  }

  void _onUpdate(ScaleUpdateDetails details) {
    if (_swiping) {
      // A second finger makes it a pinch, which the picture answers instead.
      if (details.pointerCount != 1 || details.scale != 1) {
        _swiping = false;
        widget.swipe?.onCancel();
      } else {
        widget.swipe?.onDrag(details.focalPointDelta.dy);
      }
      return;
    }
    if (!_panning) return;
    if (details.pointerCount != 1) {
      _panning = false;
      return;
    }
    _fingerDx += details.focalPointDelta.dx;
  }

  void _onEnd(ScaleEndDetails details) {
    if (_swiping) {
      _swiping = false;
      widget.swipe?.onEnd(details.velocity.pixelsPerSecond.dy);
      return;
    }
    if (!_panning) return;
    _panning = false;
    // What the finger moved that the picture did not: the part of the drag
    // spent pushing against an edge.
    final moved = _transform.value.getTranslation().x - _startDx;
    final overshoot = _fingerDx - moved;
    if (overshoot.abs() < _edgeOvershoot) return;
    // Leave this one at fit, so coming back to it starts from the whole
    // picture rather than a corner of it.
    _transform.value = Matrix4.identity();
    widget.onEdgeSwipe(towardsRight: overshoot > 0);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _transform,
        // Panning is only meaningful once zoomed, and `clipBehavior: none`
        // would let a dragged photo spill over the app bar.
        minScale: 1,
        maxScale: _maxScale,
        onInteractionStart: _onStart,
        onInteractionUpdate: _onUpdate,
        onInteractionEnd: _onEnd,
        child: widget.child,
      ),
    );
  }
}

/// A staged attachment, drawn: a video plays, a PDF pages, a picture zooms.
///
/// The part of a viewer page that only needs the file, shared with the
/// window a desktop opens an attachment in — the same controls in both, and
/// the same decoder behind them.
class StagedMediaView extends ConsumerWidget {
  const StagedMediaView({
    super.key,
    required this.file,
    required this.kind,
    required this.label,
    this.isPdf = false,
  });

  final File file;
  final MessageKind kind;

  /// What it is, for a screen reader; see [mediaLabel].
  final String label;
  final bool isPdf;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kind == MessageKind.video) {
      return ref.watch(videoSurfaceProvider)(context, file);
    }
    if (isPdf) {
      return PdfViewer.file(
        file.path,
        params: const PdfViewerParams(backgroundColor: Colors.black),
      );
    }
    return Semantics(
      image: true,
      container: true,
      label: label,
      child: InteractiveViewer(
        minScale: 1,
        maxScale: 5,
        child: SizedBox.expand(child: Image.file(file, fit: BoxFit.contain)),
      ),
    );
  }
}

/// A centred glyph and a line of text, for the states with no picture.
class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.text,
    this.detail,
    this.busy = false,
    this.action,
    this.onAction,
    this.note,
    this.open,
    this.onOpen,
  });

  /// A second button, which opens the messenger, and what it cannot do.
  final String? open;
  final VoidCallback? onOpen;
  final String? note;

  /// A spinner instead of [icon].
  final bool busy;

  /// A button under the text.
  final String? action;
  final VoidCallback? onAction;

  final IconData icon;
  final String text;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final detail = this.detail;
    final action = this.action;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy)
              const CircularProgressIndicator(color: Colors.white)
            else
              Icon(icon, size: 44, color: Colors.white70),
            const SizedBox(height: WeftSpace.md),
            Text(
              text,
              textAlign: TextAlign.center,
              style: context.text.bodyLarge?.copyWith(color: Colors.white),
            ),
            if (detail != null) ...[
              const SizedBox(height: WeftSpace.xxs),
              Text(
                detail,
                style: context.text.bodySmall?.copyWith(color: Colors.white70),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: WeftSpace.md),
              OutlinedButton(
                onPressed: onAction,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white70),
                ),
                child: Text(action),
              ),
            ],
            if (open case final open?) ...[
              const SizedBox(height: WeftSpace.md),
              if (note case final note?)
                Text(
                  note,
                  textAlign: TextAlign.center,
                  style: context.text.bodySmall?.copyWith(
                    color: Colors.white70,
                  ),
                ),
              TextButton.icon(
                key: const ValueKey('open-in-messenger'),
                onPressed: onOpen,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: Text(open),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
