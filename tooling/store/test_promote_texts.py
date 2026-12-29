"""Tests for the store texts promote.py puts on the App Store version before
it submits, against a fake App Store.

    python3 -m unittest discover -s tooling/store
"""

import contextlib
import copy
import datetime
import io
import shutil
import tempfile
import unittest
from unittest import mock

import iap_products
import listings
import promote
from iap_products import ApiError

NOW = datetime.datetime(2026, 11, 21, 2, 4, tzinfo=datetime.timezone.utc)
TEXT_STEP = 'set description, keywords, promotional text and links'


def current_texts(locale, **changes):
    attributes = listings.version_attributes(listings.load()[listings.language_of(locale)])
    return {'locale': locale, 'whatsNew': 'old', **attributes, **changes}


class FakeAppStore:
    """Holds the App Store versions and answers what promote.py asks."""

    def __init__(self, versions):
        # id -> {'string', 'state', 'build', 'locs': {locale: attributes}}
        self.versions = versions
        self.writes = []
        self.fail_on = None
        self.apps = [{'id': 'app', 'attributes': {'bundleId': promote.PACKAGE}}]

    def call(self, method, url, token, body=None, form=None):
        path = url.split('/v1/', 1)[1]
        bare = path.split('?')[0]
        parts = bare.split('/')
        if method != 'GET':
            if (self.fail_on and self.fail_on[0] == bare
                    and self.fail_on[1] in body['data']['attributes']):
                raise ApiError(f'{method} {bare} -> 409 the fake says no')
            self.writes.append((method, bare, copy.deepcopy(body)))
        if method == 'GET':
            return self.get(bare, parts)
        data = (body or {}).get('data')
        if bare == 'appStoreVersions':
            # Apple starts a new version with a copy of the one on sale.
            sale = next(v for v in self.versions.values() if v['state'] == 'READY_FOR_SALE')
            self.versions['new'] = {
                'string': data['attributes']['versionString'], 'state': 'PREPARE_FOR_SUBMISSION',
                'build': None, 'locs': copy.deepcopy(sale['locs'])}
            return {'data': {'id': 'new'}}
        if parts[0] == 'appStoreVersionLocalizations' and method == 'PATCH':
            vid, locale = parts[1].split(':')
            self.versions[vid]['locs'][locale].update(data['attributes'])
        if bare == 'reviewSubmissions':
            return {'data': {'id': 'submission'}}
        return {}

    def get(self, bare, parts):
        if bare == 'apps':
            return {'data': self.apps}
        if bare == 'builds':
            return {'data': [{
                'id': 'b412',
                'attributes': {
                    'version': '412', 'uploadedDate': '2026-11-20T20:00:00+00:00',
                    'processingState': 'VALID', 'expired': False,
                    'buildAudienceType': 'APP_STORE_ELIGIBLE', 'usesNonExemptEncryption': False},
                'relationships': {'preReleaseVersion': {'data': {'id': 'pre'}}}}],
                'included': [{'type': 'preReleaseVersions', 'id': 'pre',
                              'attributes': {'version': '1.0.16'}}]}
        if bare == 'apps/app/appStoreVersions':
            return {
                'data': [{
                    'id': vid,
                    'attributes': {'versionString': v['string'], 'appStoreState': v['state']},
                    'relationships': {'build': {'data': v['build'] and {'id': f'n{v["build"]}'}}},
                } for vid, v in self.versions.items()],
                'included': [{'type': 'builds', 'id': f'n{v["build"]}',
                              'attributes': {'version': str(v['build'])}}
                             for v in self.versions.values() if v['build']]}
        if parts[0] == 'appStoreVersions' and parts[-1] == 'appStoreVersionLocalizations':
            vid = parts[1]
            return {'data': [{'id': f'{vid}:{locale}', 'attributes': copy.deepcopy(a)}
                             for locale, a in self.versions[vid]['locs'].items()]}
        return {'data': []}

    def text_writes(self):
        """(localization id, fields) of every text PATCH, "What's New" aside."""
        return [(path.split('/')[1], sorted(body['data']['attributes']))
                for method, path, body in self.writes
                if path.startswith('appStoreVersionLocalizations/')
                and set(body['data']['attributes']) != {'whatsNew'}]

    def submitted(self):
        return any(path == 'reviewSubmissions/submission' for _, path, _ in self.writes)


def version(state, string, build, **locs):
    return {'string': string, 'state': state, 'build': build,
            'locs': locs or {
                'en-US': current_texts('en-US', keywords='old,words'),
                'de-DE': current_texts('de-DE', keywords='alt')}}


def on_sale(**locs):
    return version('READY_FOR_SALE', '1.0.15', 405, **locs)


class PromoteTextsTest(unittest.TestCase):
    def run_appstore(self, store, apply=True):
        def check(candidate, _):
            candidate.sha = 'a' * 40
            candidate.ci_green = candidate.deployed = candidate.released = True

        output = io.StringIO()
        with mock.patch.object(promote, 'call', store.call), \
                mock.patch.object(listings, 'call', store.call), \
                mock.patch.object(iap_products, 'call', store.call), \
                mock.patch.object(promote, 'asc_token', lambda: 'token'), \
                mock.patch.object(promote, 'check_commit', check), \
                mock.patch.object(promote, 'release_notes', lambda *a: '• Polls'), \
                contextlib.redirect_stdout(output):
            try:
                return promote.appstore(apply, False, NOW, 192), output.getvalue()
            finally:
                self.output = output.getvalue()

    def assert_texts_set(self, store, vid):
        for locale, attributes in store.versions[vid]['locs'].items():
            wanted = current_texts(locale)
            del wanted['whatsNew']
            self.assertEqual({k: attributes[k] for k in wanted}, wanted)

    def assert_texts_before_submission(self, store):
        paths = [path for _, path, _ in store.writes]
        last_text = max(i for i, path in enumerate(paths)
                        if path.startswith('appStoreVersionLocalizations/'))
        self.assertLess(last_text, paths.index('reviewSubmissions'))

    def test_a_new_version_gets_the_texts_before_it_is_submitted(self):
        store = FakeAppStore({'live': on_sale()})
        self.run_appstore(store)
        self.assertEqual(store.text_writes(),
                         [('new:en-US', ['keywords']), ('new:de-DE', ['keywords'])])
        self.assert_texts_set(store, 'new')
        self.assert_texts_before_submission(store)
        self.assertTrue(store.submitted())
        # No language is added, nothing on sale, no name or screenshot touched.
        self.assertEqual(set(store.versions['new']['locs']), {'en-US', 'de-DE'})
        self.assertEqual(store.versions['live']['locs']['en-US']['keywords'], 'old,words')
        paths = [path for _, path, _ in store.writes]
        self.assertFalse([p for p in paths if 'appInfo' in p or 'Screenshot' in p])
        self.assertNotIn(('POST', 'appStoreVersionLocalizations'),
                         [(m, p) for m, p, _ in store.writes])

    def test_an_open_version_gets_the_texts(self):
        store = FakeAppStore({
            'live': on_sale(),
            'open': version('PREPARE_FOR_SUBMISSION', '1.0.16', None,
                            **{'en-US': current_texts('en-US', description='draft',
                                                      marketingUrl=None)})})
        self.run_appstore(store)
        self.assertEqual(store.text_writes(),
                         [('open:en-US', ['description', 'marketingUrl'])])
        self.assert_texts_set(store, 'open')
        self.assert_texts_before_submission(store)
        self.assertTrue(store.submitted())

    def test_the_report_lists_the_fields_and_writes_nothing(self):
        store = FakeAppStore({'live': on_sale()})
        _, output = self.run_appstore(store, apply=False)
        self.assertEqual(store.writes, [])
        self.assertIn(f'would {TEXT_STEP}', output)
        self.assertIn('en-US version: keywords', output)
        self.assertIn('en-US keywords differs from 1.0.15 on sale', output)
        self.assertIn('-old,words', output)
        self.assertNotIn('description differs', output)

    def test_a_text_too_long_stops_before_anything_is_written(self):
        folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, folder)
        shutil.copytree(listings.LISTINGS, folder, dirs_exist_ok=True)
        with open(f'{folder}/de/keywords.txt', 'w', encoding='utf-8') as f:
            f.write('x' * 101)
        for apply in (True, False):
            store = FakeAppStore({'live': version(
                'READY_FOR_SALE', '1.0.15', 405, **{'en-US': {'locale': 'en-US'}})})
            with mock.patch.object(listings, 'LISTINGS', folder), \
                    self.assertRaisesRegex(ApiError, 'nothing submitted(.|\n)*de/keywords'):
                self.run_appstore(store, apply=apply)
            self.assertEqual(store.writes, [])

    def test_an_error_halfway_submits_nothing_and_says_why(self):
        store = FakeAppStore({'live': on_sale()})
        # "What's New" goes to the same localization first; only the texts fail.
        store.fail_on = ('appStoreVersionLocalizations/new:de-DE', 'keywords')
        with self.assertRaisesRegex(
                ApiError, 'setting the store texts failed, nothing submitted(.|\n)*409'):
            self.run_appstore(store)
        self.assertEqual(store.text_writes(), [('new:en-US', ['keywords'])])
        self.assertFalse(store.submitted())
        self.assertFalse([p for _, p, _ in store.writes if p.startswith('reviewSubmission')])

    def test_a_version_in_review_is_never_touched(self):
        store = FakeAppStore({'live': on_sale(),
                              'review': version('IN_REVIEW', '1.0.16', 412)})
        for apply in (True, False):
            decision, output = self.run_appstore(store, apply=apply)
            self.assertFalse(decision.promote)
        self.assertEqual(store.writes, [])
        self.assertIn('differs from 1.0.15 on sale', output)

    def test_only_the_app_with_exactly_our_bundle_id_is_taken(self):
        ours = {'id': 'app', 'attributes': {'bundleId': promote.PACKAGE}}
        other = {'id': 'other', 'attributes': {'bundleId': f'{promote.PACKAGE}.beta'}}
        store = FakeAppStore({'live': on_sale()})
        store.apps = [other, ours]
        self.run_appstore(store)
        self.assertTrue(store.submitted())

        nameless = {'id': 'other', 'attributes': {}}
        for apps, given in (([], 'none'), ([other], 'beta'), ([nameless], 'None'),
                            ([ours, dict(ours, id='twin')], '2 apps')):
            for apply in (True, False):
                store = FakeAppStore({'live': on_sale()})
                store.apps = apps
                with self.assertRaisesRegex(ApiError, 'expected exactly one') as raised:
                    self.run_appstore(store, apply=apply)
                self.assertIn(given, str(raised.exception))
                self.assertEqual(store.writes, [])

    def test_unchanged_texts_are_not_written(self):
        same = {locale: current_texts(locale) for locale in ('en-US', 'de-DE')}
        store = FakeAppStore({'live': on_sale(**same)})
        self.run_appstore(store)
        self.assertEqual(store.text_writes(), [])
        self.assertTrue(store.submitted())

        store = FakeAppStore({'live': on_sale(**copy.deepcopy(same))})
        _, output = self.run_appstore(store, apply=False)
        self.assertIn('en-US version: unchanged', output)
        self.assertIn('no text differs from 1.0.15 on sale', output)


if __name__ == '__main__':
    unittest.main()
