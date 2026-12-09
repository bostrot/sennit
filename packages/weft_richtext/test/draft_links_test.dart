import 'package:test/test.dart';
import 'package:weft_richtext/weft_richtext.dart';

/// The link the composer previews, from the markdown being typed.
void main() {
  test('finds the first web link', () {
    expect(
      firstPreviewableUrlInDraft(
        'look https://a.example/x and https://b.example',
      ),
      'https://a.example/x',
    );
  });

  test('drops the sentence punctuation after it', () {
    expect(
      firstPreviewableUrlInDraft('Have you seen https://a.example/x?'),
      'https://a.example/x',
    );
  });

  test('skips links in code and under a spoiler', () {
    expect(firstPreviewableUrlInDraft('`https://a.example` text'), isNull);
    expect(
      firstPreviewableUrlInDraft(
        '```\nhttps://a.example\n``` https://b.example',
      ),
      'https://b.example',
    );
    expect(firstPreviewableUrlInDraft('||https://a.example||'), isNull);
  });

  test('ignores schemes with no page behind them', () {
    expect(firstPreviewableUrlInDraft('mail me@a.example'), isNull);
    expect(firstPreviewableUrlInDraft('no link here'), isNull);
  });

  test('agrees with the bubble the recipient sees', () {
    const text = 'see https://en.wikipedia.org/wiki/Weft_(weaving).';
    expect(
      firstPreviewableUrlInDraft(text),
      firstPreviewableUrl(parsePlainBody(text)),
    );
  });
}
