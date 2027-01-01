import 'package:flutter/material.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';

/// How the photos and videos of one message go out: at a quality, or as
/// files.
typedef MediaChoice = ({MediaQuality? quality, bool asFile});

/// The small button on the preview that changes the quality for this one
/// message.
class MediaQualityButton extends StatelessWidget {
  const MediaQualityButton({
    super.key,
    required this.current,
    required this.onPick,
  });

  /// What is chosen now. Never without a quality unless it is as a file.
  final MediaChoice current;
  final ValueChanged<MediaChoice> onPick;

  static String _label(AppL10n l10n, MediaChoice choice) => choice.asFile
      ? l10n.mediaQualityAsFile
      : l10n.mediaQualityLabel(choice.quality!);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final label = _label(l10n, current);

    // One node, as `SendNetworkChip` explains.
    return MergeSemantics(
      child: PopupMenuButton<MediaChoice>(
        key: const ValueKey('media-quality'),
        tooltip: l10n.attachmentQualityTooltip(label),
        onSelected: onPick,
        itemBuilder: (context) => [
          for (final choice in <MediaChoice>[
            for (final quality in MediaQuality.values)
              (quality: quality, asFile: false),
            (quality: null, asFile: true),
          ])
            PopupMenuItem(
              value: choice,
              child: Semantics(
                selected: choice == current,
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_label(l10n, choice)),
                          Text(
                            choice.asFile
                                ? l10n.mediaQualityAsFileHint
                                : l10n.mediaQualityHint(choice.quality!),
                            style: context.text.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    // Kept free on every row, so the words line up.
                    Opacity(
                      opacity: choice == current ? 1 : 0,
                      child: Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: colors.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
        child: WeftTapTarget(
          child: Container(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.md,
              WeftSpace.xs,
              WeftSpace.sm,
              WeftSpace.xs,
            ),
            decoration: BoxDecoration(
              borderRadius: WeftRadius.pill,
              border: Border.all(color: context.palette.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // The tooltip says it already.
                ExcludeSemantics(
                  child: Text(label, style: context.text.labelMedium),
                ),
                const SizedBox(width: WeftSpace.xxs),
                Icon(
                  Icons.expand_more_rounded,
                  size: 16,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
