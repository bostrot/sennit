import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'package:weft_store/weft_store.dart';

import '../../app/app_icon.dart';
import '../../app/emoji_only.dart';
import '../../app/hidden_messages.dart';
import '../../app/localisation.dart';

import '../../app/settings.dart';
import '../../app/stores.dart';
import '../../app/text_size.dart';
import '../../services/attachments/local_media_storage.dart';
import 'design_picker.dart';
import 'look_screen.dart';

/// The most of a phone's height the appearance sheet takes.
const double appearanceSheetMaxHeightFactor = 0.9;

/// Live theme controls: mode, accent and density.
///
/// Everything applies instantly — picking a theme you then have to confirm is
/// a needless step when the whole app is visible behind the sheet.
///
/// [anchorContext] is the control this was opened from, where there is one. On
/// a Mac that turns the panel into a popover hanging off that button, which is
/// what the system does for a short set of live controls — and it keeps the
/// window visible behind it, which is the whole point of applying instantly.
Future<void> showAppearanceSheet(
  BuildContext context, {
  BuildContext? anchorContext,
}) {
  return showWeftPanel<void>(
    context: context,
    anchorContext: anchorContext,
    showDragHandle: true,
    isScrollControlled: true,
    width: 460,
    // Long, and longer at large text sizes: kept short of the top of a phone
    // so there is always barrier above it to tap away.
    maxHeightFactor: appearanceSheetMaxHeightFactor,
    builder: (_) => const _AppearanceSheet(),
  );
}

class _AppearanceSheet extends StatelessWidget {
  const _AppearanceSheet();

  @override
  Widget build(BuildContext context) {
    // Scrolls: at twice the text size the sheet is taller than a phone.
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          // A phone's bottom sheet has a drag handle above this and needs no top
          // padding. A desktop panel has neither, and its heading was landing
          // flush against — and above — the panel's own top edge.
          padding: EdgeInsetsDirectional.fromSTEB(
            WeftSpace.xl,
            context.isDesktop ? WeftSpace.lg : 0,
            WeftSpace.xl,
            WeftSpace.xl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.commonAppearance,
                      style: context.text.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  // A visible way out on a phone, where the sheet has no back
                  // button and iOS has no back gesture for it. A desktop panel
                  // closes with Escape or a click outside.
                  if (!context.isDesktop) const CloseButton(),
                ],
              ),
              SizedBox(height: context.isDesktop ? WeftSpace.lg : WeftSpace.xl),

              if (WeftDesign.offered.length > 1) ...[
                _SheetHeading(context.l10n.appearanceDesign),
                const SizedBox(height: WeftSpace.md),
                const DesignPicker(),
                const SizedBox(height: WeftSpace.xl),
              ],

              _SheetHeading(context.l10n.appearanceThemeHeading),
              const SizedBox(height: WeftSpace.sm),
              const ThemeModePicker(),
              const SizedBox(height: WeftSpace.xl),

              _SheetHeading(context.l10n.appearanceAccentHeading),
              const SizedBox(height: WeftSpace.md),
              const AccentPicker(),
              const SizedBox(height: WeftSpace.xl),

              if (appIconSupported) ...[
                const AppIconPicker(),
                const SizedBox(height: WeftSpace.xl),
              ],

              const TextSizeControl(),
              const SizedBox(height: WeftSpace.md),
              ListTile(
                key: const ValueKey('appearance-more'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.tune_rounded),
                title: Text(context.l10n.appearanceMoreTitle),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  final navigator = Navigator.of(context);
                  navigator.pop();
                  unawaited(
                    navigator.push(
                      MaterialPageRoute<void>(
                        builder: (_) => const LookScreen(),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Light, dark, the device's or black.
///
/// Wrapped, and glyph-only where the labels do not fit. Four
/// labelled segments need about 460 points; in a 420-point panel
/// Flutter's answer is to break every label mid-word — "Au to",
/// "Lig ht", "A M OL ED" — which is worse than no label at all,
/// and each segment still carries its name as a tooltip.
class ThemeModePicker extends ConsumerWidget {
  const ThemeModePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final notifier = ref.read(appearanceProvider.notifier);
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelled = _themeLabelsFit(context, constraints.maxWidth);
        return SegmentedButton<WeftThemeMode>(
          showSelectedIcon: false,
          segments: [
            for (final (mode, icon, label) in _themeSegments(context.l10n))
              ButtonSegment(
                value: mode,
                icon: Icon(icon, size: context.isDesktop ? 15 : 18),
                label: labelled ? Text(label) : null,
                tooltip: label,
              ),
          ],
          style: context.isDesktop
              ? SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: WeftSpace.sm,
                    vertical: 4,
                  ),
                  textStyle: context.text.labelMedium,
                )
              : null,
          selected: {appearance.mode},
          onSelectionChanged: (s) => notifier.setMode(s.first),
        );
      },
    );
  }
}

/// The accent colours.
class AccentPicker extends ConsumerWidget {
  const AccentPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final notifier = ref.read(appearanceProvider.notifier);
    return Wrap(
      spacing: WeftSpace.md,
      runSpacing: WeftSpace.md,
      children: [
        for (final preset in weftAccentPresets)
          _SwatchButton(
            color: preset.color,
            name: preset.name,
            selected: preset.color.toARGB32() == appearance.seed.toARGB32(),
            onTap: () => notifier.setSeed(preset.color),
          ),
      ],
    );
  }
}

/// How far apart rows stand.
class DensityControl extends ConsumerWidget {
  const DensityControl({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final notifier = ref.read(appearanceProvider.notifier);
    return Slider(
      value: appearance.densityScale,
      min: -2,
      max: 2,
      divisions: 4,
      label: _densityLabel(context.l10n, appearance.densityScale),
      // Without this a reader hears "minus two" through "two", which
      // are not the units the setting is in — the human words exist
      // already and lived only in the visual value indicator, the one
      // place a reader cannot go.
      semanticFormatterCallback: (value) => _densityLabel(context.l10n, value),
      onChanged: notifier.setDensity,
    );
  }
}

/// Whether the rail shows several networks at once.
class SeveralNetworksToggle extends ConsumerWidget {
  const SeveralNetworksToggle({super.key, this.contentPadding});

  /// Zero in a list that has a padding of its own.
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    return SwitchListTile(
      contentPadding: contentPadding,
      title: Text(context.l10n.appearanceRailMultiSelectTitle),
      subtitle: Text(context.l10n.appearanceRailMultiSelectSubtitle),
      value: _railMultiSelect(ref),
      onChanged: (value) {
        ref
            .read(storesProvider)
            .settings
            .setBool(WeftSettings.railMultiSelect, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether "Message deleted" rows are left out of chats.
class HideDeletedToggle extends ConsumerWidget {
  const HideDeletedToggle({super.key, this.contentPadding});

  /// Zero in a list that has a padding of its own.
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    return SwitchListTile(
      contentPadding: contentPadding,
      title: Text(context.l10n.appearanceHideDeletedTitle),
      subtitle: Text(context.l10n.appearanceHideDeletedSubtitle),
      value: ref.watch(hideDeletedMessagesProvider),
      onChanged: (value) {
        ref
            .read(storesProvider)
            .settings
            .setBool(WeftSettings.hideDeletedMessages, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether a message of only emoji has a bubble.
class EmojiBubbleToggle extends ConsumerWidget {
  const EmojiBubbleToggle({super.key, this.contentPadding});

  /// Zero in a list that has a padding of its own.
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    return SwitchListTile(
      contentPadding: contentPadding,
      title: Text(context.l10n.appearanceEmojiBubbleTitle),
      subtitle: Text(context.l10n.appearanceEmojiBubbleSubtitle),
      value: ref.watch(emojiOnlyBubbleProvider),
      onChanged: (value) {
        ref
            .read(storesProvider)
            .settings
            .setBool(WeftSettings.emojiOnlyBubble, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether GIFs move by themselves.
class MediaAutoplayToggle extends ConsumerWidget {
  const MediaAutoplayToggle({super.key, this.contentPadding});

  /// Zero in a list that has a padding of its own.
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    return SwitchListTile(
      contentPadding: contentPadding,
      title: Text(context.l10n.appearanceAutoplayTitle),
      subtitle: Text(context.l10n.appearanceAutoplaySubtitle),
      value: ref.watch(mediaAutoplayProvider),
      onChanged: (value) {
        ref
            .read(storesProvider)
            .settings
            .setBool(WeftSettings.mediaAutoplay, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// The app icon: one tile per [AppIconVariant], drawn from the same
/// pictures the platforms show.
///
/// Public for the tests, which pump it on its own with a fake platform.
class AppIconPicker extends ConsumerWidget {
  const AppIconPicker({super.key, this.heading = true});

  /// Whether it says what it is; off under a title that does.
  final bool heading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final current = ref.watch(appIconProvider).value;
    final hint = switch (defaultTargetPlatform) {
      TargetPlatform.android => l10n.appearanceAppIconHintAndroid,
      TargetPlatform.macOS => l10n.appearanceAppIconHintMacos,
      _ => null,
    };

    Future<void> select(AppIconVariant variant) async {
      final messenger = ScaffoldMessenger.maybeOf(context);
      final failed = l10n.appearanceAppIconFailed;
      final ok = await ref.read(appIconProvider.notifier).select(variant);
      if (!ok) messenger?.showSnackBar(SnackBar(content: Text(failed)));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading) ...[
          _SheetHeading(l10n.appearanceAppIcon),
          const SizedBox(height: WeftSpace.md),
        ],
        Wrap(
          spacing: WeftSpace.md,
          runSpacing: WeftSpace.md,
          children: [
            for (final variant in AppIconVariant.values)
              _AppIconTile(
                variant: variant,
                name: appIconName(l10n, variant),
                selected: variant == current,
                onTap: () => select(variant),
              ),
          ],
        ),
        if (hint != null) ...[
          const SizedBox(height: WeftSpace.sm),
          Text(
            hint,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// [variant]'s name, as the picker reads it out.
String appIconName(AppL10n l10n, AppIconVariant variant) => switch (variant) {
  AppIconVariant.standard => l10n.appIconDefault,
  AppIconVariant.dark => l10n.appIconDark,
  AppIconVariant.light => l10n.appIconLight,
  AppIconVariant.mono => l10n.appIconMono,
  AppIconVariant.sunset => l10n.appIconSunset,
  AppIconVariant.forest => l10n.appIconForest,
  AppIconVariant.grape => l10n.appIconGrape,
};

class _AppIconTile extends StatelessWidget {
  const _AppIconTile({
    required this.variant,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final AppIconVariant variant;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final size = context.isDesktop ? 44.0 : 56.0;
    return Tooltip(
      message: name,
      child: WeftFocusable(
        selected: selected,
        label: name,
        onTap: onTap,
        borderRadius: BorderRadius.circular(size * 0.25),
        child: AnimatedContainer(
          duration: context.motion.fast,
          curve: context.motion.spring,
          width: size,
          height: size,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size * 0.25),
            border: Border.all(
              color: selected ? context.colors.primary : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: Image.asset(
            variant.asset,
            key: ValueKey('app-icon-${variant.wireName}'),
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            // The picture's own rounded square, at the size it is drawn.
            cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
          ),
        ),
      ),
    );
  }
}

/// The app's text size, with a preview.
class TextSizeControl extends StatelessWidget {
  const TextSizeControl({super.key, this.heading = true});

  /// Whether it says what it is; off under a title that does.
  final bool heading;

  @override
  Widget build(BuildContext context) => _TextSizeSlider(
    setting: WeftSettings.textScale,
    title: context.l10n.appearanceTextSize,
    heading: heading,
  );
}

/// Message text's own size on top of the app's, with a preview.
class MessageTextSizeControl extends StatelessWidget {
  const MessageTextSizeControl({super.key, this.heading = true});

  final bool heading;

  @override
  Widget build(BuildContext context) => _TextSizeSlider(
    setting: WeftSettings.messageTextScale,
    title: context.l10n.appearanceMessageTextSize,
    heading: heading,
  );
}

/// One of the two text sizes.
///
/// The slider holds its value while it is dragged and stores it on release.
/// Applied live, every step would re-lay-out the whole app behind the sheet
/// and the sheet itself, moving the slider out from under the finger; the
/// preview is what follows the drag instead.
class _TextSizeSlider extends ConsumerStatefulWidget {
  const _TextSizeSlider({
    required this.setting,
    required this.title,
    required this.heading,
  });

  final String setting;
  final String title;
  final bool heading;

  @override
  ConsumerState<_TextSizeSlider> createState() => _TextSizeSliderState();
}

class _TextSizeSliderState extends ConsumerState<_TextSizeSlider> {
  double? _dragged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final app = widget.setting == WeftSettings.textScale;
    final double appScale = ref.watch(textScaleProvider);
    final double messageScale = ref.watch(messageTextScaleProvider);
    final double value = _dragged ?? (app ? appScale : messageScale);
    String percent(double value) =>
        l10n.appearanceTextSizePercent((value * 100).round());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.heading)
          Row(
            children: [
              Expanded(child: _SheetHeading(widget.title)),
              Text(percent(value), style: context.text.labelLarge),
            ],
          ),
        Row(
          children: [
            Expanded(
              child: Semantics(
                label: widget.title,
                child: Slider(
                  key: ValueKey(widget.setting),
                  value: value,
                  min: kTextScaleMin,
                  max: kTextScaleMax,
                  divisions: kTextScaleDivisions,
                  label: percent(value),
                  semanticFormatterCallback: percent,
                  onChanged: (v) => setState(() => _dragged = v),
                  onChangeEnd: (v) {
                    writeTextScale(ref, widget.setting, v);
                    setState(() => _dragged = null);
                  },
                ),
              ),
            ),
            if (!widget.heading)
              Text(percent(value), style: context.text.labelLarge),
          ],
        ),
        if (app)
          Text(
            l10n.appearanceTextSizeHint,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: WeftSpace.md),
        TextSizePreview(
          app: app ? value : appScale,
          message: app ? messageScale : value,
        ),
      ],
    );
  }
}

/// An inbox row and two bubbles, drawn at [app] × [message] of the system's
/// text size whatever the app is set to now.
///
/// Public for the golden tests, which photograph it at the sizes it offers.
class TextSizePreview extends StatelessWidget {
  const TextSizePreview({super.key, required this.app, required this.message});

  final double app;
  final double message;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    var system = MediaQuery.textScalerOf(context);
    // The sheet is already drawn at the stored size; the preview starts from
    // the phone's own and applies the slider's, so it shows the value being
    // dragged rather than that times the old one.
    if (system is MultipliedTextScaler) system = system.base;
    final at = DateTime(2026, 11, 22, 9, 41);
    final chat = Chat(
      id: 'preview',
      title: l10n.appearanceTextSizePreviewChat,
      sources: const [
        ChatSource(roomId: '!preview', network: ChatNetwork.signal),
      ],
      unreadCount: 1,
      lastMessage: WeftMessage(
        eventId: r'$preview',
        roomId: '!preview',
        network: ChatNetwork.signal,
        senderId: '@preview',
        senderName: l10n.appearanceTextSizePreviewChat,
        timestamp: at,
        kind: MessageKind.text,
        isOwn: false,
        body: l10n.appearanceTextSizePreviewIncoming,
      ),
    );

    Widget bubble(String text, {required bool own}) {
      return Align(
        alignment: own
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.md,
            vertical: WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: own ? palette.ownBubble : palette.peerBubble,
            borderRadius: BorderRadius.circular(18),
          ),
          child: scaleText(
            context,
            message,
            Text(
              text,
              style: context.text.bodyMedium?.copyWith(
                color: own ? palette.ownBubbleText : palette.peerBubbleText,
              ),
            ),
          ),
        ),
      );
    }

    // Seen, not read out: it repeats the sliders' value in made-up words. Its
    // own layer, because it repaints on every step of a drag and the sheet
    // around it does not.
    return RepaintBoundary(
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: MultipliedTextScaler(system, app)),
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: context.colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.colors.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ChatTile(
                    chat: chat,
                    onTap: () {},
                    timeLabel: clockFormat().format(at),
                  ),
                  Divider(height: 1, color: context.colors.outlineVariant),
                  Padding(
                    padding: const EdgeInsets.all(WeftSpace.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        bubble(
                          l10n.appearanceTextSizePreviewIncoming,
                          own: false,
                        ),
                        bubble(
                          l10n.appearanceTextSizePreviewOutgoing,
                          own: true,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

List<(WeftThemeMode, IconData, String)> _themeSegments(AppL10n l10n) => [
  (
    WeftThemeMode.system,
    Icons.brightness_auto_rounded,
    l10n.appearanceThemeAuto,
  ),
  (WeftThemeMode.light, Icons.light_mode_rounded, l10n.appearanceThemeLight),
  (WeftThemeMode.dark, Icons.dark_mode_rounded, l10n.appearanceThemeDark),
  // l10n-ignore: the name of the screen technology.
  (WeftThemeMode.amoled, Icons.contrast_rounded, 'AMOLED'),
];

/// Whether every theme segment's label fits on one line in [width] at the
/// current text size: the icon, the gap after it, the label and the padding,
/// four times over.
bool _themeLabelsFit(BuildContext context, double width) {
  final style = context.isDesktop
      ? context.text.labelMedium
      : context.text.labelLarge;
  final scaler = MediaQuery.textScalerOf(context);
  final segments = _themeSegments(context.l10n);
  var widest = 0.0;
  for (final (_, _, label) in segments) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    if (painter.width > widest) widest = painter.width;
    painter.dispose();
  }
  final icon = context.isDesktop ? 15.0 : 18.0;
  final padding = context.isDesktop ? 2 * WeftSpace.sm : 2 * 24.0;
  // The icon's own gap is 8 in Material's segmented button, plus a hairline
  // border between segments.
  final segment = padding + icon + 8 + widest + 1;
  return segment * segments.length <= width;
}

/// The three words the density slider is actually in.
String _densityLabel(AppL10n l10n, double scale) => switch (scale) {
  <= -1 => l10n.appearanceDensityCompact,
  >= 1 => l10n.appearanceDensityComfortable,
  _ => l10n.appearanceDensityDefault,
};

/// A group label inside the sheet, reachable by heading navigation.
///
/// "Theme", "Accent" and "Density" are what divide this sheet into its three
/// settings, and as bold runs of body text they divided it for one kind of user
/// only.
class _SheetHeading extends StatelessWidget {
  const _SheetHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(title, style: context.text.labelLarge),
    );
  }
}

bool _railMultiSelect(WidgetRef ref) {
  try {
    return ref
        .watch(storesProvider)
        .settings
        .getBool(WeftSettings.railMultiSelect);
  } on StateError {
    return false;
  }
}

class _SwatchButton extends StatelessWidget {
  const _SwatchButton({
    required this.color,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return WeftFocusable(
      selected: selected,
      label: context.l10n.appearanceAccentSwatch(name),
      onTap: onTap,
      // Round, so no corner radius describes it — and the ring goes outside
      // the swatch rather than over it, because a ring drawn on top of a
      // saturated accent is measured against the wrong colour.
      shape: BoxShape.circle,
      // 48 rather than 44: the swatches sit in a `Wrap` with room to spare, so
      // the guideline is met by making the control the size it should be
      // instead of padding a smaller one out to it.
      child: AnimatedContainer(
        duration: context.motion.fast,
        curve: context.motion.spring,
        // A thumb's target on a phone, a pointer's on a desktop — six
        // swatches then fit on one row instead of five and an orphan.
        width: context.isDesktop ? 30 : kWeftMinTapTarget,
        height: context.isDesktop ? 30 : kWeftMinTapTarget,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? context.colors.onSurface : Colors.transparent,
            width: 3,
          ),
          boxShadow: selected ? WeftShadow.glow(color) : null,
        ),
        child: selected
            ? const Icon(Icons.check_rounded, color: Colors.white, size: 20)
            : null,
      ),
    );
  }
}
