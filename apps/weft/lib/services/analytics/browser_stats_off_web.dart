import 'package:web/web.dart' as web;

const String _key = 'sennit-usage-stats-off';

/// Kept by the browser: everything else in a tab is the phone's and gone with
/// a reload, and a no must not be.
bool get browserStatsOff => web.window.localStorage.getItem(_key) != null;

set browserStatsOff(bool off) => off
    ? web.window.localStorage.setItem(_key, '1')
    : web.window.localStorage.removeItem(_key);
