import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/review/review_prompt.dart';
import 'a11y.dart' show showWeftMessage;
import 'attention_providers.dart';
import 'localisation.dart';
import 'review_providers.dart';

final Uri _repository = Uri.parse('https://github.com/bostrot/sennit');
final Uri _playPage = Uri.parse(
  'https://play.google.com/store/apps/details?id=com.bostrot.weft',
);
final Uri _appStorePage = Uri.parse(
  'https://apps.apple.com/app/id6804951341?action=write-review',
);

/// Where somebody says that they like Sennit: this store's page for a copy
/// out of a store, GitHub for any other. A store's copy never leads to
/// GitHub.
Uri praisePageFor(ReviewStore store) => switch (store) {
  ReviewStore.play => _playPage,
  ReviewStore.appStore => _appStorePage,
  ReviewStore.none => _repository,
};

final praiseStoreProvider = Provider<ReviewStore>(
  (ref) => ref.watch(reviewPrompterProvider)?.store ?? ReviewStore.current,
);

/// Opens [praisePageFor] this copy. On GitHub it settles the note about the
/// star.
Future<void> openPraisePage(BuildContext context, WidgetRef ref) async {
  final failed = context.l10n.chatLinkNoHandler;
  final store = ref.read(praiseStoreProvider);
  final attention = ref.read(attentionProvider.notifier);
  var opened = false;
  try {
    opened = await launchUrl(
      praisePageFor(store),
      mode: LaunchMode.externalApplication,
    );
  } on Exception {
    opened = false;
  }
  if (opened) {
    if (store == ReviewStore.none) attention.starOpened();
  } else if (context.mounted) {
    showWeftMessage(context, failed);
  }
}
