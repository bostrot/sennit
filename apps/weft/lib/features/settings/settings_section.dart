/// The pieces every privacy-gated settings screen is built from.
///
/// Both started life private inside `endpoints_screen.dart`, which is where the
/// house style for this kind of copy was set: state the cost of switching the
/// thing on, in the sentence next to the switch, in the words the user would
/// use. Weft now has more than one gate of this shape — remote endpoints, and
/// link previews — and a second screen that reinvented the warning box would
/// have drifted from the first within a release.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/advanced_settings.dart';
import '../../app/localisation.dart';

export '../../app/text_prompt_dialog.dart';

/// The red box at the top of a screen that can send something off the device.
///
/// Deliberately not a tooltip, an info icon or an expandable: the whole point
/// is that the reader cannot switch the feature on without having been shown
/// what it costs.
class PrivacyNotice extends StatelessWidget {
  const PrivacyNotice({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      // Named as a warning rather than left as a paragraph. The red box and the
      // shield glyph are the entire signal that this is not more explanatory
      // copy, and both are invisible to a reader — who otherwise hears four
      // sentences of prose indistinguishable from the section blurbs below it.
      label: context.l10n.settingsPrivacyWarningSemantics(message),
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(WeftSpace.md),
        decoration: BoxDecoration(
          color: context.colors.errorContainer.withValues(alpha: 0.5),
          borderRadius: WeftRadius.allMd,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.privacy_tip_outlined,
              size: 20,
              color: context.colors.onErrorContainer,
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Text(
                message,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A switch's title, with the cost of turning it on attached to it.
///
/// A [PrivacyNotice] and the control it gates are unrelated siblings in a
/// `ListView`: the warning is read first only by someone who arrives at the top
/// and walks down. A reader who lands on the switch directly — by a heading
/// jump, by touch exploration, by returning to a screen they have used before —
/// is offered a toggle that undoes end-to-end encryption and told nothing at
/// all.
///
/// Given as the tile's `title` rather than wrapped *around* the tile, and that
/// is the whole reason this is a widget rather than a line at each call site: a
/// `SwitchListTile` forms its own semantics node, so an annotation above it
/// becomes a second node a reader meets separately from the switch it
/// qualifies. Inside the tile it merges, and the warning arrives with the
/// control it is about.
///
/// A hint rather than a longer label because that is what a hint is for: a
/// screen reader says the name and the state first, then what acting on it
/// means. Keep [warning] to the one sentence that would stop someone — the
/// full text is still above, and a hint read on every focus change has to be
/// short enough that it is not skipped by the third visit.
class PrivacyGatedTitle extends StatelessWidget {
  const PrivacyGatedTitle({
    super.key,
    required this.title,
    required this.warning,
  });

  final String title;
  final String warning;

  @override
  Widget build(BuildContext context) =>
      Semantics(hint: warning, child: Text(title));
}

/// A settings section's title and the sentence explaining when to use it.
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({
    super.key,
    required this.title,
    required this.subtitle,
    this.inset = false,
  });

  final String title;
  final String subtitle;

  /// Keeps it off the edges, in a list whose rows have a padding of their
  /// own.
  final bool inset;

  @override
  Widget build(BuildContext context) {
    // One header node carrying both lines. A settings screen is a list of
    // sections, and heading navigation is how a reader skips the six they did
    // not come for — which needs the title to *be* a heading, not a bold run.
    return Semantics(
      header: true,
      container: true,
      label: context.l10n.settingsSectionHeaderSemantics(title, subtitle),
      excludeSemantics: true,
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          inset ? WeftSpace.lg : 0,
          0,
          inset ? WeftSpace.lg : 0,
          WeftSpace.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: context.text.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The plain heading over a group of rows.
class SettingsGroupTitle extends StatelessWidget {
  const SettingsGroupTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(
      WeftSpace.lg,
      WeftSpace.lg,
      WeftSpace.lg,
      WeftSpace.xs,
    ),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: context.text.labelLarge?.copyWith(
          color: context.colors.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// Several groups in one widget, laid out with [SettingsList.groups]. In a
/// [SettingsList] it ends the group before it.
abstract interface class SettingsOwnGroups implements Widget {}

/// Sets one group off from the next where neither has a title.
class SettingsGroupBreak extends StatelessWidget {
  const SettingsGroupBreak({super.key});

  @override
  Widget build(BuildContext context) => switch (context.design.section.form) {
    WeftSectionForm.open => const Divider(height: WeftSpace.lg),
    WeftSectionForm.card => const SizedBox(height: WeftSpace.xs),
  };
}

/// The row a settings page was opened for, from search: the page's
/// [SettingsList] scrolls to it and marks it, and [SettingsAdvanced] parts
/// are open when it sits in one.
class SettingsTarget extends InheritedWidget {
  const SettingsTarget({
    super.key,
    required this.titles,
    this.advanced = false,
    required super.child,
  });

  /// What the row is called. The first that is on the page counts: a row that
  /// only shows while its feature is on is followed by the one that turns the
  /// feature on.
  final List<String> titles;

  final bool advanced;

  static SettingsTarget? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsTarget>();

  @override
  bool updateShouldNotify(SettingsTarget old) =>
      titles != old.titles || advanced != old.advanced;
}

/// The end of a settings page: what few people need, folded away.
///
/// Open from the start with "Show advanced settings" on, or when search leads
/// into it. Closed, it says how many settings inside differ from their
/// default, so nothing the user changed is out of sight. What is running or
/// failing does not belong in here: a page shows it above the fold.
class SettingsAdvanced extends ConsumerStatefulWidget
    implements SettingsOwnGroups {
  const SettingsAdvanced({
    super.key,
    required this.area,
    required this.summary,
    this.inset = false,
    required this.children,
  });

  final AdvancedArea area;

  /// What is inside, in a few words, while nothing there is changed.
  final String summary;

  /// Whether the list around it has a padding at its sides, as in
  /// [SettingsList].
  final bool inset;

  final List<Widget> children;

  @override
  ConsumerState<SettingsAdvanced> createState() => _SettingsAdvancedState();
}

class _SettingsAdvancedState extends ConsumerState<SettingsAdvanced> {
  /// Null until the user folds or unfolds it by hand.
  bool? _open;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final changed = watchChangedAdvancedSettings(
      ref,
    ).where((setting) => setting.area == widget.area).length;
    final open =
        _open ?? (ref.watch(showAdvancedProvider) || _Unfold.of(context));
    final header = MergeSemantics(
      child: Semantics(
        header: true,
        expanded: open,
        child: ListTile(
          key: ValueKey('settings-advanced-${widget.area.name}'),
          contentPadding: widget.inset ? EdgeInsets.zero : null,
          leading: const Icon(Icons.tune_rounded),
          title: Text(l10n.settingsAdvancedTitle),
          subtitle: changed > 0
              ? Text(
                  l10n.settingsAdvancedChanged(changed),
                  style: TextStyle(
                    color: context.colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                )
              : Text(widget.summary),
          trailing: Icon(
            open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          ),
          onTap: () => setState(() => _open = !open),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...SettingsList.groups(context, [
          const SettingsGroupBreak(),
          header,
        ], inset: widget.inset),
        if (open)
          ...SettingsList.groups(context, [
            // Rows before the first title get a card of their own.
            if (widget.children.isNotEmpty &&
                !SettingsList._starts(widget.children.first) &&
                context.design.section.form == WeftSectionForm.card)
              const _GroupStart(),
            ...widget.children,
          ], inset: widget.inset),
      ],
    );
  }
}

/// Opens the folded parts of a list that was opened for a row in one.
class _Unfold extends InheritedWidget {
  const _Unfold({required this.open, required super.child});

  final bool open;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Unfold>()?.open ?? false;

  @override
  bool updateShouldNotify(_Unfold old) => open != old.open;
}

/// Starts a group without showing anything.
class _GroupStart extends StatelessWidget {
  const _GroupStart();

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// A settings screen's list, its groups set off the way the design does it
/// ([WeftSectionStyle]).
///
/// Written like a `ListView`: a [SettingsSectionHeader] or a
/// [SettingsGroupTitle] among [children] starts a group, which runs to the
/// next one. What stands before the first — a warning, a picture — stays on
/// the page.
class SettingsList extends StatelessWidget {
  const SettingsList({
    super.key,
    this.padding = EdgeInsets.zero,
    required this.children,
  });

  final EdgeInsetsGeometry padding;
  final List<Widget> children;

  static bool _starts(Widget child) =>
      child is SettingsSectionHeader ||
      child is SettingsGroupTitle ||
      child is SettingsGroupBreak ||
      child is _GroupStart ||
      child is SettingsOwnGroups;

  /// Only there to keep two groups apart, which their cards do already.
  static bool _separates(Widget child) =>
      child is Divider || child is SizedBox && child.child == null;

  @override
  Widget build(BuildContext context) {
    final grouped = groups(
      context,
      children,
      // A screen either insets the whole list, and its rows have no padding
      // of their own, or the other way round. The card needs the opposite.
      inset: padding.resolve(Directionality.of(context)).left > 0,
    );
    final target = SettingsTarget.maybeOf(context);
    return target == null
        ? ListView(padding: padding, children: grouped)
        : _TargetedList(padding: padding, target: target, children: grouped);
  }

  /// [children] with their groups set off. [inset] says that they stand in a
  /// list with a padding at its sides.
  static List<Widget> groups(
    BuildContext context,
    List<Widget> children, {
    bool inset = false,
  }) => switch (context.design.section.form) {
    WeftSectionForm.open => children,
    WeftSectionForm.card => _grouped(context, children, inset: inset),
  };

  static List<Widget> _grouped(
    BuildContext context,
    List<Widget> children, {
    required bool inset,
  }) {
    final out = <Widget>[];
    var i = 0;
    while (i < children.length && !_starts(children[i])) {
      out.add(children[i++]);
    }
    while (i < children.length) {
      out.add(children[i++]);
      final rows = <Widget>[];
      while (i < children.length && !_starts(children[i])) {
        rows.add(children[i++]);
      }
      while (rows.isNotEmpty && _separates(rows.last)) {
        rows.removeLast();
      }
      while (rows.isNotEmpty && _separates(rows.first)) {
        rows.removeAt(0);
      }
      if (rows.isNotEmpty) {
        out.add(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: inset ? 0 : WeftSpace.md),
            child: Material(
              color: context.colors.surfaceContainer,
              shape: RoundedRectangleBorder(
                borderRadius: context.design.section.radius,
                side: MediaQuery.highContrastOf(context)
                    ? BorderSide(color: context.colors.outline)
                    : BorderSide.none,
              ),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: inset ? WeftSpace.lg : 0,
                  vertical: inset ? WeftSpace.sm : WeftSpace.xs,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: rows,
                ),
              ),
            ),
          ),
        );
      }
      out.add(SizedBox(height: inset ? WeftSpace.xl : WeftSpace.sm));
    }
    return out;
  }
}

/// A settings list opened for one of its rows: scrolls there and marks it for
/// a moment. Every row is built, because one that is not cannot be scrolled
/// to.
class _TargetedList extends StatefulWidget {
  const _TargetedList({
    required this.padding,
    required this.target,
    required this.children,
  });

  final EdgeInsetsGeometry padding;
  final SettingsTarget target;
  final List<Widget> children;

  @override
  State<_TargetedList> createState() => _TargetedListState();
}

class _TargetedListState extends State<_TargetedList>
    with SingleTickerProviderStateMixin {
  final _content = GlobalKey();
  late final AnimationController _fade;
  Rect? _marked;
  Timer? _later;

  /// Whether the folded parts are open: from the start when the row is known
  /// to be in one, else once it was not found in the open.
  late bool _unfold = widget.target.advanced;

  @override
  void initState() {
    super.initState();
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    );
    _afterFrame(() {
      if (_find()) return;
      setState(() => _unfold = true);
      _afterFrame(() {
        if (_find()) return;
        // Some rows are there only once the page has asked the system or the
        // server something.
        _later = Timer(const Duration(milliseconds: 600), () {
          if (!_find(orNear: true) && !widget.target.advanced) {
            setState(() => _unfold = false);
          }
        });
      });
    });
  }

  void _afterFrame(VoidCallback then) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) then();
      });

  @override
  void dispose() {
    _later?.cancel();
    _fade.dispose();
    super.dispose();
  }

  /// Goes to the row; with [orNear], to the one it depends on when it is not
  /// there.
  bool _find({bool orNear = false}) {
    final content = _content.currentContext;
    if (!mounted || content == null) return false;
    final titles = widget.target.titles;
    for (final title in orNear ? titles : titles.take(1)) {
      final text = _textIn(content as Element, title);
      if (text == null) continue;
      final row = _rowOf(text);
      final box = row.findRenderObject();
      final area = content.findRenderObject();
      if (box is! RenderBox || area is! RenderBox || !box.hasSize) continue;
      unawaited(Scrollable.ensureVisible(row, alignment: 0.3));
      setState(
        () =>
            _marked = box.localToGlobal(Offset.zero, ancestor: area) & box.size,
      );
      unawaited(_fade.forward(from: 0));
      // The keyboard and a screen reader go on from the row as well.
      final focus = Focus.maybeOf(text);
      if (focus != null && focus is! FocusScopeNode) focus.requestFocus();
      if (SemanticsBinding.instance.semanticsEnabled) {
        text.findRenderObject()?.sendSemanticsEvent(const FocusSemanticEvent());
      }
      return true;
    }
    return false;
  }

  static Element? _textIn(Element root, String title) {
    Element? found;
    void visit(Element element) {
      if (found != null) return;
      final widget = element.widget;
      if (widget is Offstage && widget.offstage) return;
      if (widget is Text &&
          (widget.data ?? widget.textSpan?.toPlainText()) == title) {
        found = element;
        return;
      }
      element.visitChildren(visit);
    }

    root.visitChildren(visit);
    return found;
  }

  /// The whole row a title stands in, or the title when it stands alone.
  static Element _rowOf(Element text) {
    Element? row;
    text.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is ListTile ||
          widget is SettingsSectionHeader ||
          widget is SettingsGroupTitle) {
        row = element;
        return false;
      }
      return element.widget is! _TargetedList;
    });
    return row ?? text;
  }

  @override
  Widget build(BuildContext context) {
    final marked = _marked;
    return SingleChildScrollView(
      padding: widget.padding,
      child: Stack(
        key: _content,
        children: [
          _Unfold(
            open: _unfold,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: widget.children,
            ),
          ),
          if (marked != null)
            Positioned.fromRect(
              rect: marked.inflate(2),
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: _fade.drive(
                    Tween<double>(
                      begin: 1,
                      end: 0,
                    ).chain(CurveTween(curve: const Interval(0.7, 1))),
                  ),
                  child: DecoratedBox(
                    key: const ValueKey('settings-target-mark'),
                    decoration: BoxDecoration(
                      color: context.colors.primary.withValues(alpha: 0.12),
                      borderRadius: WeftRadius.allMd,
                      border: Border.all(
                        color: context.colors.primary,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One network, and whether a privacy gate lets it through.
///
/// Every gate of this shape has the same escape hatch under it — previews for
/// the group chat, nothing for the one conversation that must leave no trace —
/// and the row was written twice before it was written here. The switch reads
/// *allowed*, not *excluded*, because a list of switches where on means "no"
/// is a list nobody parses correctly at a glance.
class NetworkToggleRow extends StatelessWidget {
  const NetworkToggleRow({
    super.key,
    required this.network,
    required this.allowed,
    required this.onChanged,
  });

  final ChatNetwork network;
  final bool allowed;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      // The tile is one merged node, and the title beside the glyph is already
      // the network's name — a labelled glyph here reads "WhatsApp, WhatsApp".
      secondary: NetworkGlyph(network: network, size: 28, semanticsLabel: ''),
      title: Text(network.label),
      value: allowed,
      onChanged: onChanged,
      contentPadding: EdgeInsets.zero,
    );
  }
}

/// What a settings screen shows instead of a list it could not load.
///
/// An empty list and a failed load look identical, and only one of them means
/// "there is nothing here" — so every screen that fetches from the homeserver
/// renders this instead, with the failure's own sentence and a way to retry.
class SettingsMessage extends StatelessWidget {
  const SettingsMessage({super.key, required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: WeftSpace.lg),
            OutlinedButton(
              onPressed: onRetry,
              child: Text(context.l10n.settingsTryAgain),
            ),
          ],
        ),
      ),
    );
  }
}
