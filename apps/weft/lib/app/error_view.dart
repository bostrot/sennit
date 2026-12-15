import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'localisation.dart';

/// What a screen that failed to build shows instead of itself.
///
/// Flutter's own error widget is a plain grey box in a release build. When the
/// part that failed is near the root of the app — the inbox, the sign-in
/// gate, anything the app's builder wraps — that box is the whole window: no
/// words, no button, and the same grey in the app switcher. Force stopping
/// does not help when the failure comes back from what the app stored, so the
/// user is left with a grey screen and no way out but waiting.
///
/// This says that something went wrong and offers to build the app again,
/// which is what force stopping was meant to do. The error itself still goes
/// to [FlutterError.onError], and from there to the debug log.
///
/// Small spaces — a single row, an avatar — get a quiet blank rather than the
/// whole message squeezed in: one broken row is not worth a sentence.
class AppErrorView extends StatelessWidget {
  const AppErrorView({super.key, this.onRetry});

  /// Builds the app again; null hides the button.
  final VoidCallback? onRetry;

  /// Below this, in either direction, only the blank is drawn.
  static const double minFullSize = 200;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final roomy =
            constraints.maxWidth >= minFullSize &&
            constraints.maxHeight >= minFullSize;
        if (!roomy) return const SizedBox.expand();
        return _FullErrorView(onRetry: onRetry);
      },
    );
  }
}

class _FullErrorView extends StatelessWidget {
  const _FullErrorView({this.onRetry});

  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    // Anything above this may be what failed: the localisations, the theme
    // and the text direction are each found if they are there and supplied
    // if they are not.
    final l10n =
        Localizations.of<AppL10n>(context, AppL10n) ?? weftPlatformL10n();
    final direction =
        Directionality.maybeOf(context) ??
        (l10n.localeName.startsWith('ar')
            ? TextDirection.rtl
            : TextDirection.ltr);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final retry = onRetry;
    return Directionality(
      textDirection: direction,
      child: Material(
        key: const ValueKey('app-error-view'),
        color: colors.surface,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 40,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.appErrorTitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colors.onSurface,
                    ),
                  ),
                  if (retry != null) ...[
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: retry,
                      child: Text(l10n.settingsTryAgain),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lets an [AppErrorView] build the app below it again.
///
/// The child is rebuilt under a new key: every widget below is made afresh,
/// so each `ref.watch` asks again — and a provider that failed for a moment
/// (a slow server, a store that had not opened yet) has had Riverpod's retry
/// in between and answers this time.
class AppRestartScope extends StatefulWidget {
  const AppRestartScope({super.key, required this.builder});

  final Widget Function(Key key) builder;

  /// Builds everything under the nearest scope again; a no-op without one.
  static void restart(BuildContext context) {
    context.findAncestorStateOfType<_AppRestartScopeState>()?._restart();
  }

  @override
  State<AppRestartScope> createState() => _AppRestartScopeState();
}

class _AppRestartScopeState extends State<AppRestartScope> {
  var _generation = 0;

  void _restart() => setState(() => _generation++);

  @override
  Widget build(BuildContext context) =>
      widget.builder(ValueKey('app-generation-$_generation'));
}

/// Puts [AppErrorView] in place of Flutter's grey box, outside debug builds.
///
/// Debug builds keep the red screen with the message on it: that is the one
/// a developer needs. [debugAlways] is for tests, which run in debug.
void installAppErrorWidget({bool debugAlways = false}) {
  if (kDebugMode && !debugAlways) return;
  ErrorWidget.builder = (details) => Builder(
    builder: (context) =>
        AppErrorView(onRetry: () => AppRestartScope.restart(context)),
  );
}
