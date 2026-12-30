import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../inbox_layout.dart';

/// The rail beside one column: header, statuses, filters, then what waits.
class RailInboxLayout extends InboxLayout {
  const RailInboxLayout();

  @override
  List<Widget> above(BuildContext context, InboxParts parts) => [
    parts.header,
    Padding(
      padding: const EdgeInsetsDirectional.only(top: WeftSpace.md),
      child: parts.status,
    ),
    parts.filters,
    parts.archiveNote,
    // Under the filters and above the conversations, so it is the first row
    // of the list rather than a fifth thing in the header — and so a request
    // cannot be filtered away by a rail selection the user made for another
    // purpose.
    parts.requests,
    // Replies waiting in threads, which the rows below do not show.
    parts.threads,
    // The AI companion, while the user has it on.
    parts.companion,
  ];
}
