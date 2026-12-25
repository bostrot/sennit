import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/localisation.dart';
import '../../services/siri/siri_messaging.dart';

/// Reading and answering messages by Siri, on an iPhone: asks the system once,
/// and afterwards says how it was answered. Nothing where there is no Siri.
class SiriTile extends StatefulWidget {
  const SiriTile({super.key});

  @override
  State<SiriTile> createState() => _SiriTileState();
}

class _SiriTileState extends State<SiriTile> {
  String? _status;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final status = await siriAuthorization();
    if (mounted) setState(() => _status = status);
  }

  Future<void> _ask() async {
    await requestSiriAuthorization();
    if (mounted) await _read();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final open = _status == 'notDetermined';
    if (_status == null) return const SizedBox.shrink();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(l10n.siriTitle),
      subtitle: Text(
        open
            ? l10n.siriBody
            : _status == 'authorized'
            ? l10n.siriAllowed
            : l10n.siriDenied,
      ),
      trailing: open ? const Icon(Icons.chevron_right_rounded) : null,
      onTap: open ? () => unawaited(_ask()) : null,
    );
  }
}
