import '../../data/remote_chat_repository.dart';

/// Only the browser build connects to a phone.
Future<RemoteChatRepository> connectToPhone() =>
    throw UnsupportedError('Only Sennit Web connects to a phone');

/// Only a page in a browser sleeps and wakes.
Stream<void> get pageWakes => const Stream.empty();

/// Only the browser build has a pairing to forget.
void forgetPhone() {}

/// Only the browser build pairs with a phone.
Future<void> pairWithPhone({required void Function(String code) onCode}) =>
    throw UnsupportedError('Only Sennit Web pairs with a phone');

/// Only a page in a browser came over a relay.
bool get isOnRelay => false;
