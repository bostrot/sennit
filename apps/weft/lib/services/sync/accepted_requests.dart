import 'dart:convert';

/// Requests accepted on two devices at once, or before they first met: all of
/// them. Accepting is never taken back.
String? mergeAcceptedRequests({String? base, String? mine, String? theirs}) {
  final rooms = {
    for (final list in [mine, theirs])
      if (list != null) ...readAcceptedRequests(list),
  };
  return rooms.isEmpty ? null : encodeAcceptedRequests(rooms);
}

Set<String> readAcceptedRequests(String raw) {
  try {
    final json = jsonDecode(raw);
    final rooms = json is Map ? json['rooms'] : null;
    return rooms is List ? rooms.whereType<String>().toSet() : const {};
  } on FormatException {
    return const {};
  }
}

/// In one order, so two devices with the same rooms write the same.
String encodeAcceptedRequests(Set<String> rooms) =>
    jsonEncode({'rooms': rooms.toList()..sort()});
