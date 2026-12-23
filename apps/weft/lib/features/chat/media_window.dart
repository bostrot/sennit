/// The app a media window runs: one attachment, its controls, and nothing
/// else.
///
/// A second engine, started by `desktop_multi_window` with the same `main` as
/// the app. It never builds a session, a store or a notification service —
/// the window is there to show one file the main window already staged — so
/// opening one costs a viewer, not a second Sennit.
library;

import 'dart:async';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/a11y.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../services/attachments/media_exporter.dart';
import '../../services/attachments/media_windows.dart';
import 'media_save_failure.dart';
import 'media_viewer.dart';

/// `main` for an engine started as a media window: `[_, windowId, request]`.
Future<void> runMediaWindow(List<String> args) async {
  final request = MediaWindowRequest.decode(args[2]);
  await initializeDateFormatting();
  await windowManager.ensureInitialized();
  // The window's own name, for the task bar, Mission Control and the Window
  // menu — the file, which is what tells two open windows apart.
  unawaited(windowManager.setTitle(request.fileName));
  // The main window closes this one when its chat closes.
  await WindowController.fromWindowId(args[1]).setWindowMethodHandler((
    call,
  ) async {
    if (call.method == mediaWindowCloseMethod) await windowManager.close();
  });
  runApp(
    ProviderScope(
      child: MediaWindowApp(request: request, onClose: windowManager.close),
    ),
  );
}

/// The window's root: Sennit's theme and words around a [MediaWindowViewer].
class MediaWindowApp extends StatelessWidget {
  const MediaWindowApp({
    super.key,
    required this.request,
    required this.onClose,
  });

  final MediaWindowRequest request;
  final Future<void> Function() onClose;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // l10n-ignore: the app's own name, never translated.
      title: 'Sennit',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: weftLocalizationsDelegates,
      supportedLocales: weftSupportedLocales,
      // Dark, whatever the app is set to: the viewer is black in the main
      // window too, because a photo is judged against black.
      theme: WeftTheme.build(
        brightness: Brightness.dark,
        surface: weftSurface,
        pointer: weftHasPointer,
      ),
      builder: (context, child) {
        applyFormattingLocale(Localizations.localeOf(context));
        return DeviceClock(child: child ?? const SizedBox.shrink());
      },
      home: MediaWindowViewer(request: request, onClose: onClose),
    );
  }
}

/// One staged attachment with Save and Close over it.
///
/// Zoom, playback and paging are the viewer's own, through [StagedMediaView].
/// Escape closes, as it closes the viewer in the main window.
class MediaWindowViewer extends ConsumerWidget {
  const MediaWindowViewer({
    super.key,
    required this.request,
    required this.onClose,
  });

  final MediaWindowRequest request;
  final Future<void> Function() onClose;

  Future<void> _save(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    try {
      final path = await ref
          .read(mediaExporterProvider)
          .save(File(request.path), suggestedName: request.fileName);
      if (path != null && context.mounted) {
        showWeftMessage(context, l10n.mediaSavedTo(path));
      }
    } on Object catch (error) {
      final reason = saveFailureOf(error, staging: false);
      debugPrint(saveFailureLogLine(error, reason));
      if (context.mounted) {
        showWeftMessage(context, mediaSaveFailureText(l10n, reason));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final exporter = ref.watch(mediaExporterProvider);
    final caption = request.caption;
    final label = semanticsSentence([
      l10n.messageKind(request.kind),
      request.sender,
      caption,
    ]);

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          // A plain app bar: this window has the system's own title bar, so
          // there are no window controls to make room for.
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            automaticallyImplyLeading: false,
            title: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    request.sender,
                    style: context.text.titleSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    DateFormat.yMMMd().addClock().format(request.timestamp),
                    style: context.text.labelSmall?.copyWith(
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              if (exporter.canSave)
                IconButton(
                  tooltip: l10n.commonSave,
                  icon: const Icon(Icons.download_rounded),
                  onPressed: () => _save(context, ref),
                ),
              IconButton(
                tooltip: l10n.commonClose,
                icon: const Icon(Icons.close_rounded),
                onPressed: onClose,
              ),
              const SizedBox(width: WeftSpace.xs),
            ],
          ),
          body: Column(
            children: [
              Expanded(
                child: StagedMediaView(
                  file: File(request.path),
                  kind: request.kind,
                  label: label,
                  isPdf: request.isPdf,
                ),
              ),
              if (caption != null)
                ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.all(WeftSpace.lg),
                    child: Text(
                      caption,
                      style: context.text.bodyMedium?.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
