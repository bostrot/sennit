import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';

/// How the pages before signing in look: the colours of the mark over the
/// whole window, and the forms on a sheet in front of them.
///
/// The same whatever design is chosen for the app. It is the first thing
/// anybody sees, and nobody has chosen one yet.
class LoginBackdrop extends StatelessWidget {
  const LoginBackdrop({super.key, required this.child});

  final Widget child;

  static const double width = 440;

  /// Whether the pages stand in the middle of the window instead of filling
  /// it.
  static bool wide(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width >= 600 && size.height >= 600;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final dark = context.theme.brightness == Brightness.dark;
    return Theme(
      data: WeftTheme.build(
        brightness: context.theme.brightness,
        highContrast: media.highContrast,
        reduceMotion: media.disableAnimations,
        surface: context.isMac ? WeftSurface.mac : WeftSurface.touch,
      ),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Material(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.topStart,
                end: AlignmentDirectional.bottomEnd,
                colors: dark
                    ? const [Color(0xFF342B9E), Color(0xFF0B6C66)]
                    : const [
                        BrandMarkPainter.gradientStart,
                        Color(0xFF3569C4),
                        Color(0xFF0B857C),
                      ],
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                const PositionedDirectional(
                  end: -110,
                  top: -50,
                  child: ExcludeSemantics(
                    child: Opacity(
                      opacity: 0.2,
                      child: BrandMark(size: 420, background: false),
                    ),
                  ),
                ),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The pages on the colours, one after the other. The colours stay; only what
/// is on them changes.
class LoginPages extends StatelessWidget {
  const LoginPages({
    super.key,
    required this.page,
    required this.onBack,
    required this.builder,
  });

  /// Which page it is: another one fades in.
  final Object page;

  /// To the page before; the system's back does the same.
  final VoidCallback? onBack;

  /// Called below the theme of these pages.
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => LoginBackdrop(
    child: PopScope(
      canPop: onBack == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) onBack?.call();
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Builder(
          builder: (context) => AnimatedSwitcher(
            duration: context.motion.slow,
            switchInCurve: WeftMotion.enter,
            switchOutCurve: WeftMotion.enter.flipped,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.04),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
            child: KeyedSubtree(key: ValueKey(page), child: builder(context)),
          ),
        ),
      ),
    ),
  );
}

/// Lets [children] scroll once they need more than the window has, and fills
/// it otherwise.
class _Filling extends StatelessWidget {
  const _Filling({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      physics: const ClampingScrollPhysics(),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: IntrinsicHeight(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    ),
  );
}

/// The welcome: what Sennit does as a picture, one line, and the two ways on.
class LoginWelcome extends StatelessWidget {
  const LoginWelcome({
    super.key,
    required this.onCreate,
    required this.onSignIn,
    this.onLook,
  });

  final VoidCallback onCreate;
  final VoidCallback onSignIn;

  /// Opens the sample chats; null where there are none.
  final VoidCallback? onLook;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LoginPicturePage(
      top: Padding(
        padding: const EdgeInsets.only(top: WeftSpace.xl),
        child: Row(
          children: [
            const ExcludeSemantics(
              child: BrandMark(size: 34, background: false),
            ),
            const SizedBox(width: WeftSpace.xs),
            Text(
              // l10n-ignore: the app's own name, never translated.
              'Sennit',
              // Part of the logo, which keeps its size.
              textScaler: TextScaler.noScaling,
              style: context.text.titleLarge?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.5,
              ),
            ),
          ],
        ),
      ),
      picture: const LoginChats(),
      title: l10n.firstWelcomeTitle,
      actions: [
        LoginLightButton(l10n.loginCreateAccount, onPressed: onCreate),
        FilledButton(
          style: _pill(
            context,
            background: Colors.white.withValues(alpha: 0.16),
            foreground: Colors.white,
          ),
          onPressed: onSignIn,
          child: Text(l10n.loginSignIn, textAlign: TextAlign.center),
        ),
      ],
      foot: onLook == null
          ? null
          : TextButton(
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              onPressed: onLook,
              child: Text(l10n.sampleChatsOpen, textAlign: TextAlign.center),
            ),
    );
  }
}

/// A picture, a title and the ways on, all on the colours. The picture takes
/// the room the words and the buttons leave.
class LoginPicturePage extends StatelessWidget {
  const LoginPicturePage({
    super.key,
    required this.top,
    required this.picture,
    required this.title,
    required this.actions,
    this.lead,
    this.foot,
  });

  final Widget top;
  final Widget picture;
  final String title;

  /// Under the title, in one sentence.
  final String? lead;

  /// The one main button first.
  final List<Widget> actions;

  /// Under the buttons, for what is seldom needed.
  final Widget? foot;

  @override
  Widget build(BuildContext context) => SafeArea(
    minimum: const EdgeInsets.symmetric(horizontal: WeftSpace.xl),
    child: Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: LoginBackdrop.width,
          maxHeight: LoginBackdrop.wide(context) ? 760 : double.infinity,
        ),
        child: _Filling(
          children: [
            top,
            Expanded(
              child: _Yielding(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: lead == null ? WeftSpace.xl : WeftSpace.md,
                  ),
                  child: picture,
                ),
              ),
            ),
            LoginTitle(title),
            if (lead case final lead?) ...[
              const SizedBox(height: WeftSpace.md),
              Text(
                lead,
                style: context.text.bodyLarge?.copyWith(
                  color: Colors.white,
                  height: 1.4,
                ),
              ),
            ],
            SizedBox(height: lead == null ? WeftSpace.xxl : WeftSpace.xl),
            for (final (i, action) in actions.indexed) ...[
              if (i > 0) const SizedBox(height: WeftSpace.md),
              action,
            ],
            if (foot case final foot?) ...[
              const SizedBox(height: WeftSpace.xs),
              foot,
              const SizedBox(height: WeftSpace.xs),
            ] else
              const SizedBox(height: WeftSpace.xl),
          ],
        ),
      ),
    ),
  );
}

/// The main button on the colours.
class LoginLightButton extends StatelessWidget {
  const LoginLightButton(
    this.label, {
    super.key,
    required this.onPressed,
    this.busy = false,
  });

  final String label;

  /// Whether it is at work, which a spinner says instead of the words.
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: _pill(context, background: Colors.white, foreground: _onLight)
        .copyWith(
          // White while it works, too, instead of fading into the colours.
          backgroundColor: const WidgetStatePropertyAll(Colors.white),
          foregroundColor: const WidgetStatePropertyAll(_onLight),
        ),
    onPressed: onPressed,
    child: busy
        ? SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: _onLight,
              semanticsLabel: context.l10n.loginWorking,
            ),
          )
        : Text(label, textAlign: TextAlign.center),
  );

  static const _onLight = Color(0xFF2E2690);
}

/// The quieter button on the colours: only an outline, so that its words
/// stand on the colours themselves.
class LoginOutlineButton extends StatelessWidget {
  const LoginOutlineButton(this.label, {super.key, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    style: OutlinedButton.styleFrom(
      minimumSize: Size(0, _height(context)),
      shape: const StadiumBorder(),
      side: const BorderSide(color: Colors.white, width: 1.5),
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.md,
      ),
      textStyle: _buttonText(context),
      foregroundColor: Colors.white,
    ),
    onPressed: onPressed,
    child: Text(label, textAlign: TextAlign.center),
  );
}

/// The way back above a page, or its empty place.
class LoginTopBar extends StatelessWidget {
  const LoginTopBar({super.key, required this.onBack, this.start = 0});

  final VoidCallback? onBack;
  final double start;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: onBack == null
          ? null
          : Padding(
              // Past the window's own buttons on a Mac.
              padding: EdgeInsetsDirectional.only(
                start: start + WeftAppBar.insetFor(context),
              ),
              child: BackButton(color: Colors.white, onPressed: onBack),
            ),
    ),
  );
}

/// The large words on the colours.
class LoginTitle extends StatelessWidget {
  const LoginTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      text,
      // Large already: any larger, and a long word no longer fits a line.
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
      style: context.text.displaySmall?.copyWith(
        color: Colors.white,
        fontWeight: FontWeight.w800,
        letterSpacing: -1.1,
        height: 1.1,
      ),
    ),
  );
}

/// A form: its title on the colours, the fields on a sheet, and at the foot of
/// it what is seldom needed.
class LoginFormPage extends StatelessWidget {
  const LoginFormPage({
    super.key,
    required this.title,
    required this.children,
    required this.footer,
    this.onBack,
  });

  final String title;
  final List<Widget> children;
  final List<Widget> footer;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final wide = LoginBackdrop.wide(context);
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    const radius = Radius.circular(36);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...children,
        const SizedBox(height: WeftSpace.xl),
        if (!wide) const Spacer(),
        ...footer,
      ],
    );
    final head = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.xl,
        WeftSpace.md,
        WeftSpace.xl,
        WeftSpace.xl,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: LoginTitle(title),
      ),
    );
    final sheet = Material(
      color: context.colors.surfaceContainerLowest,
      borderRadius: wide
          ? const BorderRadius.all(radius)
          : const BorderRadius.vertical(top: radius),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          WeftSpace.xl,
          WeftSpace.xxl,
          WeftSpace.xl,
          WeftSpace.md + (wide ? 0 : bottom),
        ),
        child: Center(
          heightFactor: wide ? 1 : null,
          child: _Narrowed(child: content),
        ),
      ),
    );

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          LoginTopBar(onBack: onBack, start: WeftSpace.xs),
          Expanded(
            child: wide
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(bottom: 56),
                      child: SizedBox(
                        width: LoginBackdrop.width + 2 * WeftSpace.xl,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [head, sheet],
                        ),
                      ),
                    ),
                  )
                : _Filling(
                    children: [
                      head,
                      Expanded(child: sheet),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// The one main button of a form, in the colours of the mark.
class LoginMainButton extends StatelessWidget {
  const LoginMainButton({
    super.key,
    required this.onPressed,
    required this.child,
  });

  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) => FilledButton(
    style:
        _pill(
          context,
          background: Colors.transparent,
          foreground: Colors.white,
        ).copyWith(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? context.colors.onSurfaceVariant
                : Colors.white,
          ),
          backgroundBuilder: (context, states, child) => DecoratedBox(
            decoration: states.contains(WidgetState.disabled)
                ? ShapeDecoration(
                    shape: const StadiumBorder(),
                    color: context.colors.surfaceContainerHigh,
                  )
                : const ShapeDecoration(
                    shape: StadiumBorder(),
                    gradient: LinearGradient(
                      begin: AlignmentDirectional.centerStart,
                      end: AlignmentDirectional.centerEnd,
                      colors: [Color(0xFF5145DE), Color(0xFF2C6FC0)],
                    ),
                  ),
            child: child,
          ),
        ),
    onPressed: onPressed,
    child: child,
  );
}

/// Another way in, under the main button.
class LoginOtherButton extends StatelessWidget {
  const LoginOtherButton(this.label, {super.key, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    style: OutlinedButton.styleFrom(
      minimumSize: Size(0, _height(context)),
      shape: const StadiumBorder(),
      textStyle: _buttonText(context),
      foregroundColor: context.colors.onSurface,
    ),
    onPressed: onPressed,
    child: Text(label, textAlign: TextAlign.center),
  );
}

double _height(BuildContext context) => context.isMac ? 46 : 56;

TextStyle? _buttonText(BuildContext context) =>
    context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700);

ButtonStyle _pill(
  BuildContext context, {
  required Color background,
  required Color foreground,
}) => FilledButton.styleFrom(
  minimumSize: Size(0, _height(context)),
  shape: const StadiumBorder(),
  padding: const EdgeInsets.symmetric(
    horizontal: WeftSpace.xl,
    vertical: WeftSpace.md,
  ),
  textStyle: _buttonText(context),
  backgroundColor: background,
  foregroundColor: foreground,
);

/// A large field that keeps its name while it is filled in, with what is wrong
/// with it right below.
InputDecoration loginFieldDecoration(
  BuildContext context, {
  required String label,
  Widget? suffix,
  String? error,
  String Function(String message)? errorLabel,
}) {
  final colors = context.colors;
  InputBorder border(Color color, double width) => _InsideLabelBorder(
    borderRadius: const BorderRadius.all(Radius.circular(18)),
    borderSide: BorderSide(color: color, width: width),
  );
  return InputDecoration(
    labelText: label,
    filled: true,
    fillColor: Colors.transparent,
    hoverColor: Colors.transparent,
    contentPadding: const EdgeInsetsDirectional.fromSTEB(20, 11, 20, 11),
    border: border(colors.outline, 1),
    enabledBorder: border(colors.outline, 1),
    disabledBorder: border(colors.outlineVariant, 1),
    focusedBorder: border(colors.primary, 2),
    errorBorder: border(colors.error, 1),
    focusedErrorBorder: border(colors.error, 2),
    suffixIcon: suffix,
    error: error == null
        ? null
        : LoginError(error, label: errorLabel?.call(error) ?? error),
  );
}

/// What went wrong, in one line, read out as it appears.
class LoginError extends StatelessWidget {
  const LoginError(this.message, {super.key, required this.label});

  final String message;

  /// What a screen reader is told: the message, named as the failure it is.
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    container: true,
    label: label,
    excludeSemantics: true,
    child: Text(
      message,
      style: context.text.bodyMedium?.copyWith(color: context.colors.error),
    ),
  );
}

/// An outline whose label floats inside it instead of on the line.
class _InsideLabelBorder extends OutlineInputBorder {
  const _InsideLabelBorder({super.borderSide, super.borderRadius});

  @override
  bool get isOutline => false;

  @override
  _InsideLabelBorder copyWith({
    BorderSide? borderSide,
    BorderRadius? borderRadius,
    double? gapPadding,
  }) => _InsideLabelBorder(
    borderSide: borderSide ?? this.borderSide,
    borderRadius: borderRadius ?? this.borderRadius,
  );

  @override
  _InsideLabelBorder scale(double t) => _InsideLabelBorder(
    borderSide: borderSide.scale(t),
    borderRadius: borderRadius * t,
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is _InsideLabelBorder
      ? _InsideLabelBorder(
          borderSide: BorderSide.lerp(a.borderSide, borderSide, t),
          borderRadius: BorderRadius.lerp(a.borderRadius, borderRadius, t)!,
        )
      : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) =>
      b is _InsideLabelBorder ? b.lerpFrom(this, t) : super.lerpTo(b, t);

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) => super.paint(canvas, rect, textDirection: textDirection);
}

/// Three chats out of three messengers, arriving one after the other. A
/// picture: it keeps its size whatever the text size, and a screen reader
/// passes over it.
class LoginChats extends StatelessWidget {
  const LoginChats({super.key}) : unlocked = null;

  /// The same chats with a lock over them, or a tick once they are open.
  const LoginChats.locked({super.key, required bool this.unlocked});

  final bool? unlocked;

  static const Size _size = Size(360, 268);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final chats = [
      (ChatNetwork.whatsapp, 'Mia', l10n.previewChatMeet, 0.0),
      (ChatNetwork.signal, l10n.previewChatChoir, l10n.previewChatSheets, 90.0),
      (ChatNetwork.telegram, 'Jonas', l10n.previewChatFits, 24.0),
    ];
    return ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox.fromSize(
            size: _size,
            child: TweenAnimationBuilder<double>(
              tween: Tween(
                begin: MediaQuery.disableAnimationsOf(context) ? 1 : 0,
                end: 1,
              ),
              duration: context.motion.slow * 2,
              builder: (context, t, _) => Stack(
                children: [
                  for (final (i, (network, name, words, start))
                      in chats.indexed)
                    PositionedDirectional(
                      start: start,
                      top: 6 + 88.0 * i + _rise(t, i),
                      child: Opacity(
                        opacity: _shown(t, i),
                        child: _ChatCard(
                          network: network,
                          name: name,
                          words: unlocked == false ? null : words,
                        ),
                      ),
                    ),
                  if (unlocked case final unlocked?)
                    // At the end of the chat in the middle, beside its name.
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Transform.scale(
                        scale: lerpDouble(0.7, 1, _shown(t, 2)),
                        child: Opacity(
                          opacity: _shown(t, 2),
                          child: _Seal(unlocked: unlocked),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static double _shown(double t, int i) =>
      Interval(i * 0.2, 0.6 + i * 0.2, curve: WeftMotion.enter).transform(t);

  static double _rise(double t, int i) => lerpDouble(22, 0, _shown(t, i))!;
}

/// The round sign in the middle of the picture.
class _Seal extends StatelessWidget {
  const _Seal({required this.unlocked});

  final bool unlocked;

  @override
  Widget build(BuildContext context) => Container(
    width: 88,
    height: 88,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 5),
      gradient: LinearGradient(
        begin: AlignmentDirectional.topStart,
        end: AlignmentDirectional.bottomEnd,
        colors: unlocked
            ? const [Color(0xFF12907F), Color(0xFF0B6C66)]
            : const [Color(0xFF5145DE), Color(0xFF2C6FC0)],
      ),
      boxShadow: const [
        BoxShadow(
          color: Color(0x40000000),
          blurRadius: 26,
          offset: Offset(0, 10),
        ),
      ],
    ),
    child: Icon(
      unlocked ? Icons.check_rounded : Icons.lock_rounded,
      size: 42,
      color: Colors.white,
    ),
  );
}

class _ChatCard extends StatelessWidget {
  const _ChatCard({
    required this.network,
    required this.name,
    required this.words,
  });

  final ChatNetwork network;
  final String name;

  /// Null for a message that cannot be read yet.
  final String? words;

  @override
  Widget build(BuildContext context) => Container(
    width: 270,
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color: context.colors.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(22),
      boxShadow: const [
        BoxShadow(
          color: Color(0x33000000),
          blurRadius: 26,
          offset: Offset(0, 12),
        ),
      ],
    ),
    child: Row(
      children: [
        NetworkGlyph(network: network, size: 38, semanticsLabel: ''),
        const SizedBox(width: WeftSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                style: context.text.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (words case final words?)
                Text(
                  words,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                )
              else
                Container(
                  width: 132,
                  height: 10,
                  margin: const EdgeInsets.symmetric(vertical: 5),
                  decoration: BoxDecoration(
                    color: context.colors.surfaceContainerHighest,
                    borderRadius: WeftRadius.allMd,
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Asks for no height of its own, so its child takes what the words and the
/// buttons leave.
class _Yielding extends SingleChildRenderObjectWidget {
  const _Yielding({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderYielding();
}

class _RenderYielding extends RenderProxyBox {
  @override
  double computeMinIntrinsicHeight(double width) => 0;

  @override
  double computeMaxIntrinsicHeight(double width) => 0;
}

/// No wider than the pages before signing in are, also when it is asked how
/// high it would be: a [ConstrainedBox] answers that for the whole width of
/// the window, and words that then wrap run over the end of the page.
class _Narrowed extends SingleChildRenderObjectWidget {
  const _Narrowed({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNarrowed();
}

class _RenderNarrowed extends RenderConstrainedBox {
  _RenderNarrowed()
    : super(
        additionalConstraints: const BoxConstraints(
          maxWidth: LoginBackdrop.width,
        ),
      );

  @override
  double computeMinIntrinsicHeight(double width) => super
      .computeMinIntrinsicHeight(additionalConstraints.constrainWidth(width));

  @override
  double computeMaxIntrinsicHeight(double width) => super
      .computeMaxIntrinsicHeight(additionalConstraints.constrainWidth(width));
}
