import 'package:weft_design/weft_design.dart';

import '../inbox_layout.dart';
import 'bold_layout.dart';
import 'clean_layout.dart';
import 'now_layout.dart';
import 'rail_layout.dart';

/// Which arrangement each design uses: the one table that maps a design's
/// name to widgets.
InboxLayout inboxLayoutOf(WeftDesign design) => switch (design) {
  WeftDesign.current => const RailInboxLayout(),
  WeftDesign.clean => const CleanInboxLayout(),
  WeftDesign.bold => const BoldInboxLayout(),
  WeftDesign.now => const NowInboxLayout(),
};
