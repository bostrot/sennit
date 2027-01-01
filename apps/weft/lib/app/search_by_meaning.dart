import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';

import 'ai_sources.dart';
import 'localisation.dart';
import 'search_providers.dart';
import 'sennit_ai_search.dart';
import 'stores.dart';

/// "Search by meaning, too?": what is sent for it, and which chats may be.
///
/// Three equal answers and none chosen beforehand. Closing the sheet is not
/// an answer: nothing is sent, and the question stays where it was.
Future<void> askSearchByMeaning(BuildContext context) async {
  // Kept from before the sheet: a tip's card that opened it is gone by the
  // time of the answer.
  final container = ProviderScope.containerOf(context, listen: false);
  final answer = await showModalBottomSheet<AiSearchConsent>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => const _AskSheet(),
  );
  if (answer != null) answerSearchByMeaning(container, answer);
}

/// What is sent, to whom, and that encrypted chats are part of it always
/// shows; the rest unfolds.
class _AskSheet extends StatefulWidget {
  const _AskSheet();

  @override
  State<_AskSheet> createState() => _AskSheetState();
}

class _AskSheetState extends State<_AskSheet> {
  bool _more = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget button(AiSearchConsent consent, String label) => Padding(
      padding: const EdgeInsets.only(top: WeftSpace.sm),
      child: OutlinedButton(
        key: ValueKey('search-meaning-${consent.id}'),
        onPressed: () => Navigator.of(context).pop(consent),
        child: Text(label, textAlign: TextAlign.center),
      ),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          0,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: Column(
          key: const ValueKey('search-meaning-sheet'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.searchMeaningAskTitle,
                style: context.text.titleLarge,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            Text(l10n.searchMeaningAskBody, style: context.text.bodyMedium),
            const SizedBox(height: WeftSpace.sm),
            Text(
              l10n.searchMeaningAskEncrypted(l10n.searchMeaningAll),
              style: context.text.bodyMedium,
            ),
            if (_more) ...[
              const SizedBox(height: WeftSpace.sm),
              Text(
                l10n.searchMeaningAskMore,
                key: const ValueKey('search-meaning-more'),
                style: context.text.bodyMedium,
              ),
              const SizedBox(height: WeftSpace.md),
            ] else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('search-meaning-show-more'),
                  onPressed: () => setState(() => _more = true),
                  child: Text(l10n.searchMeaningAskShowMore),
                ),
              ),
            button(AiSearchConsent.all, l10n.searchMeaningAll),
            button(AiSearchConsent.unencrypted, l10n.searchMeaningUnencrypted),
            button(AiSearchConsent.declined, l10n.commonNotNow),
          ],
        ),
      ),
    );
  }
}

/// Search by meaning on Sennit AI, in one row of the settings: how far it is,
/// which chats it covers, and why it stands still when it does. A tap asks
/// again which chats may be used. Nothing at all where search does not run
/// on Sennit AI.
class SearchByMeaningTile extends ConsumerWidget {
  const SearchByMeaningTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final asks = ref.watch(searchByMeaningAsksProvider);
    final settings = ref.watch(storesProvider).settings;
    final consent = aiSearchConsentOf(settings);
    final provider = ref.watch(embeddingProviderProvider);
    final hosted = provider?.modelId == SennitAi.embedModel;
    if (!asks && !hosted && !ref.watch(searchByMeaningOffProvider)) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final backfill = hosted ? ref.watch(embeddingBackfillProvider) : null;
    final failure = ref.watch(semanticSearchErrorProvider);

    return ListenableBuilder(
      listenable: Listenable.merge([backfill, failure]),
      builder: (context, _) {
        final error = failure.value;
        final stuck =
            backfill?.pausedReason ??
            (error == null ? null : sennitAiSearchFailure(l10n, error));
        final percent = ((backfill?.indexed ?? 0) * 100).floor();
        final status = backfill == null
            ? l10n.aiSourceOff
            : stuck != null
            ? l10n.searchMeaningUnavailable(stuck)
            : switch (backfill.hold) {
                EmbeddingHold.conditions => l10n.searchMeaningWaiting(percent),
                EmbeddingHold.budget => l10n.searchMeaningBudget(percent),
                null when backfill.pending > 0 => l10n.searchMeaningPreparing(
                  percent,
                ),
                null => l10n.searchMeaningReady,
              };
        final covers = switch (consent) {
          AiSearchConsent.all => l10n.searchMeaningAll,
          AiSearchConsent.unencrypted => l10n.searchMeaningUnencrypted,
          _ => null,
        };
        return ListTile(
          key: const ValueKey('ai-search-meaning'),
          leading: const Icon(Icons.manage_search_rounded),
          title: Text(l10n.searchMeaningTitle),
          subtitle: Text(
            covers == null || backfill == null
                ? status
                // l10n-ignore: two translated lines, one under the other.
                : '$status\n$covers',
          ),
          trailing: stuck == null
              ? const Icon(Icons.chevron_right_rounded)
              : TextButton(
                  key: const ValueKey('ai-search-meaning-retry'),
                  onPressed: () {
                    failure.value = null;
                    unawaited(backfill?.retryNow());
                  },
                  child: Text(l10n.searchIndexingRetry),
                ),
          onTap: () => unawaited(askSearchByMeaning(context)),
        );
      },
    );
  }
}
