import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/l10n_labels.dart';
import 'package:weft/l10n/gen/app_l10n.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  test('the call lines are shown in the reader\'s language', () {
    final l10n = lookupAppL10n(const Locale('de'));
    expect(l10n.eventBody(callStartedBody), '📞 Anruf gestartet');
    expect(l10n.eventBody(callEndedBody), '📞 Anruf beendet');
    expect(l10n.eventBody(callDeclinedBody), '📞 Anruf abgelehnt');
    expect(l10n.eventBody('📅 Lunch'), '📅 Lunch');
  });
}
