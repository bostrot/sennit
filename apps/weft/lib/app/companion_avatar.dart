import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';

/// The companion's picture: a spark on the accent, in the shape of every other
/// avatar, with an "AI" tag where theirs have the network, so it is never
/// taken for a person.
class CompanionAvatar extends StatelessWidget {
  const CompanionAvatar({super.key, required this.name, this.size = 48});

  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final round = context.design.avatarShape == WeftAvatarShape.circle;
    return Semantics(
      label: context.l10n.companionAvatarSemantics(name),
      image: true,
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: round ? BoxShape.circle : BoxShape.rectangle,
                borderRadius: round
                    ? null
                    : BorderRadius.circular(size * kWeftSquircleRadius),
                gradient: LinearGradient(
                  begin: AlignmentDirectional.topStart,
                  end: AlignmentDirectional.bottomEnd,
                  colors: [colors.primary, colors.tertiary],
                ),
              ),
              child: Icon(
                Icons.auto_awesome_rounded,
                size: size * 0.5,
                color: colors.onPrimary,
              ),
            ),
            PositionedDirectional(
              end: round ? -2 : -4,
              bottom: round ? -2 : -4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: WeftRadius.pill,
                  border: Border.all(color: WeftGround.of(context), width: 1.5),
                ),
                child: Padding(
                  // The border's width and a little room.
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2.5,
                  ),
                  // A mark, like the initials of the others: it cannot grow out
                  // of a picture that does not.
                  child: MediaQuery.withNoTextScaling(
                    child: Text(
                      context.l10n.companionAiBadge,
                      style: TextStyle(
                        fontSize: size < 40 ? 8 : 10,
                        fontWeight: FontWeight.w700,
                        color: colors.onSecondaryContainer,
                        height: 1.2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
