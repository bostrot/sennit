import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

const String _off = 'sennit-usage-stats-off';
const String _day = 'sennit-usage-counted-day';

/// Kept by the browser: everything else in a tab is the phone's and gone with
/// a reload, and a no must not be.
bool get browserStatsOff => web.window.localStorage.getItem(_off) != null;

set browserStatsOff(bool off) => off
    ? web.window.localStorage.setItem(_off, '1')
    : web.window.localStorage.removeItem(_off);

/// The last day (UTC) this browser was counted.
String? get browserCountedDay => web.window.localStorage.getItem(_day);

set browserCountedDay(String? day) => day == null
    ? web.window.localStorage.removeItem(_day)
    : web.window.localStorage.setItem(_day, day);

/// Sends [body] with as little of the browser's own as a page can choose.
///
/// From a worker made of a `data:` address, which belongs to no site: a
/// request from the page itself names the address Sennit Web was opened at
/// as its origin, whatever the referrer policy says. What is left is what
/// goes with every request and no page can take out: the browser's name and
/// version, its system and its languages.
Future<void> postFromBrowser(String url, Map<String, Object?> body) {
  final script =
      'fetch(${jsonEncode(url)}, {'
      "method: 'POST', mode: 'no-cors', credentials: 'omit', "
      "referrerPolicy: 'no-referrer', cache: 'no-store', "
      "headers: {'Content-Type': 'text/plain'}, "
      'body: ${jsonEncode(jsonEncode(body))}'
      '}).finally(() => postMessage(0));';
  final sent = Completer<void>();
  final worker = web.Worker(
    'data:text/javascript,${Uri.encodeComponent(script)}'.toJS,
  );
  void done(web.Event _) {
    if (!sent.isCompleted) sent.complete();
    worker.terminate();
  }

  worker
    ..onmessage = done.toJS
    ..onerror = done.toJS;
  return sent.future;
}
