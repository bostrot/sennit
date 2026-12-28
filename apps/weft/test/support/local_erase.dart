import 'package:weft/services/account/account_deletion.dart';

/// An erase of this device that is as far as it is told to be.
class FixedLocalErase extends LocalEraseController {
  FixedLocalErase(this._state);

  final LocalErase _state;

  @override
  LocalErase build() => _state;
}
