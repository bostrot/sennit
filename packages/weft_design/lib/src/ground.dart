import 'package:flutter/material.dart';

import 'theme.dart';

/// What the widgets below stand on, where that is not the page: a sheet laid
/// over it. For what is cut out of its surroundings, such as the ring around
/// the badge on an avatar.
class WeftGround extends InheritedWidget {
  const WeftGround({super.key, required this.color, required super.child});

  final Color color;

  static Color of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WeftGround>()?.color ??
      context.colors.surface;

  @override
  bool updateShouldNotify(WeftGround old) => color != old.color;
}
