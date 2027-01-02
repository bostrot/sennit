import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';

/// The inside of a bubble for a picture message (MMS) whose content is not
/// here: that there is one, and why it cannot be seen.
class MmsPlaceholderContent extends StatelessWidget {
  const MmsPlaceholderContent({
    super.key,
    required this.mms,
    required this.own,
  });

  final MmsPlaceholder mms;
  final bool own;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = context.palette.mutedOnBubble(own);
    final hint = _hint(l10n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              switch (mms.state) {
                MmsState.waiting => Icons.image_outlined,
                MmsState.expired => Icons.image_not_supported_outlined,
                MmsState.empty => Icons.chat_bubble_outline,
              },
              size: 16,
              color: muted,
            ),
            const SizedBox(width: WeftSpace.xs),
            Flexible(
              child: Text(
                l10n.mmsState(mms.state),
                style: context.text.bodyMedium?.copyWith(
                  fontStyle: FontStyle.italic,
                  color: muted,
                ),
              ),
            ),
          ],
        ),
        if (hint != null) ...[
          const SizedBox(height: 2),
          Text(hint, style: context.text.bodySmall?.copyWith(color: muted)),
        ],
      ],
    );
  }

  String? _hint(AppL10n l10n) {
    final until = mms.expiresAt;
    if (mms.state != MmsState.expired || until == null) return null;
    return l10n.mmsExpiredHint(DateFormat.yMMMd().format(until.toLocal()));
  }
}
