import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_richtext/weft_richtext.dart';

/// The preview list Sennit puts on a message it sends, for the bridges to
/// carry to the network.
void main() {
  const preview = LinkPreview(
    url: 'https://example.org/post',
    title: 'A post',
    description: 'What it is about',
    siteName: 'Example',
    imageUrl: 'mxc://example.org/abc',
    imageWidth: 1200,
    imageHeight: 630,
  );

  group('linkPreviewWireEntry', () {
    test('carries the OpenGraph keys and the matched url', () {
      expect(linkPreviewWireEntry(preview, imageMxc: preview.imageUrl), {
        'matched_url': 'https://example.org/post',
        'og:url': 'https://example.org/post',
        'og:title': 'A post',
        'og:description': 'What it is about',
        'og:site_name': 'Example',
        'og:image': 'mxc://example.org/abc',
        'og:image:width': 1200,
        'og:image:height': 630,
      });
    });

    test('an encrypted image leaves og:image out and carries the file', () {
      final file = {'url': 'mxc://example.org/cipher', 'v': 'v2'};
      final entry = linkPreviewWireEntry(
        preview,
        encryptedImage: file,
        imageSize: 4096,
        imageType: 'image/jpeg',
      );
      expect(entry.containsKey('og:image'), isFalse);
      expect(entry[bridgeImageEncryptionKey], file);
      expect(entry['matrix:image:size'], 4096);
      expect(entry['og:image:type'], 'image/jpeg');
    });

    test('no image means no image dimensions either', () {
      final entry = linkPreviewWireEntry(preview);
      expect(entry.containsKey('og:image'), isFalse);
      expect(entry.containsKey('og:image:width'), isFalse);
    });

    test('reads back as the same card on the receiving side', () {
      final entry = linkPreviewWireEntry(preview, imageMxc: preview.imageUrl);
      expect(
        embeddedLinkPreview([entry], firstUrl: 'https://example.org/post'),
        preview,
      );
    });
  });

  group('outgoingLinkPreviewEntries', () {
    late sdk.Client client;

    setUpAll(() async {
      client = sdk.Client(
        'weft-outgoing-preview-test',
        database: await sdk.MatrixSdkDatabase.init(
          'weft-outgoing-preview-test',
          database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
        ),
      );
    });

    test('a dismissed card is an empty list', () async {
      expect(
        await outgoingLinkPreviewEntries(
          client,
          const NoLinkPreview(),
          encrypted: false,
        ),
        isEmpty,
      );
    });

    test('a kept preview goes out verbatim', () async {
      final entries = [
        {'matched_url': 'https://a.example', 'og:title': 'A'},
      ];
      expect(
        await outgoingLinkPreviewEntries(
          client,
          KeepLinkPreview(entries),
          encrypted: true,
        ),
        entries,
      );
    });

    test('a plain room reuses the homeserver copy of the image', () async {
      final entries = await outgoingLinkPreviewEntries(
        client,
        const AttachLinkPreview(preview),
        encrypted: false,
      );
      expect(entries.single['og:image'], 'mxc://example.org/abc');
    });

    test('an encrypted room whose image cannot be re-uploaded keeps the '
        'words', () async {
      // No homeserver behind this client: the image step fails at once.
      final entries = await outgoingLinkPreviewEntries(
        client,
        const AttachLinkPreview(preview),
        encrypted: true,
      );
      final entry = entries.single;
      expect(entry['og:title'], 'A post');
      expect(entry.containsKey('og:image'), isFalse);
      expect(entry.containsKey(bridgeImageEncryptionKey), isFalse);
    });

    test('textEventContent adds the preview beside body and html', () {
      final room = sdk.Room(id: '!room:example.org', client: client);
      final content = textEventContent(room, 'see **this** $_url', {
        bridgeLinkPreviewsKey: const <Object?>[],
      });
      expect(content['msgtype'], 'm.text');
      expect(content['body'], 'see **this** $_url');
      expect(content['format'], 'org.matrix.custom.html');
      expect(content['formatted_body'], contains('<strong>this</strong>'));
      expect(content[bridgeLinkPreviewsKey], isEmpty);
    });

    test('plain words carry no formatted body', () {
      final room = sdk.Room(id: '!room:example.org', client: client);
      final content = textEventContent(room, 'just words & more', const {});
      expect(content.containsKey('formatted_body'), isFalse);
    });
  });

  group('previewPieceIndex', () {
    test('no decision rides no piece', () {
      expect(previewPieceIndex(['a'], null), -1);
    });

    test('the piece with the link carries the card', () {
      expect(
        previewPieceIndex([
          'first part',
          'and https://example.org/post',
        ], const AttachLinkPreview(preview)),
        1,
      );
    });

    test('an empty list rides the first piece', () {
      expect(previewPieceIndex(['a', 'b'], const NoLinkPreview()), 0);
    });
  });

  test('unescapeHtml undoes markdown escaping', () {
    expect(
      unescapeHtml('a &amp; b &lt;c&gt; &quot;d&quot; &#39;e&#39;'),
      'a & b <c> "d" \'e\'',
    );
  });
}

const _url = 'https://example.org/post';
