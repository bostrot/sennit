import 'package:weft_domain/weft_domain.dart';

import 'chat_repository.dart';

/// How far the user has read each room of a conversation, this moment.
///
/// A narrow interface for the reason `ThreadReader` is one: only the Matrix
/// repository keeps read points precise enough to draw a line at.
abstract interface class ReadPointReader {
  /// What is known about each room of [chatId].
  List<RoomRead> readPoints(String chatId);
}

/// [ReadPointReader]'s question, asked of any repository.
extension ReadPointReading on ChatRepository {
  /// See [ReadPointReader.readPoints]; otherwise none, which draws no line.
  List<RoomRead> readPointsOf(String chatId) => switch (this) {
    final ReadPointReader reader => reader.readPoints(chatId),
    _ => const [],
  };
}

/// Hands a conversation's read points from whatever opens it to its screen.
///
/// The inbox and the keyboard mark a chat read in the same breath as they
/// select it, so that its badge goes at once. By the time the screen is built
/// the points have moved past everything that was new.
class OpeningReadPoints {
  final Map<String, List<RoomRead>> _points = {};

  /// Keeps where [chatId] is read up to. Call before marking it read.
  void remember(ChatRepository repository, String chatId) =>
      _points[chatId] = repository.readPointsOf(chatId);

  /// The points kept for [chatId], once, or else where it is read up to now.
  List<RoomRead> take(ChatRepository repository, String chatId) =>
      _points.remove(chatId) ?? repository.readPointsOf(chatId);

  /// Drops what was kept for [chatId]: its screen closed without asking, as
  /// when the row of the chat already open is clicked again.
  void forget(String chatId) => _points.remove(chatId);
}
