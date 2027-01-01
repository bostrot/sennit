"""Tests that the store scripts only ever touch the app with exactly our bundle
id, with invented answers instead of App Store Connect.

    python3 -m unittest discover -s tooling/store
"""

import contextlib
import io
import tempfile
import unittest
from unittest import mock

import build_notes
import iap_products

OURS = {'id': 'ours', 'attributes': {'bundleId': iap_products.PACKAGE}}
OTHER = {'id': 'other', 'attributes': {'bundleId': f'{iap_products.PACKAGE}.beta'}}
WRONG = ([], [OTHER], [{'id': 'other'}], [OURS, dict(OURS, id='twin')])


class OwnAppTest(unittest.TestCase):
    def run_script(self, module, run, apps):
        """What the script asked App Store Connect after the list of apps."""
        asked = []

        def call(method, url, token, body=None, form=None):
            if '/v1/apps?' in url:
                return {'data': apps}
            asked.append((method, url))
            # The product is there already, so nothing would be created.
            return {'data': [{'id': 'iap', 'attributes': {}}]}

        with mock.patch.object(module, 'call', call), \
                mock.patch.object(module, 'asc_token', lambda: 'token'), \
                contextlib.redirect_stdout(io.StringIO()):
            try:
                run()
            finally:
                self.asked = asked

    def test_the_products_are_looked_up_on_our_app(self):
        self.run_script(iap_products, lambda: iap_products.appstore(True), [OTHER, OURS])
        self.assertEqual(len(self.asked), 1)
        self.assertIn('/v1/apps/ours/', self.asked[0][1])

    def test_the_products_stop_without_our_app(self):
        for apps in WRONG:
            with self.assertRaisesRegex(iap_products.ApiError, 'expected exactly one'):
                self.run_script(iap_products, lambda: iap_products.appstore(True), apps)
            self.assertEqual(self.asked, [])

    def notes(self, apps):
        """The apps the notes were put on."""
        used = []
        with tempfile.NamedTemporaryFile('w', suffix='.md') as f, \
                mock.patch.object(build_notes, 'find_build',
                                  lambda app, *a: used.append(app) or 'build'), \
                mock.patch.object(build_notes, 'what_to_test', lambda *a: None), \
                mock.patch.object(build_notes, 'whats_new',
                                  lambda app, *a: used.append(app)):
            f.write('- Polls\n')
            f.flush()
            try:
                self.run_script(build_notes,
                                lambda: build_notes.main(['1.0.1', '7', f.name]), apps)
            finally:
                self.used = used

    def test_the_notes_go_to_our_app(self):
        self.notes([OTHER, OURS])
        self.assertEqual(self.used, ['ours', 'ours'])

    def test_the_notes_stop_without_our_app(self):
        for apps in WRONG:
            with self.assertRaisesRegex(SystemExit, 'FAILED: .*expected exactly one'):
                self.notes(apps)
            self.assertEqual((self.used, self.asked), ([], []))


if __name__ == '__main__':
    unittest.main()
