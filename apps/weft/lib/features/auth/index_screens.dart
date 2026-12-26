import 'dart:async';

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';

/// Shown while an index from before encryption is encrypted, when that takes
/// long enough to wonder about.
class IndexEncryptingScreen extends StatelessWidget {
  const IndexEncryptingScreen({super.key, required this.progress});

  /// From 0 to 1.
  final double progress;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _IndexScreen(
      icon: Icons.enhanced_encryption_outlined,
      title: l10n.indexEncryptingTitle,
      paragraphs: [l10n.indexEncryptingBody],
      actions: [
        LinearProgressIndicator(
          value: progress,
          semanticsLabel: l10n.indexEncryptingTitle,
        ),
      ],
    );
  }
}

/// The index is encrypted and the device's key store does not answer. Usually
/// over in a moment, so it keeps asking.
class IndexLockedScreen extends StatefulWidget {
  const IndexLockedScreen({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  State<IndexLockedScreen> createState() => _IndexLockedScreenState();
}

class _IndexLockedScreenState extends State<IndexLockedScreen> {
  late final Timer _again;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _again = Timer.periodic(
      const Duration(seconds: 5),
      (_) => widget.onRetry(),
    );
    _lifecycle = AppLifecycleListener(onResume: () => widget.onRetry());
  }

  @override
  void dispose() {
    _again.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _IndexScreen(
      icon: Icons.lock_clock_outlined,
      title: l10n.indexLockedTitle,
      paragraphs: [l10n.indexLockedBody],
      actions: [
        FilledButton(
          onPressed: widget.onRetry,
          child: Text(l10n.settingsTryAgain),
        ),
      ],
    );
  }
}

/// The index is encrypted and its key is gone or does not fit. Says what
/// comes back and what does not before offering a new one.
class IndexUnreadableScreen extends StatefulWidget {
  const IndexUnreadableScreen({super.key, required this.onStartNew});

  final Future<void> Function() onStartNew;

  @override
  State<IndexUnreadableScreen> createState() => _IndexUnreadableScreenState();
}

class _IndexUnreadableScreenState extends State<IndexUnreadableScreen> {
  bool _busy = false;

  Future<void> _startNew() async {
    final l10n = context.l10n;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.indexStartNewConfirmTitle),
        content: Text(l10n.indexStartNewConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.indexStartNew),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.onStartNew();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _IndexScreen(
      icon: Icons.key_off_outlined,
      title: l10n.indexUnreadableTitle,
      paragraphs: [
        l10n.indexUnreadableBody,
        l10n.indexUnreadableFromServer,
        l10n.indexUnreadableFromSync(l10n.settingsDeviceSyncTitle),
        l10n.indexUnreadableLost,
      ],
      actions: [
        FilledButton(
          onPressed: _busy ? null : _startNew,
          child: Text(l10n.indexStartNew),
        ),
      ],
    );
  }
}

class _IndexScreen extends StatelessWidget {
  const _IndexScreen({
    required this.icon,
    required this.title,
    required this.paragraphs,
    required this.actions,
  });

  final IconData icon;
  final String title;
  final List<String> paragraphs;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(WeftSpace.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(
                    child: Icon(icon, size: 40, color: context.colors.primary),
                  ),
                  const SizedBox(height: WeftSpace.lg),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: context.text.titleMedium,
                  ),
                  for (final paragraph in paragraphs) ...[
                    const SizedBox(height: WeftSpace.md),
                    Text(
                      paragraph,
                      textAlign: TextAlign.center,
                      style: context.text.bodyMedium?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: WeftSpace.xl),
                  ...actions,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
