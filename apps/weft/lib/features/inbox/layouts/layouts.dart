import 'package:weft_design/weft_design.dart';

import '../inbox_layout.dart';
import 'rail_layout.dart';

/// Which arrangement each design uses: the one table that maps a design's
/// name to widgets.
InboxLayout inboxLayoutOf(WeftDesign design) => switch (design) {
  WeftDesign.current ||
  WeftDesign.clean ||
  WeftDesign.bold ||
  WeftDesign.now => const RailInboxLayout(),
};
