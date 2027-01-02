/// Only Sennit Web has an answer of its own next to the phone's.
bool get browserStatsOff => false;
set browserStatsOff(bool off) {}

String? get browserCountedDay => null;
set browserCountedDay(String? day) {}

Future<void> postFromBrowser(String url, Map<String, Object?> body) async {}
