"""Tests for the texts Apple gets: no line about another platform in "What's
New" or "What to Test" (build_notes.py, promote.py, listings.py).

    python3 -m unittest discover -s tooling/store
"""

import os
import re
import tempfile
import unittest
from unittest import mock

import build_notes
import listings
import promote
from build_notes import store_text
from test_play_notes import release_notes

APPLE_LOCALES = [l for _, apple in listings.LOCALES.values() for l in apple]
# Written apart from the filter's own pattern, to check it.
NAMES = ('android', 'linux', 'windows', 'macos', 'keyring')


def full_notes(version):
    """What release_notes.py writes with `--store`."""
    return release_notes.plain(release_notes.source(version)[0])


class OtherPlatformsTest(unittest.TestCase):

    def test_drops_mac_and_keyring_lines(self):
        for line in ("On a Mac, don't go back to 1.0.52 or older",
                     'Mac: Escape leert das Suchfeld',
                     'Sennit for macOS', 'Runs on Macs', 'New MacBook layout', 'iMac',
                     'Sennit starts without a keyring',
                     'Startet ohne Schlüsselbund', 'Funciona sin llavero',
                     'Fonctionne sans trousseau', 'Funciona sem chaveiro',
                     '无需密钥环即可启动', 'कीरिंग के बिना खुलता है',
                     'يعمل دون سلسلة مفاتيح', 'يعمل دون سلسلة المفاتيح'):
            self.assertEqual(store_text(f'• Polls\n• {line}'), '• Polls', line)

    def test_finds_a_name_next_to_letters_of_another_script(self):
        for line in ('在Mac上运行', '在Android上响铃', 'تعمل على Windows وLinux', 'Macपर चलता है'):
            self.assertEqual(store_text(f'• Polls\n• {line}'), '• Polls', line)

    def test_leaves_similar_words_alone(self):
        text = '• Machine translation\n• Stigmata\n• Emacs keys\n• iPhone, iPad and Apple Watch'
        self.assertEqual(store_text(text), text)

    def test_a_heading_takes_its_section_along(self):
        self.assertEqual(
            store_text('Chats\n• Polls\n\nLinux and Windows\n• Waits for a busy key store\n\n'
                       'Fixes\n• Bug fixes'),
            'Chats\n• Polls\n\nFixes\n• Bug fixes')

    def test_a_heading_takes_only_its_own_section(self):
        # Without blank lines between the sections.
        self.assertEqual(
            store_text('Chats\n• Polls\nMac\n• Waits for a busy key store\nFixes\n• Bug fixes'),
            'Chats\n• Polls\n\nFixes\n• Bug fixes')


class AppStoreTextTest(unittest.TestCase):

    def text(self, version, locale):
        return promote.appstore_whats_new(version, locale, full_notes(version))

    def test_1_0_53(self):
        self.assertEqual(
            self.text('1.0.53', 'en-US'),
            'Privacy\n• Encrypted message index\n\n'
            'Chats\n• Older messages load all the way back\n'
            '• Load old pictures again from their messenger\n\n'
            'Sennit Web\n• Sturdier Sennit Web connection\n\n'
            'Fixes\n• Bug fixes for replies from notifications\n• Bug fixes')

    def test_github_keeps_every_line(self):
        self.assertIn("- On a Mac, don't go back to 1.0.52 or older",
                      release_notes.source('1.0.53')[0])

    def test_no_release_names_another_platform_in_any_language(self):
        versions = {m.group(1) for m in (re.match(r'(\d+\.\d+\.\d+)\.md$', n)
                                         for n in os.listdir(listings.NOTES)) if m}
        self.assertIn('1.0.53', versions)
        for version in versions:
            for locale in APPLE_LOCALES:
                text = self.text(version, locale)
                self.assertTrue(text, f'{version} {locale}')
                for name in NAMES:
                    self.assertNotIn(name, text.lower(), f'{version} {locale}')
                self.assertNotRegex(text, r'Mac(?![a-z])', f'{version} {locale}')

    def test_a_language_with_nothing_left_gets_a_generic_line(self):
        with tempfile.TemporaryDirectory() as notes, \
                mock.patch.object(listings, 'NOTES', notes):
            with open(os.path.join(notes, '1.2.0.play.de-DE.md'), 'w', encoding='utf-8') as f:
                f.write('- Läuft auf dem Mac\n')
            self.assertEqual(promote.appstore_whats_new('1.2.0', 'de-DE', 'x'),
                             listings.WHATS_NEW['de'])
            self.assertEqual(promote.appstore_whats_new('1.2.0', 'en-US', '• On a Mac'),
                             listings.WHATS_NEW['en'])

    def test_the_store_run_sends_this_text(self):
        sent = {}

        def call(method, url, token, body=None):
            if method == 'GET':
                return {'data': [{'id': l, 'attributes': {'locale': l}} for l in APPLE_LOCALES]}
            sent[body['data']['id']] = body['data']['attributes']['whatsNew']

        candidate = promote.Candidate('1.0.53', 1872)
        with mock.patch.object(promote, 'call', call), \
                mock.patch.object(promote, 'release_notes',
                                  lambda sha, version, flag: full_notes(version)), \
                mock.patch('builtins.print'):
            promote.appstore_apply('token', 'app', {}, candidate, [('whats_new',)], {})
        self.assertEqual(sent, {l: self.text('1.0.53', l) for l in APPLE_LOCALES})


class BuildNotesTest(unittest.TestCase):

    def run_main(self, *flags):
        with tempfile.NamedTemporaryFile('w', suffix='.txt', encoding='utf-8') as f, \
                mock.patch.object(build_notes, 'asc_token', lambda: 'token'), \
                mock.patch.object(build_notes, 'call',
                                  return_value={'data': [{'id': '1', 'attributes': {
                                      'bundleId': build_notes.PACKAGE}}]}) as call, \
                mock.patch.object(build_notes, 'what_to_test') as test, \
                mock.patch.object(build_notes, 'whats_new'), \
                mock.patch('builtins.print'):
            f.write(full_notes('1.0.53'))
            f.flush()
            build_notes.main(['1.0.53', '1872', f.name, *flags])
        return call, test

    def test_what_to_test_names_no_other_platform(self):
        _, test = self.run_main()
        text = test.call_args.args[1]
        self.assertIn('Encrypted message index', text)
        self.assertNotRegex(text, r'Mac|Linux|Windows|key store')

    def test_a_dry_run_calls_nothing(self):
        call, test = self.run_main('--dry-run')
        call.assert_not_called()
        test.assert_not_called()


if __name__ == '__main__':
    unittest.main()
