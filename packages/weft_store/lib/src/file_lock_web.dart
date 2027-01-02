/// A browser tab has no files to guard: runs [body] as it is.
Future<T> withFileLock<T>(
  String path,
  Future<T> Function() body, {
  Duration patience = const Duration(minutes: 5),
}) => body();
