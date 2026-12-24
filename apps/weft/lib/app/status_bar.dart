import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:weft_design/weft_design.dart';

/// Keeps the clock and the battery readable on every page that says nothing
/// about them itself: without it they keep the colour the page before asked
/// for.
class StatusBarIcons extends StatelessWidget {
  const StatusBarIcons({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = context.theme.brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      ),
      child: child,
    );
  }
}
