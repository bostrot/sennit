import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/call/call_video.dart';
import 'package:weft_call/weft_call.dart';

/// Which of the far end's streams the call screen shows.
///
/// Element shares a screen as a second stream beside the camera and stops by
/// renegotiating it away; nothing in the media says which stream is which, so
/// `sdp_stream_metadata` decides, and with none the newest stream wins as it
/// always did.
void main() {
  const cam = StreamMetadata(purpose: StreamPurpose.usermedia);
  const screen = StreamMetadata(purpose: StreamPurpose.screenshare);

  test('nothing arrived, nothing to show', () {
    expect(chooseRemoteStreamId(const [], const {}), isNull);
  });

  test('without metadata the newest stream is shown', () {
    expect(chooseRemoteStreamId(const ['a', 'b'], const {}), 'b');
  });

  test('a screen share is shown over the camera, whichever came first', () {
    const metadata = {'cam': cam, 'screen': screen};
    expect(chooseRemoteStreamId(const ['cam', 'screen'], metadata), 'screen');
    expect(chooseRemoteStreamId(const ['screen', 'cam'], metadata), 'screen');
  });

  test('a share the metadata no longer names gives way to the camera', () {
    expect(chooseRemoteStreamId(const ['cam', 'screen'], {'cam': cam}), 'cam');
  });

  test('a share announced before its stream arrived keeps the camera', () {
    expect(
      chooseRemoteStreamId(const ['cam'], {'cam': cam, 'screen': screen}),
      'cam',
    );
  });
}
