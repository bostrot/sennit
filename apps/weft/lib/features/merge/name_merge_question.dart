import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../data/name_merges.dart';
import 'name_merge_chat.dart';

/// Asks which of the chats in [merge] do not belong to the contact, who is
/// called [name] here. Empty when the user is not sure, and null when they
/// went back.
Future<Set<NetworkHandle>?> askWhoDoesNotBelong(
  BuildContext context,
  NameMerge merge, {
  required String name,
}) => Navigator.of(context).push(
  MaterialPageRoute<Set<NetworkHandle>>(
    builder: (_) => NameMergeQuestion(merge: merge, name: name),
  ),
);

class NameMergeQuestion extends StatefulWidget {
  const NameMergeQuestion({super.key, required this.merge, required this.name});

  final NameMerge merge;
  final String name;

  static const separateKey = ValueKey('name-merge-separate');
  static const unsureKey = ValueKey('name-merge-unsure');

  @override
  State<NameMergeQuestion> createState() => _NameMergeQuestionState();
}

class _NameMergeQuestionState extends State<NameMergeQuestion> {
  /// By place in [NameMerge.parts]. What more than the name holds together is
  /// picked together.
  final Set<int> _picked = {};

  void _pick(int part) => setState(
    () => _picked.contains(part) ? _picked.remove(part) : _picked.add(part),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parts = widget.merge.parts;
    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.nameMergesSeparate)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.nameMergesWhich(widget.name),
                style: context.text.titleLarge,
              ),
            ),
            const SizedBox(height: WeftSpace.sm),
            Text(l10n.nameMergesWhichHint, style: quiet),
            const SizedBox(height: WeftSpace.lg),
            for (final (index, part) in parts.indexed)
              _Choice(
                chats: part,
                renamed: widget.merge.renamed,
                picked: _picked.contains(index),
                onTap: () => _pick(index),
              ),
            const SizedBox(height: WeftSpace.sm),
            FilledButton(
              key: NameMergeQuestion.separateKey,
              onPressed: _picked.isEmpty || _picked.length == parts.length
                  ? null
                  : () => Navigator.of(
                      context,
                    ).pop({for (final index in _picked) ...parts[index]}),
              child: Text(l10n.nameMergesSeparate),
            ),
            const SizedBox(height: WeftSpace.xl),
            Text(l10n.nameMergesUnsureHint, style: quiet),
            const SizedBox(height: WeftSpace.sm),
            OutlinedButton(
              key: NameMergeQuestion.unsureKey,
              onPressed: () => Navigator.of(context).pop(<NetworkHandle>{}),
              child: Text(l10n.nameMergesUnsure),
            ),
          ],
        ),
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.chats,
    required this.renamed,
    required this.picked,
    required this.onTap,
  });

  final List<NetworkHandle> chats;
  final Map<String, String> renamed;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: WeftSpace.md),
    clipBehavior: Clip.antiAlias,
    child: MergeSemantics(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
            WeftSpace.sm,
            WeftSpace.md,
            WeftSpace.lg,
            WeftSpace.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(value: picked, onChanged: (_) => onTap()),
              const SizedBox(width: WeftSpace.xs),
              Expanded(
                child: Column(
                  spacing: WeftSpace.md,
                  children: [
                    for (final chat in chats)
                      NameMergeChat(chat: chat, renamedFrom: renamed[chat.id]),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
