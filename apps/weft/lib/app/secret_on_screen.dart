import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Marks what must never end up in a picture of the screen: a password, a
/// recovery key, a sign-in code.
///
/// While one is in the tree the whole window is kept out of screenshots and
/// screen sharing, whatever "Hide from system AI and screen capture" says.
/// `ScreenShieldGate` listens and tells the system.
class SecretOnScreen extends StatefulWidget {
  const SecretOnScreen({super.key, this.secret = true, required this.child});

  /// False for a field or a page that only sometimes holds one.
  final bool secret;

  final Widget child;

  static final ValueNotifier<int> _count = ValueNotifier(0);

  /// How many are in the tree. Changes while widgets are built, so a listener
  /// must not rebuild on the spot.
  static ValueListenable<int> get count => _count;

  @override
  State<SecretOnScreen> createState() => _SecretOnScreenState();
}

class _SecretOnScreenState extends State<SecretOnScreen> {
  bool _counted = false;

  void _count(bool secret) {
    if (secret == _counted) return;
    _counted = secret;
    SecretOnScreen._count.value += secret ? 1 : -1;
  }

  // Before the first frame with the secret in it is drawn.
  @override
  void initState() {
    super.initState();
    _count(widget.secret);
  }

  @override
  void didUpdateWidget(SecretOnScreen old) {
    super.didUpdateWidget(old);
    _count(widget.secret);
  }

  @override
  void dispose() {
    _count(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
