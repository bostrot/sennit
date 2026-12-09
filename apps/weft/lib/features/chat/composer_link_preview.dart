/// The link preview card above the composer, and the decision it sends.
///
/// The sending half of the preview path. A link typed or pasted into the
/// composer is looked up — after a pause in typing, through the same gate,
/// cache and homeserver as a received link — and the card shown above the
/// field is what goes out with the message, in the preview list the bridges
/// read. A bridged network then shows the recipient the card the native app
/// would have.
///
/// Three rules shape it. **The gate is the receiving gate**: off, an excluded
/// network or an encrypted room the user has not opted into means no lookup
/// and no card, exactly as for a link received there. **Dismissing is a
/// decision**: the message goes out with an empty preview list, which bridges
/// and Sennit's own timeline both read as "no card for this one". **Send never
/// waits long**: a lookup still running when the user sends gets a short grace
/// period and is then left behind; the message goes out without a card, as it
/// did before this existed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_richtext/weft_richtext.dart';

import '../../app/localisation.dart';
import 'link_preview_card.dart';

/// What the composer's preview is doing, and what it will send.
///
/// Holds no providers: the lookup and the gate are handed in as functions, so
/// the timing — the debounce, the grace period at send, a lookup answering for
/// a link that has since been edited away — is tested with fixtures.
class ComposerLinkPreviewController extends ChangeNotifier {
  ComposerLinkPreviewController({
    required this.lookup,
    required this.allowed,
    this.debounce = const Duration(milliseconds: 600),
    this.sendGrace = const Duration(seconds: 2),
  });

  /// The preview for a url, through the app's gate, cache and homeserver.
  final Future<LinkPreview?> Function(String url) lookup;

  /// Whether a link typed here may be looked up right now.
  final bool Function() allowed;

  /// The pause in typing before a link is looked up, so a url typed one
  /// character at a time is one request and not twenty.
  final Duration debounce;

  /// How long a send waits for a lookup still running.
  final Duration sendGrace;

  String? _url;
  LinkPreview? _preview;
  Future<LinkPreview?>? _pending;
  Timer? _timer;
  final Set<String> _dismissed = {};

  // An edited message's preview, kept for as long as its link is still there.
  String? _keptUrl;
  List<Map<String, Object?>>? _keptEntries;
  LinkPreview? _keptPreview;

  /// The link the card is about, or null.
  String? get url => _url;

  /// The card to show above the composer, or null for none.
  LinkPreview? get preview {
    final url = _url;
    if (url == null || _dismissed.contains(url)) return null;
    if (url == _keptUrl && _keptEntries != null) return _keptPreview;
    return _preview;
  }

  /// Whether a lookup for the current link is waiting or running.
  bool get loading =>
      _url != null && preview == null && (_timer != null || _pending != null);

  /// Follows the composer's text.
  void textChanged(String text) {
    final next = firstPreviewableUrlInDraft(text);
    if (next == _url) return;
    _url = next;
    _preview = null;
    _pending = null;
    _timer?.cancel();
    _timer = null;
    if (next != null && _needsLookup(next)) {
      _timer = Timer(debounce, () {
        _timer = null;
        _start(next);
      });
    }
    notifyListeners();
  }

  /// Starts editing [message], whose words are now [text].
  ///
  /// The preview the message went out with stays for as long as its link
  /// does: re-sent verbatim, so an encrypted image the card cannot draw still
  /// reaches the other side. A message that went out with its card dismissed
  /// stays dismissed. A changed link is looked up like any typed one.
  void startEdit(WeftMessage message, String text) {
    reset();
    final entries = message.bridgedLinkPreviews;
    final url = firstPreviewableUrlInDraft(text);
    if (entries != null && url != null) {
      if (entries.isEmpty) {
        _dismissed.add(url);
      } else {
        _keptUrl = url;
        _keptEntries = entries;
        _keptPreview = embeddedLinkPreview(entries, firstUrl: url);
      }
    }
    textChanged(text);
  }

  /// The user closed the card: this link goes out without one.
  void dismiss() {
    final url = _url;
    if (url == null) return;
    _dismissed.add(url);
    _timer?.cancel();
    _timer = null;
    notifyListeners();
  }

  /// Forgets everything — after a send, a cancelled edit, a chat switch.
  void reset() {
    _timer?.cancel();
    _timer = null;
    _url = null;
    _preview = null;
    _pending = null;
    _dismissed.clear();
    _keptUrl = null;
    _keptEntries = null;
    _keptPreview = null;
    notifyListeners();
  }

  /// What to send with [text]: a preview, an explicit "none", or null for
  /// no decision — the message then carries no preview key at all.
  ///
  /// Waits for a running lookup no longer than [sendGrace].
  Future<OutgoingLinkPreview?> decisionFor(String text) async {
    final url = firstPreviewableUrlInDraft(text);
    if (url == null) return null;
    if (_dismissed.contains(url)) return const NoLinkPreview();
    if (url == _keptUrl && _keptEntries != null) {
      return KeepLinkPreview(_keptEntries!);
    }
    if (!allowed()) return null;
    if (url == _url && _preview != null) return AttachLinkPreview(_preview!);

    // Sent before the pause in typing was over, or before the answer came:
    // ask now and give it the grace period.
    var pending = url == _url ? _pending : null;
    if (pending == null) {
      _timer?.cancel();
      _timer = null;
      pending = _guarded(url);
    }
    try {
      final found = await pending.timeout(sendGrace);
      return found != null && found.hasContent
          ? AttachLinkPreview(found)
          : null;
    } on TimeoutException {
      return null;
    }
  }

  bool _needsLookup(String url) =>
      !_dismissed.contains(url) &&
      !(url == _keptUrl && _keptEntries != null) &&
      allowed();

  void _start(String url) {
    final pending = _pending = _guarded(url);
    notifyListeners();
    unawaited(
      pending.then((found) {
        // The text moved on while the homeserver was answering, or the
        // conversation was closed.
        if (_disposed || _url != url || !identical(_pending, pending)) return;
        _pending = null;
        _preview = found != null && found.hasContent ? found : null;
        notifyListeners();
      }),
    );
  }

  Future<LinkPreview?> _guarded(String url) async {
    try {
      return await lookup(url);
    } on Object catch (_) {
      return null;
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// The card above the composer, with a button that removes it.
class ComposerLinkPreviewBar extends StatelessWidget {
  const ComposerLinkPreviewBar({
    super.key,
    required this.controller,
    required this.network,
  });

  final ComposerLinkPreviewController controller;

  /// The network the message goes out on, whose colour the card's rule takes.
  final ChatNetwork network;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final preview = controller.preview;
        return AnimatedSize(
          duration: context.motion.normal,
          curve: WeftMotion.enter,
          alignment: AlignmentDirectional.bottomStart,
          child: preview == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    WeftSpace.sm,
                    0,
                    WeftSpace.xs,
                    WeftSpace.xs,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: LinkPreviewCardBody(
                            preview: preview,
                            own: false,
                            network: network,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: context.l10n.composerLinkPreviewRemove,
                        icon: const Icon(Icons.close),
                        onPressed: controller.dismiss,
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}
