import 'package:battery_plus/battery_plus.dart';

/// Below this, and not charging, the phone's battery is not spent on extras.
const int kLowBatteryPercent = 15;

/// Whether optional background AI work should wait: Battery Saver is on, or
/// the battery is under [kLowBatteryPercent] % and not charging.
///
/// False whenever the platform cannot say — a desktop without a battery, a
/// headless engine without the plugin, a test — so a missing answer never
/// turns a feature off.
Future<bool> batteryTooLowForExtras([Battery? battery]) async {
  final source = battery ?? Battery();
  try {
    if (await source.isInBatterySaveMode) return true;
    final state = await source.batteryState;
    if (state == BatteryState.charging || state == BatteryState.full) {
      return false;
    }
    return await source.batteryLevel < kLowBatteryPercent;
  } on Object {
    return false;
  }
}
