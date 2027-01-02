import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import '../../app/localisation.dart';

import '../../app/providers.dart';
import '../../app/settings_paths.dart';
import '../../data/story_reply_transport.dart';
import '../../services/attachments/media_store.dart';
import '../../services/attachments/video_surface.dart';
import '../../services/status/status_feed.dart';

/// Full-screen pager through everyone's stories, starting at
/// [initialIndex].
///
/// Tap the trailing half for the next story, the leading half for the
/// previous one; hold to pause; swipe sideways for the next person and down to
/// close — the grammar every story viewer shares.
class StatusViewer extends ConsumerStatefulWidget {
  const StatusViewer({super.key, required this.entries, this.initialIndex = 0});

  final List<StatusEntry> entries;
  final int initialIndex;

  @override
  ConsumerState<StatusViewer> createState() => _StatusViewerState();
}

class _StatusViewerState extends ConsumerState<StatusViewer> {
  late final PageController _people = PageController(
    initialPage: widget.initialIndex,
  );
  late int _current = widget.initialIndex;

  @override
  void dispose() {
    _people.dispose();
    super.dispose();
  }

  void _toPerson(int index) {
    if (index < 0 || index >= widget.entries.length) {
      Navigator.of(context).maybePop();
      return;
    }
    _people.animateToPage(
      index,
      duration: WeftMotion.fast,
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        // Swipe down to close, as on every network with stories.
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) > 300) {
            Navigator.of(context).maybePop();
          }
        },
        child: PageView.builder(
          controller: _people,
          onPageChanged: (index) => setState(() => _current = index),
          itemCount: widget.entries.length,
          itemBuilder: (context, index) => _PersonStories(
            key: ValueKey(widget.entries[index].key),
            entry: widget.entries[index],
            active: index == _current,
            onNextPerson: () => _toPerson(index + 1),
            onPreviousPerson: () => _toPerson(index - 1),
          ),
        ),
      ),
    );
  }
}

/// One person's stories: the progress dashes, the page on screen and the
/// reply box.
class _PersonStories extends ConsumerStatefulWidget {
  const _PersonStories({
    super.key,
    required this.entry,
    required this.active,
    required this.onNextPerson,
    required this.onPreviousPerson,
  });

  final StatusEntry entry;

  /// Whether this person is the page on screen. Only that one plays.
  final bool active;

  final VoidCallback onNextPerson;
  final VoidCallback onPreviousPerson;

  @override
  ConsumerState<_PersonStories> createState() => _PersonStoriesState();
}

class _PersonStoriesState extends ConsumerState<_PersonStories>
    with SingleTickerProviderStateMixin {
  /// How long an image or text story stays before the pager moves on.
  static const Duration _dwell = Duration(seconds: 6);

  late int _index = widget.entry.firstUnseen;
  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _dwell,
  )..addStatusListener(_onProgress);

  /// Held by a finger, by the reply box having focus, or by not being on
  /// screen. A video listens to it too.
  final ValueNotifier<bool> _paused = ValueNotifier(false);
  bool _held = false;

  final TextEditingController _reply = TextEditingController();
  final FocusNode _replyFocus = FocusNode();
  bool _sending = false;

  WeftMessage get _story => widget.entry.messages[_index];
  bool get _isVideo => _story.kind == MessageKind.video;

  @override
  void initState() {
    super.initState();
    _replyFocus.addListener(_syncPause);
    _show(_index);
  }

  @override
  void didUpdateWidget(_PersonStories oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _show(_index);
      } else {
        _replyFocus.unfocus();
        _syncPause();
      }
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    _paused.dispose();
    _reply.dispose();
    _replyFocus.dispose();
    super.dispose();
  }

  /// Puts story [index] on screen, restarts its clock and records it as
  /// watched.
  void _show(int index) {
    setState(() => _index = index);
    _progress.value = 0;
    if (!widget.active) {
      _syncPause();
      return;
    }
    // After the frame: this runs while the tree builds, and a provider must
    // not change under a build.
    final eventId = _story.eventId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(seenStoriesProvider.notifier).markSeen(eventId);
    });
    _syncPause();
  }

  void _syncPause() {
    final paused = _held || _replyFocus.hasFocus || !widget.active;
    _paused.value = paused;
    // A video moves on when the clip ends, not on a clock that would cut it
    // off mid-sentence; its dash fills when it does.
    if (paused || _isVideo) {
      _progress.stop();
    } else {
      _progress.forward();
    }
  }

  void _onProgress(AnimationStatus status) {
    if (status == AnimationStatus.completed) _step(1);
  }

  void _onVideoFinished(String eventId) {
    if (mounted && widget.active && eventId == _story.eventId) _step(1);
  }

  void _step(int direction) {
    final next = _index + direction;
    if (next < 0) {
      widget.onPreviousPerson();
      return;
    }
    if (next >= widget.entry.messages.length) {
      widget.onNextPerson();
      return;
    }
    _show(next);
  }

  void _hold(bool held) {
    _held = held;
    _syncPause();
  }

  Future<void> _mute() async {
    _hold(true);
    final mute = await showWeftPanel<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.visibility_off_outlined),
          title: Text(context.l10n.statusHideSender(widget.entry.senderName)),
          subtitle: Text(
            context.l10n.statusHideSubtitle(
              SettingsPaths.statuses(context.l10n),
            ),
          ),
          onTap: () => Navigator.of(context).pop(true),
        ),
      ),
    );
    if (!mounted) return;
    if (mute != true) {
      _hold(false);
      return;
    }
    ref
        .read(hiddenStatusSendersProvider.notifier)
        .hideAll(widget.entry.senderIds);
    widget.onNextPerson();
  }

  Future<void> _sendReply() async {
    final chatId = widget.entry.chatId;
    final body = _reply.text.trim();
    if (chatId == null || body.isEmpty || _sending) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = context.l10n;
    setState(() => _sending = true);
    try {
      await sendStoryReply(
        ref.read(chatRepositoryProvider),
        chatId,
        body,
        story: _story,
      );
      _reply.clear();
      _replyFocus.unfocus();
      messenger?.showSnackBar(SnackBar(content: Text(l10n.storyReplySent)));
    } on Object catch (error) {
      debugPrint('weft: story reply failed: $error');
      messenger?.showSnackBar(SnackBar(content: Text(l10n.storyReplyFailed)));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final messages = entry.messages;
    final story = _story;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final l10n = context.l10n;

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: Semantics(
                    // The tap halves are invisible; a screen reader gets the
                    // two moves as actions on the story itself.
                    customSemanticsActions: {
                      CustomSemanticsAction(label: l10n.storyNext): () =>
                          _step(1),
                      CustomSemanticsAction(label: l10n.storyPrevious): () =>
                          _step(-1),
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (details) {
                        final width = MediaQuery.sizeOf(context).width;
                        final trailing = details.globalPosition.dx > width / 2;
                        _step(trailing != rtl ? 1 : -1);
                      },
                      onLongPressStart: (_) => _hold(true),
                      onLongPressEnd: (_) => _hold(false),
                      onLongPressCancel: () => _hold(false),
                      child: _StatusPage(
                        key: ValueKey(story.eventId),
                        message: story,
                        paused: _paused,
                        onVideoFinished: () => _onVideoFinished(story.eventId),
                      ),
                    ),
                  ),
                ),
                // Progress dashes + who and when, over the content.
                Positioned(
                  top: WeftSpace.sm,
                  left: WeftSpace.md,
                  right: WeftSpace.md,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          for (var i = 0; i < messages.length; i++)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 1.5,
                                ),
                                child: ClipRRect(
                                  borderRadius: WeftRadius.pill,
                                  child: i == _index
                                      ? AnimatedBuilder(
                                          animation: _progress,
                                          builder: (context, _) =>
                                              LinearProgressIndicator(
                                                value: _progress.value,
                                                minHeight: 3,
                                                color: Colors.white,
                                                backgroundColor: Colors.white38,
                                              ),
                                        )
                                      : Container(
                                          height: 3,
                                          color: i < _index
                                              ? Colors.white
                                              : Colors.white38,
                                        ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: WeftSpace.sm),
                      Row(
                        children: [
                          NetworkGlyph(network: story.network, size: 14),
                          const SizedBox(width: WeftSpace.sm),
                          Expanded(
                            child: Text(
                              l10n.statusViewerCaption(
                                entry.senderName,
                                clockFormat().format(story.timestamp),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: l10n.commonMore,
                            icon: const Icon(
                              Icons.more_vert_rounded,
                              color: Colors.white,
                            ),
                            onPressed: _mute,
                          ),
                          IconButton(
                            tooltip: l10n.commonClose,
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white,
                            ),
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // A reply goes to the person's own conversation on the network the
          // story came from. No conversation, no box: there is nowhere to send.
          if (entry.chatId != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.md,
                WeftSpace.sm,
                WeftSpace.sm,
                WeftSpace.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _reply,
                      textCapitalization: TextCapitalization.sentences,
                      focusNode: _replyFocus,
                      enabled: !_sending,
                      textInputAction: TextInputAction.send,
                      inputFormatters: const [TabMovesFocusFormatter()],
                      onSubmitted: (_) => _sendReply(),
                      style: const TextStyle(color: Colors.white),
                      cursorColor: Colors.white,
                      decoration: InputDecoration(
                        hintText: l10n.storyReplyHint(entry.senderName),
                        hintStyle: const TextStyle(color: Colors.white70),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.md,
                          vertical: WeftSpace.sm,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: WeftRadius.pill,
                          borderSide: const BorderSide(color: Colors.white54),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: WeftRadius.pill,
                          borderSide: const BorderSide(color: Colors.white),
                        ),
                        disabledBorder: OutlineInputBorder(
                          borderRadius: WeftRadius.pill,
                          borderSide: const BorderSide(color: Colors.white24),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.commonSend,
                    icon: const Icon(Icons.send_rounded, color: Colors.white),
                    onPressed: _sending ? null : _sendReply,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _StatusPage extends ConsumerStatefulWidget {
  const _StatusPage({
    super.key,
    required this.message,
    required this.paused,
    required this.onVideoFinished,
  });

  final WeftMessage message;

  /// Whether the story is held; a video pauses with it.
  final ValueNotifier<bool> paused;

  /// Tells the pager this page's clip has played to the end.
  final VoidCallback onVideoFinished;

  @override
  ConsumerState<_StatusPage> createState() => _StatusPageState();
}

class _StatusPageState extends ConsumerState<_StatusPage> {
  Uint8List? _bytes;
  File? _video;
  bool _failed = false;

  bool get _isVideo => widget.message.kind == MessageKind.video;

  bool get _isMedia =>
      widget.message.kind == MessageKind.image ||
      _isVideo ||
      widget.message.attachmentUrl != null;

  @override
  void initState() {
    super.initState();
    if (_isMedia) _load();
  }

  Future<void> _load() async {
    // A video is a file for the player, not bytes for an image decoder —
    // feeding it to Image.memory is exactly the "Invalid image data" that
    // used to sit where the story should play.
    if (_isVideo) {
      try {
        final file = await ref
            .read(mediaFileStoreProvider)
            .stage(
              widget.message,
              repository: ref.read(chatRepositoryProvider),
              shouldContinue: () async => mounted,
            );
        if (mounted) setState(() => _video = file);
      } on Object catch (error) {
        debugPrint('weft: status video failed: $error');
        if (mounted) setState(() => _failed = true);
      }
      return;
    }

    final bytes = await ref
        .read(chatRepositoryProvider)
        .attachmentBytes(widget.message.roomId, widget.message.eventId);
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _failed = bytes == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_isMedia) {
      // A text story gets the coloured-card treatment it has on the network.
      return Container(
        color: const Color(0xFF075E54),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(WeftSpace.xl),
        child: Text(
          widget.message.body,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 26,
            fontWeight: FontWeight.w600,
            height: 1.3,
          ),
        ),
      );
    }

    if (_failed) {
      return Center(
        child: Text(
          context.l10n.statusLoadFailed,
          style: const TextStyle(color: Colors.white70),
        ),
      );
    }
    if (_isVideo) {
      final video = _video;
      if (video == null) {
        return const Center(
          child: CircularProgressIndicator(color: Colors.white),
        );
      }
      return ref.watch(storyVideoSurfaceProvider)(
        context,
        video,
        widget.onVideoFinished,
        widget.paused,
      );
    }
    final bytes = _bytes;
    if (bytes == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    return Center(child: Image.memory(bytes, fit: BoxFit.contain));
  }
}
