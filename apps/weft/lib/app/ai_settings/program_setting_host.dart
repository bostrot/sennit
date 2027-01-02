import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../localisation.dart';
import 'setting_card.dart';
import 'setting_changes.dart';

/// How long the note about a change a program made stays.
const Duration kProgramSettingNoteTime = Duration(seconds: 8);

/// How long a card that has just appeared takes no tap: it may have been
/// meant for what was there.
const Duration kProgramSettingArmTime = Duration(milliseconds: 700);

/// Over whatever page is open: what a program connected to the MCP server
/// wants to change, to agree to, and what it has changed, with Undo.
///
/// Goes around the app's navigator, under the app lock. There is no overlay
/// up there, so nothing in here has a tooltip or a menu.
class ProgramSettingHost extends ConsumerStatefulWidget {
  const ProgramSettingHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ProgramSettingHost> createState() => _ProgramSettingHostState();
}

class _ProgramSettingHostState extends ConsumerState<ProgramSettingHost> {
  Timer? _away;
  Timer? _arm;
  String? _shown;
  bool _armed = false;

  @override
  void dispose() {
    _away?.cancel();
    _arm?.cancel();
    super.dispose();
  }

  void _showing(String? id) {
    if (id == _shown) return;
    _shown = id;
    _armed = false;
    _arm?.cancel();
    if (id == null) return;
    _arm = Timer(kProgramSettingArmTime, () {
      if (mounted) setState(() => _armed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(programSettingNoteProvider, (_, note) {
      _away?.cancel();
      if (note == null) return;
      _away = Timer(
        kProgramSettingNoteTime,
        () => ref.read(programSettingNoteProvider.notifier).clear(),
      );
    });
    final waiting = ref.watch(waitingSettingChangesProvider).firstOrNull;
    final noted = ref.watch(programSettingNoteProvider);
    // As it is now: Undo on the note turns it into "Undone".
    final note = noted == null
        ? null
        : ref
              .watch(settingChangesProvider)
              .where((c) => c.id == noted.id)
              .firstOrNull;
    final change = waiting ?? note;
    _showing(waiting?.id);
    return Stack(
      children: [
        widget.child,
        if (change != null)
          PositionedDirectional(
            top: 0,
            start: 0,
            end: 0,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Padding(
                    padding: const EdgeInsets.all(WeftSpace.md),
                    child: _Note(
                      key: ValueKey('program-setting-${change.id}'),
                      change: change,
                      armed: waiting == null || _armed,
                      onClose: waiting == null
                          ? ref.read(programSettingNoteProvider.notifier).clear
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({
    super.key,
    required this.change,
    required this.armed,
    required this.onClose,
  });

  final SettingChange change;
  final bool armed;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final client = change.client ?? '';
    final close = onClose;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Material(
        elevation: 6,
        color: context.colors.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: WeftRadius.allLg,
          side: BorderSide(color: context.colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.terminal_rounded, color: context.colors.primary),
                  const SizedBox(width: WeftSpace.sm),
                  Expanded(
                    child: Text(
                      close == null
                          ? l10n.aiSettingProgramAsks(client)
                          : l10n.aiSettingProgramChanged(client),
                      style: context.text.labelLarge,
                    ),
                  ),
                  if (close != null)
                    Semantics(
                      label: l10n.commonClose,
                      button: true,
                      child: IconButton(
                        key: const ValueKey('program-setting-close'),
                        onPressed: close,
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: WeftSpace.sm),
              SettingChangeView(change: change, armed: armed),
            ],
          ),
        ),
      ),
    );
  }
}
