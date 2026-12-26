import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart' show uses24HourClock;
import '../../services/tips/tip.dart';
import 'tip_words.dart';

/// The small picture of a tip, drawn from the app's own parts on a square of
/// 120 and scaled to where it stands. Hidden from a screen reader: the words
/// beside it say the same.
class TipPicture extends StatelessWidget {
  const TipPicture(this.tip, {super.key, required this.size, this.tone});

  final Tip tip;
  final double size;
  final WeftTodoTone? tone;

  @override
  Widget build(BuildContext context) {
    final t = tone ?? cardTone(context, tipLook(tip).hue);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: FittedBox(
          child: SizedBox.square(
            dimension: 120,
            child: MediaQuery.withNoTextScaling(child: _draw(context, t)),
          ),
        ),
      ),
    );
  }

  Widget _face(
    String name,
    ChatNetwork network,
    double size, {
    bool badge = true,
  }) => WeftAvatar(
    label: name,
    size: size,
    networks: [network],
    badgeShare: 0.42,
    showNetworkBadge: badge,
  );

  Widget _pill(WeftTodoTone t, Widget child) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(color: t.strong, borderRadius: WeftRadius.pill),
    child: DefaultTextStyle.merge(
      style: TextStyle(
        color: t.onStrong,
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
      child: child,
    ),
  );

  Widget _badge(WeftTodoTone t, IconData icon) => Container(
    width: 38,
    height: 38,
    decoration: BoxDecoration(
      color: t.strong,
      shape: BoxShape.circle,
      border: Border.all(color: t.card, width: 3),
    ),
    child: Icon(icon, size: 20, color: t.onStrong),
  );

  Widget _paper(
    BuildContext context,
    WeftTodoTone t, {
    required Widget child,
    double r = 16,
  }) => DecoratedBox(
    decoration: BoxDecoration(
      // Under what is drawn in `strong`, which is dark on a loud card even
      // in the dark.
      color: ThemeData.estimateBrightnessForColor(t.strong) == Brightness.dark
          ? Colors.white
          : context.colors.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(r),
      boxShadow: const [
        BoxShadow(
          color: Color(0x22000000),
          blurRadius: 8,
          offset: Offset(0, 3),
        ),
      ],
    ),
    child: child,
  );

  Widget _line(double w, [Color? c]) => Container(
    width: w,
    height: 6,
    decoration: BoxDecoration(
      // A grey that shows on either colour of paper.
      color: c ?? const Color(0x808A8794),
      borderRadius: WeftRadius.pill,
    ),
  );

  Widget _draw(BuildContext context, WeftTodoTone t) {
    switch (tip) {
      case Tip.quietHours:
        return Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: 6,
              child: Icon(Icons.bedtime_rounded, size: 76, color: t.strong),
            ),
            PositionedDirectional(
              top: 14,
              end: 16,
              child: Icon(Icons.star_rounded, size: 16, color: t.strong),
            ),
            PositionedDirectional(
              top: 38,
              end: 6,
              child: Icon(Icons.star_rounded, size: 11, color: t.strong),
            ),
            Positioned(
              bottom: 6,
              child: _pill(t, Text(uses24HourClock ? '22 – 07' : '10 – 7')),
            ),
          ],
        );
      case Tip.replyReminders:
        return Stack(
          children: [
            PositionedDirectional(
              start: 12,
              top: 12,
              child: _face('Mia', ChatNetwork.whatsapp, 78, badge: false),
            ),
            PositionedDirectional(
              end: 4,
              bottom: 8,
              child: _paper(
                context,
                t,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: Icon(Icons.reply_rounded, color: t.strong, size: 28),
                ),
              ),
            ),
          ],
        );
      case Tip.mergedChats:
        return Stack(
          alignment: Alignment.center,
          children: [
            PositionedDirectional(
              start: 2,
              top: 8,
              child: _face('Clara', ChatNetwork.whatsapp, 66),
            ),
            PositionedDirectional(
              end: 2,
              bottom: 8,
              child: _face('Clara', ChatNetwork.signal, 66),
            ),
            PositionedDirectional(
              top: 6,
              end: 8,
              child: _badge(t, Icons.call_merge_rounded),
            ),
          ],
        );
      case Tip.keepArchived:
        return Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: 4,
              child: _face('Noah', ChatNetwork.telegram, 58, badge: false),
            ),
            Positioned(
              bottom: 4,
              child: Icon(Icons.archive_rounded, size: 78, color: t.strong),
            ),
          ],
        );
      case Tip.sync:
        return Stack(
          alignment: Alignment.center,
          children: [
            PositionedDirectional(
              start: 0,
              top: 8,
              child: Icon(Icons.laptop_mac_rounded, size: 88, color: t.strong),
            ),
            PositionedDirectional(
              end: 6,
              bottom: 8,
              child: _paper(
                context,
                t,
                r: 12,
                child: Icon(
                  Icons.smartphone_rounded,
                  size: 54,
                  color: t.strong,
                ),
              ),
            ),
          ],
        );
      case Tip.snooze:
        return Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: 8,
              child: _face('Jonas', ChatNetwork.signal, 76, badge: false),
            ),
            Positioned(
              bottom: 6,
              child: _pill(
                t,
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.snooze_rounded, size: 16, color: t.onStrong),
                    const SizedBox(width: 4),
                    Text(uses24HourClock ? '18:00' : '6:00'),
                  ],
                ),
              ),
            ),
          ],
        );
      case Tip.voiceAsText:
        const bars = [10, 20, 30, 16, 26, 34, 18, 28, 12, 22, 14];
        return Center(
          child: _paper(
            context,
            t,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 36,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final b in bars)
                          Container(
                            width: 4,
                            height: b.toDouble(),
                            margin: const EdgeInsetsDirectional.only(end: 3.5),
                            decoration: BoxDecoration(
                              color: t.strong,
                              borderRadius: WeftRadius.pill,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 9),
                  _line(80),
                  const SizedBox(height: 6),
                  _line(68),
                  const SizedBox(height: 6),
                  _line(44),
                ],
              ),
            ),
          ),
        );
      case Tip.widgets:
        return Center(
          child: Container(
            width: 80,
            height: 112,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: t.strong,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                _paper(
                  context,
                  t,
                  r: 9,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Column(
                      children: [
                        for (final (n, w) in const [
                          ('Mia', ChatNetwork.whatsapp),
                          ('Lena', ChatNetwork.signal),
                        ])
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(
                              children: [
                                WeftAvatar(
                                  label: n,
                                  size: 18,
                                  networks: [w],
                                  showNetworkBadge: false,
                                ),
                                const SizedBox(width: 5),
                                _line(26),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (var i = 0; i < 3; i++)
                      Container(
                        width: 17,
                        height: 17,
                        decoration: BoxDecoration(
                          color: t.onStrong.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      case Tip.appLock:
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.lock_rounded, size: 70, color: t.strong),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < 4; i++)
                  Container(
                    width: 13,
                    height: 13,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < 3 ? t.strong : null,
                      border: Border.all(color: t.strong, width: 2),
                    ),
                  ),
              ],
            ),
          ],
        );
      case Tip.searchByMeaning:
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _paper(
              context,
              t,
              r: 20,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.search_rounded, size: 22, color: t.strong),
                    const SizedBox(width: 6),
                    _line(56),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            _pill(
              t,
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lightbulb_rounded, size: 18, color: t.onStrong),
                  const SizedBox(width: 6),
                  _line(48, t.onStrong),
                ],
              ),
            ),
          ],
        );
    }
  }
}
