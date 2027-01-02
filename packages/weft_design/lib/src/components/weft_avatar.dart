import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/foundation.dart' show Uint8List, mapEquals;
import 'package:flutter/material.dart';
import 'package:weft_domain/weft_domain.dart';

import '../designs/design_tokens.dart';
import '../ground.dart';
import '../motion_gate.dart';
import '../semantics.dart';
import '../strings.dart';
import '../theme.dart';
import '../todo_colors.dart';
import 'network_glyph.dart';

/// The corner of a squircle avatar, as a share of its size.
const double kWeftSquircleRadius = 0.35;

/// Where avatar pictures come from when not straight from the network.
///
/// Sennit Web sets this: the browser has no homeserver credentials, so it asks
/// the phone for each picture over the encrypted link instead. Null — the
/// default everywhere else — means a [NetworkImage] with the given headers.
ImageProvider Function(String url)? weftAvatarImageOverride;

/// The picture behind an avatar [url].
///
/// A `data:` url is a picture the user chose themselves and is decoded in
/// place, before [weftAvatarImageOverride]: there is nothing to fetch. One
/// [MemoryImage] per url, kept, because a fresh one per build is a fresh image
/// cache key per build and the picture would be decoded again every frame.
///
/// A `file://` url is a photo from the phone's own address book, written to
/// the app's storage; everything else is fetched.
ImageProvider weftAvatarImage(String url, {Map<String, String>? headers}) {
  if (url.startsWith('data:')) {
    final cached = _inlineAvatars.remove(url);
    final image = cached ?? MemoryImage(_inlineBytes(url));
    _inlineAvatars[url] = image;
    if (_inlineAvatars.length > 64) {
      _inlineAvatars.remove(_inlineAvatars.keys.first);
    }
    return image;
  }
  if (url.startsWith('file://') && weftAvatarImageOverride == null) {
    return FileImage(File.fromUri(Uri.parse(url)));
  }
  return weftAvatarImageOverride?.call(url) ??
      NetworkImage(url, headers: headers);
}

final Map<String, MemoryImage> _inlineAvatars = {};

Uint8List _inlineBytes(String url) {
  try {
    return UriData.parse(url).contentAsBytes();
  } on FormatException {
    // Undecodable: the image fails, and the initials underneath stay.
    return Uint8List(0);
  }
}

/// Avatar for a contact or chat.
///
/// Three states matter, and each is visually distinct at a glance:
/// a plain chat shows a single network badge; a **merged** chat shows a
/// gradient ring built from its networks' colours; a group shows neither.
class WeftAvatar extends StatelessWidget {
  const WeftAvatar({
    super.key,
    required this.label,
    this.imageUrl,
    this.imageHeaders,
    this.size = 48,
    this.networks = const [],
    this.showNetworkBadge = true,
    this.online = false,
    this.semanticsLabel,
    this.shape,
    this.fill,
    this.ink,
    this.badgeShare = 0.36,
    this.bridge,
  });

  /// The bridge the badge stands for when Weft has no network for it; its
  /// picture is asked for with [imageHeaders].
  final BridgeIdentity? bridge;

  /// The network badge's size, as a share of [size]. More for a small avatar
  /// whose badge is the only thing naming the network.
  final double badgeShare;

  /// The colours behind and of the initials, on a card whose own colour the
  /// person's would clash with. Null for the person's.
  final Color? fill;
  final Color? ink;

  /// Instead of the design's own, where a picture sits inside something round.
  final WeftAvatarShape? shape;

  final String label;
  final String? imageUrl;

  /// Sent with the image request. Matrix media is authenticated, so avatar
  /// fetches need the access token or every avatar silently 401s back to
  /// initials.
  final Map<String, String>? imageHeaders;
  final double size;

  /// Networks backing this chat. More than one draws the merged ring.
  final List<ChatNetwork> networks;

  final bool showNetworkBadge;
  final bool online;

  /// Overrides what a screen reader hears, or hides the avatar from one when
  /// it is empty.
  ///
  /// An avatar inside a row that already names the person — an inbox tile, a
  /// search result — is decoration, and the row's own merged node is the label.
  /// Passing `''` there is what stops the same name being announced twice.
  final String? semanticsLabel;

  bool get _isMerged => networks.length > 1;

  /// The user's chat with only themselves: a note in the theme's colours.
  bool get _isNote => imageUrl == kNoteToSelfPicture;

  /// The person, and everything the picture says about them that the row
  /// around it may not.
  ///
  /// The merge is signalled three ways for a sighted user — the ring, the glyph
  /// strip, the label — and was signalled zero ways for a reader, who heard the
  /// *initials* instead, because the fallback `Text` was never excluded. The
  /// clauses come from [WeftDesignStringsScope], so the reader hears them in
  /// the app's language rather than in English.
  String _label(WeftDesignStrings words) => semanticsSentence([
    label,
    if (_isMerged)
      words.mergedAcross(
        networks.length,
        networks.map((n) => n.label).join(', '),
      )
    else if (showNetworkBadge && networks.length == 1)
      words.onNetwork(bridge?.name ?? networks.single.label),
    if (online) words.online,
  ]);

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final ringWidth = _isMerged ? size * 0.055 : 0.0;
    final inner = size - ringWidth * 2;
    final round =
        (shape ?? context.design.avatarShape) == WeftAvatarShape.circle;
    // The mockups' 17 on 48, at any size; the picture inside the merged ring
    // follows the ring's curve.
    final outer = BorderRadius.circular(size * kWeftSquircleRadius);
    final corners = BorderRadius.circular(
      size * kWeftSquircleRadius - ringWidth,
    );
    BoxDecoration shaped(Gradient gradient, BorderRadius radius) =>
        BoxDecoration(
          shape: round ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: round ? null : radius,
          gradient: gradient,
        );

    // Initials are always painted; the picture covers them once it loads.
    //
    // A `NetworkImage` with [headers]: Matrix media is authenticated, so
    // without the access token every avatar request 401s and silently falls
    // back to initials — which is exactly what it looked like. The decode is
    // bounded too, not just the layout: a 1024px avatar decoded at full size
    // for a 48dp circle is wasted work the scroll thread pays for, once per
    // tile, on every rebuild after eviction.
    Widget avatar = Container(
      width: inner,
      height: inner,
      decoration: shaped(
        fill == null
            ? _isNote
                  ? _noteGradient(context)
                  : _initialsGradient(context)
            : LinearGradient(colors: [fill!, fill!]),
        corners,
      ),
      alignment: Alignment.center,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // The initials are a *mark*, not text: their size is derived from
          // the circle around them, so letting the text scaler grow them
          // pushes them straight out of a container that cannot grow with
          // them. At 2.0× the avatar would show half of one letter.
          //
          // Opting out is safe because nothing here is reading material — the
          // person's name reaches a screen reader through this widget's
          // semantics label, and a sighted user gets the name from the row the
          // avatar sits in. A scale-aware measurement is the right answer for
          // text; for a glyph, no scaling is.
          if (_isNote)
            Icon(
              Icons.sticky_note_2_rounded,
              size: inner * 0.5,
              color: ink ?? context.colors.onPrimary,
            )
          else
            MediaQuery.withNoTextScaling(
              child: Text(
                _initials,
                style: TextStyle(
                  fontSize: inner * 0.36,
                  fontWeight: FontWeight.w600,
                  color: ink ?? Colors.white,
                  height: 1,
                ),
              ),
            ),
          if (imageUrl != null && !_isNote)
            _clip(
              round,
              corners,
              _AvatarPicture(
                url: imageUrl!,
                headers: imageHeaders,
                image: ResizeImage.resizeIfNeeded(
                  (inner * 3).round(),
                  null,
                  weftAvatarImage(imageUrl!, headers: imageHeaders),
                ),
                size: inner,
              ),
            ),
        ],
      ),
    );

    if (_isMerged) {
      // The ring is the merge signature: one arc per network, in the same
      // colours as the rail, so the connection is obvious without a legend.
      avatar = Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(ringWidth),
        decoration: shaped(
          SweepGradient(
            colors: [
              ...networks.map(palette.networkColor),
              palette.networkColor(networks.first),
            ],
            stops: _evenStops(networks.length + 1),
          ),
          outer,
        ),
        child: avatar,
      );
    }

    final described =
        semanticsLabel ?? _label(WeftDesignStringsScope.of(context));

    // `excludeSemantics` rather than a label beside the children: what a reader
    // actually heard here was the initials — "AB" — because the fallback `Text`
    // under the picture is a semantics node like any other.
    return Semantics(
      label: described,
      image: imageUrl != null,
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Center(child: avatar),
            // Both badges hang off the avatar's *trailing* corner, which is the
            // one furthest from the row's text in either direction: in an RTL
            // list the avatar is on the right and the badge belongs on its left,
            // where it does not sit between the picture and the name.
            if (showNetworkBadge && networks.length == 1)
              PositionedDirectional(
                // Further out where the corner is: a square reaches into it.
                end: round ? -1 : -4,
                bottom: round ? -1 : -4,
                child: _Badged(
                  size: size,
                  child: NetworkGlyph(
                    network: networks.single,
                    size: size * badgeShare,
                    bridge: bridge,
                    imageHeaders: imageHeaders,
                  ),
                ),
              ),
            if (online)
              PositionedDirectional(
                end: 0,
                top: 0,
                child: _Badged(
                  size: size,
                  child: Container(
                    width: size * 0.24,
                    height: size * 0.24,
                    decoration: BoxDecoration(
                      color: palette.online,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static Widget _clip(bool round, BorderRadius corners, Widget child) => round
      ? ClipOval(child: child)
      : ClipRRect(borderRadius: corners, child: child);

  static List<double> _evenStops(int count) => [
    for (var i = 0; i < count; i++) i / (count - 1),
  ];

  LinearGradient _noteGradient(BuildContext context) => LinearGradient(
    begin: AlignmentDirectional.topStart,
    end: AlignmentDirectional.bottomEnd,
    colors: context.todoColors.markGradient,
  );

  LinearGradient _initialsGradient(BuildContext context) {
    // Stable per-label hue so the same person keeps the same colour forever.
    final hue = (label.hashCode % 360).abs().toDouble();
    final base = HSLColor.fromAHSL(1, hue, 0.45, 0.48).toColor();
    return LinearGradient(
      begin: AlignmentDirectional.topStart,
      end: AlignmentDirectional.bottomEnd,
      colors: [base, Color.lerp(base, Colors.black, 0.3)!],
    );
  }

  String get _initials {
    final all = label.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    // A name that ends in an emoji — "liphis 💕" — took the emoji as its
    // second initial, which looked like a sticker Sennit had put on the
    // picture. Words without a letter or digit only count when nothing else
    // is there.
    final lettered = all.where(_hasLetter);
    final words = lettered.isEmpty ? all : lettered;
    if (words.isEmpty) return '?';
    if (words.length == 1) {
      return words.first.characters.first.toUpperCase();
    }
    return (words.first.characters.first + words.last.characters.first)
        .toUpperCase();
  }

  static final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static bool _hasLetter(String word) => _letter.hasMatch(word);
}

/// Wraps a badge in a ring of the surface colour so it reads cleanly against
/// whatever the avatar happens to be.
class _Badged extends StatelessWidget {
  const _Badged({required this.size, required this.child});

  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(size * 0.035),
      decoration: BoxDecoration(
        color: WeftGround.of(context),
        shape: BoxShape.circle,
      ),
      child: child,
    );
  }
}

/// The picture over the initials, asked for again after it fails.
///
/// A failed fetch is evicted from the image cache, but the [Image] that showed
/// the failure keeps it for as long as it is mounted and its provider stays
/// equal — which, for a visible inbox row, is the whole session. A homeserver
/// outage of a minute therefore left every picture on screen as initials until
/// the app was restarted. So a failure is retried with a growing pause, and at
/// once when the app comes back to the foreground.
///
/// And at once when [headers] change. An OAuth session's access token expires
/// every few minutes, and a launch or a resume asks for every picture on
/// screen with the stored one before the session has fetched a new one: each
/// answers 401. The new token arrives here as new headers, but a
/// [NetworkImage] is equal to one with other headers, so the [Image] would not
/// ask again by itself and the faces stayed initials until the pause ran out.
class _AvatarPicture extends StatefulWidget {
  const _AvatarPicture({
    required this.url,
    required this.headers,
    required this.image,
    required this.size,
  });

  final String url;
  final Map<String, String>? headers;
  final ImageProvider image;
  final double size;

  @override
  State<_AvatarPicture> createState() => _AvatarPictureState();
}

class _AvatarPictureState extends State<_AvatarPicture>
    with WidgetsBindingObserver {
  /// Bumped per retry; a new key is a new [Image], which resolves afresh.
  int _attempt = 0;
  bool _failed = false;
  Timer? _retry;

  /// The headers the picture was last asked for with.
  Map<String, String>? _askedWith;

  @override
  void initState() {
    super.initState();
    _askedWith = widget.headers;
  }

  /// 5 s, 10 s, 20 s … up to five minutes, then every five minutes.
  Duration get _pause =>
      Duration(seconds: (5 << _attempt.clamp(0, 6)).clamp(5, 300));

  @override
  void didUpdateWidget(_AvatarPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _reset();
      _askedWith = widget.headers;
    } else if (_failed && _headersChanged) {
      // Rebuilding anyway: no setState, and no waiting for the timer.
      _retry?.cancel();
      _askAgain();
      WidgetsBinding.instance.removeObserver(this);
    }
  }

  bool get _headersChanged => !mapEquals(_askedWith, widget.headers);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _failed) _again();
  }

  void _onError() {
    if (_failed) return;
    // Asked with a token that has been replaced since: ask with the new one
    // now. It is not the server that is down.
    if (_headersChanged) {
      setState(_askAgain);
      return;
    }
    _failed = true;
    WidgetsBinding.instance.addObserver(this);
    _retry = Timer(_pause, _again);
  }

  void _again() {
    _retry?.cancel();
    if (!mounted) return;
    setState(_askAgain);
    WidgetsBinding.instance.removeObserver(this);
  }

  /// A new [Image] for the picture, with the headers there are now.
  void _askAgain() {
    unawaited(widget.image.evict());
    _attempt++;
    _failed = false;
    _askedWith = widget.headers;
  }

  void _reset() {
    _retry?.cancel();
    if (_failed) WidgetsBinding.instance.removeObserver(this);
    _attempt = 0;
    _failed = false;
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // An animated avatar holds its first frame when autoplay is off. No badge
    // and no tap of its own: an avatar is a few dozen pixels and its tap
    // already opens the person — the full picture moves in the viewer.
    return WeftMotionGate(child: _image());
  }

  Widget _image() {
    return Image(
      key: ValueKey(_attempt),
      image: widget.image,
      width: widget.size,
      height: widget.size,
      fit: BoxFit.cover,
      errorBuilder: (context, error, stack) {
        if (!_failed) {
          debugPrint('weft: avatar failed for ${widget.url} — $error');
          // Not during build: the retry may set state.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _onError();
          });
        }
        return const SizedBox.shrink();
      },
    );
  }
}
