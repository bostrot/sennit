import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/session_providers.dart';
import '../../app/settings.dart';
import '../../app/stores.dart';
import '../../data/preview_repository.dart';
import 'inbox_shell.dart';

/// The chat list as [design] draws it, small and with invented chats: the
/// real one, so what is chosen here is what comes next.
///
/// It lives in a container of its own, over a store in memory. Nothing in it
/// reads the account, and nothing it does reaches the app around it.
class InboxPreview extends StatefulWidget {
  const InboxPreview({
    super.key,
    required this.design,
    this.clock = DateTime.now,
  });

  final WeftDesign design;
  final DateTime Function() clock;

  /// What the picture is drawn for, before it is made smaller.
  static const Size phone = Size(390, 700);
  static const Size window = Size(1000, 660);

  @override
  State<InboxPreview> createState() => _InboxPreviewState();
}

class _InboxPreviewState extends State<InboxPreview> {
  ProviderContainer? _container;
  WeftStores? _stores;
  Locale? _locale;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (locale == _locale) return;
    _locale = locale;
    _close();
    final l10n = context.l10n;
    final stores = _stores = WeftStores.inMemory()
      ..settings.setString(WeftSettings.design, widget.design.id);
    _container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        storesBootstrapProvider.overrideWith((ref) async => stores),
        // The app's own session is running behind this. Starting another here
        // put a second client on its database and, on leaving this page,
        // closed it under the app.
        matrixSessionProvider.overrideWith((ref) {
          final session = WeftMatrixSession(
            databaseOverride: () =>
                throw StateError('The preview has no account'),
          );
          ref.onDispose(session.dispose);
          return session;
        }),
        sessionBootstrapProvider.overrideWithValue(
          const AsyncData(WeftSessionState.loggedOut),
        ),
        sessionStateProvider.overrideWithValue(
          const AsyncData(WeftSessionState.loggedOut),
        ),
        chatRepositoryProvider.overrideWithValue(
          PreviewChatRepository(l10n, widget.clock()),
        ),
        clockProvider.overrideWithValue(widget.clock),
        catchingUpProvider.overrideWith((ref) => Stream.value(false)),
      ],
    );
  }

  @override
  void didUpdateWidget(InboxPreview old) {
    super.didUpdateWidget(old);
    if (old.design == widget.design) return;
    // Not while the tree is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _container?.read(appearanceProvider.notifier).setDesign(widget.design);
    });
  }

  void _close() {
    _container?.dispose();
    _stores?.dispose();
    _container = null;
    _stores = null;
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final container = _container;
    if (container == null) return const SizedBox.shrink();
    final size = context.isMac ? InboxPreview.window : InboxPreview.phone;
    return ExcludeSemantics(
      child: ExcludeFocus(
        child: IgnorePointer(
          child: FittedBox(
            fit: BoxFit.fitWidth,
            alignment: Alignment.topCenter,
            clipBehavior: Clip.hardEdge,
            child: SizedBox.fromSize(
              size: size,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  size: size,
                  textScaler: TextScaler.noScaling,
                  padding: const EdgeInsets.only(top: WeftSpace.sm),
                  viewPadding: const EdgeInsets.only(top: WeftSpace.sm),
                  viewInsets: EdgeInsets.zero,
                  disableAnimations: true,
                ),
                child: HeroControllerScope.none(
                  child: UncontrolledProviderScope(
                    container: container,
                    child: const InboxShell(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
