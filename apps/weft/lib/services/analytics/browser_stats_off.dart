/// Whether this browser was told to send no usage statistics.
library;

export 'browser_stats_off_native.dart'
    if (dart.library.js_interop) 'browser_stats_off_web.dart';
