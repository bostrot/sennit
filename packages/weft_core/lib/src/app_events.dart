import 'dart:async';

import 'package:weft_domain/weft_domain.dart';

/// Something that happened in the app, for whoever cares to react.
///
/// Events are for "this happened"; a feature that needs an answer asks a
/// port instead. A feature must keep working when nobody listens.
sealed class AppEvent {
  const AppEvent();
}

/// A session became ready: the inbox is about to exist.
final class SignedIn extends AppEvent {
  const SignedIn();
}

/// The session went away; whatever a feature left outside the app should be
/// taken back.
final class SignedOut extends AppEvent {
  const SignedOut();
}

/// The chat list, on every tick while a session is ready.
final class ChatsChanged extends AppEvent {
  const ChatsChanged(this.chats);

  final List<Chat> chats;
}

/// A broadcast stream of [AppEvent]s.
///
/// Asynchronous delivery, so an emitter never runs a listener's code inside
/// its own call, and an event with no listener is simply dropped.
class AppEvents {
  final StreamController<AppEvent> _controller =
      StreamController<AppEvent>.broadcast();

  /// Every event, as it happens.
  Stream<AppEvent> get stream => _controller.stream;

  /// Only the events of type [T].
  Stream<T> on<T extends AppEvent>() =>
      _controller.stream.where((e) => e is T).cast<T>();

  /// Publishes [event]. A no-op once [close]d.
  void emit(AppEvent event) {
    if (_controller.isClosed) return;
    _controller.add(event);
  }

  Future<void> close() => _controller.close();
}
