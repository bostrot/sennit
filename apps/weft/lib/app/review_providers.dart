import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/backup/backup_service.dart' show kSennitVersion;
import '../services/review/review_prompt.dart';
import 'providers.dart' show clockProvider;
import 'stores.dart';

/// The store-rating prompt for this build, or null before the stores are
/// open. Overridden in tests.
final reviewPrompterProvider = Provider<ReviewPrompter?>((ref) {
  final stores = storesOrNull(ref);
  if (stores == null) return null;
  return ReviewPrompter(
    stores.settings,
    store: ReviewStore.current,
    version: kSennitVersion,
    clock: () => ref.read(clockProvider)(),
  );
});
