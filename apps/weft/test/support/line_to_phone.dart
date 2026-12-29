import 'dart:async';

import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/web/sennit_web_server.dart';
import 'package:weft_remote/weft_remote.dart';

/// A browser's connection to the phone without a network in between.
class LineToPhone implements FrameSocket {
  LineToPhone._(this._in, this._out);

  /// Connects to [server] from [address].
  factory LineToPhone(SennitWebServer server, {required String address}) {
    // Both close with the line.
    // ignore: close_sinks
    final there = StreamController<Object?>();
    // ignore: close_sinks
    final back = StreamController<Object?>();
    unawaited(server.serveSocket(LineToPhone._(there, back), address: address));
    return LineToPhone._(back, there);
  }

  final StreamController<Object?> _in;
  final StreamController<Object?> _out;

  /// Whether one of the two ends hung up.
  bool get isOver => _in.isClosed;

  @override
  Stream<Object?> get incoming => _in.stream;

  @override
  void add(Object frame) {
    if (!_out.isClosed) _out.add(frame);
  }

  @override
  Future<void> close() async {
    unawaited(_in.close());
    unawaited(_out.close());
  }

  /// Gets in as the paired [browser]. Null when the phone hung up instead.
  Future<RemoteChatRepository?> getIn(
    StaticKey browser,
    StaticKey phone,
  ) async {
    final hello = HandshakeInitiator(
      self: browser,
      phonePublicKey: phone.publicKey,
      name: 'Chrome · macOS',
    );
    add(await hello.start());
    final frames = StreamIterator(incoming);
    if (!await frames.moveNext()) return null;
    final session = await hello.finish(frames.current! as String);
    final rest = StreamController<Object?>();
    unawaited(() async {
      while (await frames.moveNext()) {
        rest.add(frames.current);
      }
      await rest.close();
    }());
    final remote = RemoteChatRepository(
      SecureLink(
        this,
        session,
        incoming: rest.stream,
        mostInPieces: SecureLink.mostForPage,
      ),
    );
    await remote.connect();
    return remote;
  }
}
