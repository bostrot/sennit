/// The browser tab's title, which Sennit Web uses as its notification: an
/// unread count a glance at the tab bar shows. Native builds have no tab.
library;

export 'tab_title_native.dart'
    if (dart.library.js_interop) 'tab_title_web.dart';
