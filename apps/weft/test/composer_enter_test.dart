import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:weft/app/localisation.dart';
import 'package:weft/app/shortcuts.dart';

/// What the Return key does.
///
/// Off by default, and that is the decision worth pinning: this composer grows
/// to five lines and people write paragraphs in it, so a Return that sends
/// turns every attempt at a second line into a message nobody meant to send —
/// and a message that has left for another network cannot be unsent.
void main() {
  Intent? intentFor(
    Map<ShortcutActivator, Intent> map, {
    required LogicalKeyboardKey key,
    bool shift = false,
    bool meta = false,
    bool control = false,
  }) {
    for (final entry in map.entries) {
      final a = entry.key;
      if (a is! SingleActivator) continue;
      if (a.trigger == key &&
          a.shift == shift &&
          a.meta == meta &&
          a.control == control) {
        return entry.value;
      }
    }
    return null;
  }

  group('Return breaks the line by default', () {
    final keys = composerShortcutsFor(sendOnEnter: false);

    test('a bare Return inserts a newline', () {
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter),
        isA<InsertComposerNewlineIntent>(),
      );
    });

    test('the platform send chords still send', () {
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter, meta: true),
        isA<SendComposerIntent>(),
      );
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter, control: true),
        isA<SendComposerIntent>(),
        reason: 'someone who turned Return into a newline still has to send',
      );
    });

    test('Shift+Return is a newline too, rather than nothing', () {
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter, shift: true),
        isA<InsertComposerNewlineIntent>(),
      );
    });
  });

  group('Return sends when the setting says so', () {
    final keys = composerShortcutsFor(sendOnEnter: true);

    test('a bare Return sends', () {
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter),
        isA<SendComposerIntent>(),
      );
    });

    test('Shift+Return is then the way to a second line', () {
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter, shift: true),
        isA<InsertComposerNewlineIntent>(),
      );
    });

    test('the chords keep working, so one habit covers both settings', () {
      expect(
        intentFor(keys, key: LogicalKeyboardKey.enter, meta: true),
        isA<SendComposerIntent>(),
      );
    });
  });

  group('a caption field', () {
    test('follows the setting, and the chord sends either way', () {
      for (final on in [true, false]) {
        final keys = captionShortcutsFor(sendOnEnter: on);
        expect(
          intentFor(keys, key: LogicalKeyboardKey.enter),
          on ? isA<SendComposerIntent>() : isA<InsertComposerNewlineIntent>(),
        );
        expect(
          intentFor(keys, key: LogicalKeyboardKey.enter, shift: true),
          isA<InsertComposerNewlineIntent>(),
        );
        expect(
          intentFor(keys, key: LogicalKeyboardKey.enter, control: true),
          isA<SendComposerIntent>(),
        );
        expect(
          intentFor(keys, key: LogicalKeyboardKey.enter, meta: true),
          isA<SendComposerIntent>(),
        );
      }
    });

    test('leaves ↑ and paste to the field', () {
      final keys = captionShortcutsFor(sendOnEnter: true);
      expect(intentFor(keys, key: LogicalKeyboardKey.arrowUp), isNull);
      expect(
        intentFor(keys, key: LogicalKeyboardKey.keyV, control: true),
        isNull,
      );
    });
  });

  group('the shortcuts sheet', () {
    final l10n = lookupAppL10n(const Locale('en'));
    List<(LogicalKeyboardKey, bool, bool)> send({
      required bool on,
      required bool meta,
    }) => [
      for (final a
          in weftKeyBindings(l10n, sendOnEnter: on, useMetaKey: meta)
              .firstWhere((b) => b.description == l10n.shortcutSend)
              .activators
              .cast<SingleActivator>())
        (a.trigger, a.control, a.meta),
    ];
    const enter = LogicalKeyboardKey.enter;

    test('lists the chord when Return breaks the line', () {
      expect(send(on: false, meta: false), [(enter, true, false)]);
      expect(send(on: false, meta: true), [(enter, false, true)]);
    });

    test('lists Return and the chord when Return sends', () {
      expect(send(on: true, meta: false), [
        (enter, false, false),
        (enter, true, false),
      ]);
    });
  });

  test('paste is bound either way', () {
    for (final on in [true, false]) {
      final keys = composerShortcutsFor(sendOnEnter: on);
      expect(
        intentFor(keys, key: LogicalKeyboardKey.keyV, meta: true),
        isA<PasteIntoComposerIntent>(),
      );
    }
  });
  group("the on-screen keyboard's Return", () {
    test('breaks the line by default where there is one', () {
      expect(
        composerSoftReturn(sendWithReturn: false, softKeyboard: true),
        TextInputAction.newline,
      );
      expect(
        composerSoftReturn(sendWithReturn: true, softKeyboard: true),
        TextInputAction.send,
      );
    });

    test('leaves a desktop with the send action it always had', () {
      for (final on in [true, false]) {
        expect(
          composerSoftReturn(sendWithReturn: on, softKeyboard: false),
          TextInputAction.send,
        );
      }
    });
  });

  group('the Return key event', () {
    test('follows the hardware setting without a soft keyboard on screen', () {
      for (final platform in TargetPlatform.values) {
        for (final on in [true, false]) {
          expect(
            composerReturnSends(
              sendOnEnter: on,
              sendWithReturn: !on,
              softKeyboardShown: false,
              platform: platform,
            ),
            on,
          );
        }
      }
    });

    test("follows the soft setting while Android's keyboard is up", () {
      for (final on in [true, false]) {
        expect(
          composerReturnSends(
            sendOnEnter: !on,
            sendWithReturn: on,
            softKeyboardShown: true,
            platform: TargetPlatform.android,
          ),
          on,
        );
      }
    });

    test('is left alone on an iPad, whose keyboard sends no key events', () {
      expect(
        composerReturnSends(
          sendOnEnter: true,
          sendWithReturn: false,
          softKeyboardShown: true,
          platform: TargetPlatform.iOS,
        ),
        isTrue,
      );
    });
  });
}
