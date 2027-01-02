/// What Sennit Web keeps in the browser about usage statistics, and how it
/// sends them.
library;

export 'browser_stats_native.dart'
    if (dart.library.js_interop) 'browser_stats_web.dart';
