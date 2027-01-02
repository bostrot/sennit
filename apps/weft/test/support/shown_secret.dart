import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/secret_on_screen.dart';

/// What keeps a secret under it out of screenshots right now.
final Finder shownSecret = find.byWidgetPredicate(
  (widget) => widget is SecretOnScreen && widget.secret,
  description: 'a secret kept out of screenshots',
);
