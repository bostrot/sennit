import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/pro_badge.dart';
import '../../app/stores.dart';
import '../../app/tip_providers.dart';
import '../../services/tips/tip.dart';
import 'tip_actions.dart';
import 'tip_picture.dart';
import 'tip_words.dart';

/// Everything Sennit can do that this user has not used yet, and the switch
/// for the tips in the chat list.
///
/// On its own: it reads providers and opens what [tipPagesProvider] names, so
/// it can move to another place in Settings as it is.
class DiscoverPage extends ConsumerStatefulWidget {
  const DiscoverPage({super.key});

  @override
  ConsumerState<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends ConsumerState<DiscoverPage> {
  /// What was on offer when the page opened. Something switched on stays
  /// where it is until the page is opened again, so it can be switched off.
  List<Tip>? _offered;
  Tip? _fits;

  /// Some answers — whether there is a model, another device — come a moment
  /// after the page; what they add goes in where it belongs.
  List<Tip> _update() {
    final now = ref.watch(discoverableTipsProvider);
    final cases = ref.watch(tipCasesProvider);
    final before = _offered;
    final offered = _offered = [
      for (final tip in Tip.values)
        if (now.contains(tip) || (before?.contains(tip) ?? false)) tip,
    ];
    if (_fits == null || !offered.contains(_fits)) {
      _fits = offered
          .where(
            (tip) =>
                cases[tip]!.fits &&
                cases[tip]!.use == TipUse.unused &&
                !cases[tip]!.costsPro,
          )
          .firstOrNull;
    }
    return offered;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final offered = _update();
    final fits = _fits;
    final rest = offered.where((tip) => tip != fits).toList();
    final log = ref.watch(tipLogProvider);
    ref.watch(settingsRevisionProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.discoverTitle)),
      body: LayoutBuilder(
        builder: (context, box) {
          // A window, a tablet: each entry stands by itself, with room.
          final roomy = box.maxWidth >= 560;
          final side = roomy ? WeftSpace.xl : WeftSpace.md;
          return SingleChildScrollView(
            padding: EdgeInsets.only(
              bottom: WeftSpace.xxl + MediaQuery.paddingOf(context).bottom,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: side),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (fits != null) ...[
                        _Heading(l10n.discoverFits),
                        _Fitting(fits, roomy: roomy),
                      ],
                      if (rest.isNotEmpty) ...[
                        _Heading(l10n.discoverUnused),
                        _Entries(rest, roomy: roomy),
                      ],
                      if (offered.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: WeftSpace.xxl,
                          ),
                          child: Text(
                            l10n.discoverNothingLeft,
                            textAlign: TextAlign.center,
                            style: context.text.bodyLarge?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      SizedBox(height: roomy ? WeftSpace.xl : WeftSpace.md),
                      _Panel(
                        child: SwitchListTile(
                          key: const ValueKey('discover-tips-switch'),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: roomy ? WeftSpace.xl : WeftSpace.lg,
                            vertical: roomy ? WeftSpace.sm : WeftSpace.xs,
                          ),
                          title: Text(l10n.discoverTipsSwitch),
                          subtitle: Text(l10n.discoverTipsSwitchHint),
                          value: log?.enabled ?? true,
                          onChanged: log == null
                              ? null
                              : (on) {
                                  log.enabled = on;
                                  ref
                                      .read(settingsRevisionProvider.notifier)
                                      .bump();
                                },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(
      WeftSpace.sm,
      WeftSpace.xl,
      WeftSpace.sm,
      WeftSpace.md,
    ),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: context.text.titleSmall?.copyWith(
          color: context.colors.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surfaceContainerLowest,
    shape: RoundedRectangleBorder(
      borderRadius: WeftRadius.allLg,
      side: BorderSide(
        color: context.colors.outlineVariant.withValues(alpha: 0.5),
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

/// What to do about [tip]: its switch, or its page.
({bool on, VoidCallback act}) _use(
  BuildContext context,
  WidgetRef ref,
  Tip tip,
) {
  final costsPro = ref.watch(
    tipCasesProvider.select((cases) => cases[tip]?.costsPro ?? false),
  );
  if (!tip.oneTap) {
    return (
      on: false,
      act: () => openTipPage(context, ref, tip, costsPro: costsPro),
    );
  }
  final on = tipSwitchOn(ref, tip);
  return (on: on, act: () => switchTip(ref, tip, on: !on));
}

/// The one that fits what this user does, large.
class _Fitting extends ConsumerWidget {
  const _Fitting(this.tip, {required this.roomy});

  final Tip tip;
  final bool roomy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tone = cardTone(context, tipLook(tip).hue);
    final words = tipWords(context, ref, tip);
    final (:on, :act) = _use(context, ref, tip);
    final style = FilledButton.styleFrom(
      backgroundColor: tone.strong,
      foregroundColor: tone.onStrong,
      minimumSize: const Size(0, 44),
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          words.title,
          style: context.text.titleLarge?.copyWith(
            color: tone.ink,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: WeftSpace.xs),
        Text(
          words.body,
          style: context.text.bodyMedium?.copyWith(color: tone.mutedInk),
        ),
        // Nothing to press for one that only says how.
        if (tip != Tip.snooze) ...[
          const SizedBox(height: WeftSpace.md),
          if (tip.oneTap)
            Switch(value: on, onChanged: (_) => act())
          else
            FilledButton(
              style: style,
              onPressed: act,
              child: Text(words.action),
            ),
        ],
      ],
    );
    return Container(
      padding: EdgeInsets.all(roomy ? WeftSpace.xl : WeftSpace.lg),
      decoration: BoxDecoration(
        color: tone.card,
        borderRadius: WeftRadius.allLg,
      ),
      child: large && !roomy
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TipPicture(tip, size: 88, tone: tone),
                text,
              ],
            )
          : Row(
              children: [
                Expanded(child: text),
                SizedBox(width: roomy ? WeftSpace.xl : WeftSpace.md),
                TipPicture(tip, size: roomy ? 132 : 104, tone: tone),
              ],
            ),
    );
  }
}

/// One panel on a phone, one for each where there is room.
class _Entries extends StatelessWidget {
  const _Entries(this.tips, {required this.roomy});

  final List<Tip> tips;
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    if (!roomy) {
      return _Panel(
        child: Column(
          children: [for (final tip in tips) _Entry(tip, roomy: false)],
        ),
      );
    }
    return Column(
      children: [
        for (final (index, tip) in tips.indexed) ...[
          if (index > 0) const SizedBox(height: WeftSpace.md),
          _Panel(child: _Entry(tip, roomy: true)),
        ],
      ],
    );
  }
}

/// Drawn by hand rather than as a `ListTile`, which a computer's theme makes
/// as dense as a menu.
class _Entry extends ConsumerWidget {
  _Entry(this.tip, {required this.roomy}) : super(key: ValueKey(tip));

  final Tip tip;
  final bool roomy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = tipLook(tip);
    final tone = cardTone(context, look.hue);
    final words = tipWords(context, ref, tip);
    final costsPro = ref.watch(
      tipCasesProvider.select((cases) => cases[tip]?.costsPro ?? false),
    );
    final (:on, :act) = _use(context, ref, tip);
    final onlySays = tip == Tip.snooze;
    final icon = roomy ? 56.0 : 44.0;

    return MergeSemantics(
      child: InkWell(
        onTap: onlySays ? null : act,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: roomy ? WeftSpace.xl : WeftSpace.lg,
            vertical: roomy ? WeftSpace.lg : WeftSpace.md,
          ),
          child: Row(
            children: [
              Container(
                width: icon,
                height: icon,
                decoration: BoxDecoration(
                  color: tone.card,
                  borderRadius: BorderRadius.circular(icon * 0.3),
                ),
                child: Icon(look.icon, color: tone.strong, size: icon * 0.54),
              ),
              SizedBox(width: roomy ? WeftSpace.xl : WeftSpace.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: WeftSpace.sm,
                      runSpacing: WeftSpace.xxs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          words.title,
                          style: context.text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (costsPro) const ProBadge(),
                      ],
                    ),
                    SizedBox(height: roomy ? WeftSpace.xs : WeftSpace.xxs),
                    Text(
                      words.body,
                      style: context.text.bodyMedium?.copyWith(
                        color: context.colors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              if (!onlySays) ...[
                SizedBox(width: roomy ? WeftSpace.xl : WeftSpace.md),
                if (tip.oneTap)
                  Switch(value: on, onChanged: (_) => act())
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    color: context.colors.onSurfaceVariant,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
