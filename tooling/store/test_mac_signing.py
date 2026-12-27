"""Tests for mac_signing.py, and that release.yml uses it.

    python3 -m unittest discover -s tooling/store
"""

import datetime
import os
import plistlib
import unittest

from iap_products import ApiError
from mac_signing import (APP_ID, BUNDLE, GROUPS, PROFILE_NAME, PROFILE_TYPE, TEAM_ID,
                         one_certificate, problems, refuse_a_second, with_keychain)

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
NOW = datetime.datetime(2027, 1, 4)
CERTIFICATE = b'the Developer ID certificate'

PROFILE = {
    'ApplicationIdentifierPrefix': ['TEAM123456'],
    'TeamIdentifier': ['TEAM123456'],
    'ProvisionsAllDevices': True,
    'DeveloperCertificates': [CERTIFICATE],
    'ExpirationDate': datetime.datetime(2045, 1, 4),
    'Entitlements': {
        APP_ID: f'TEAM123456.{BUNDLE}',
        TEAM_ID: 'TEAM123456',
        GROUPS: ['TEAM123456.*'],
    },
}


def base():
    path = os.path.join(REPO, 'apps', 'weft', 'macos', 'Runner', 'Release.entitlements')
    with open(path, 'rb') as f:
        return plistlib.load(f)


def found(signed=None, certificate=CERTIFICATE, **profile):
    signed = with_keychain(base(), PROFILE) if signed is None else signed
    return problems(signed, {**PROFILE, **profile}, certificate, NOW)


class SignedMacApp(unittest.TestCase):
    def test_signed_as_the_release_is(self):
        self.assertEqual(found(), [])

    def test_the_rest_of_the_entitlements_stays(self):
        signed = with_keychain(base(), PROFILE)
        for key, value in base().items():
            self.assertEqual(signed[key], value)

    def test_as_1_0_52_was_signed(self):
        text = ' '.join(problems(base(), None, CERTIFICATE, NOW))
        for missing in (APP_ID, GROUPS, 'embedded.provisionprofile'):
            self.assertIn(missing, text)

    def test_one_entitlement_lost(self):
        for key in (APP_ID, TEAM_ID, GROUPS):
            signed = with_keychain(base(), PROFILE)
            del signed[key]
            self.assertEqual(found(signed), [f'the app is not signed with {key}'])

    def test_another_teams_group(self):
        signed = {**with_keychain(base(), PROFILE), GROUPS: ['OTHER.app']}
        self.assertIn('does not allow', found(signed)[0])

    def test_wrong_profile(self):
        self.assertIn('names devices', found(ProvisionsAllDevices=False)[0])
        self.assertIn('certificate', found(certificate=b'another')[0])
        self.assertIn('runs out', found(ExpirationDate=datetime.datetime(2028, 1, 1))[0])


def certificate(kind='DEVELOPER_ID_APPLICATION_G2', expires='2099-01-01T00:00:00Z'):
    return {'attributes': {'certificateType': kind, 'expirationDate': expires}}


def portal_profile(name='Another', kind=PROFILE_TYPE, bundle='B1'):
    return {'attributes': {'name': name, 'profileType': kind},
            'relationships': {'bundleId': {'data': {'type': 'bundleIds', 'id': bundle}}}}


class CreatingTheProfile(unittest.TestCase):
    def test_only_the_one_valid_developer_id_certificate(self):
        good = certificate()
        others = [certificate('DISTRIBUTION'), certificate(expires='2020-01-01T00:00:00Z')]
        self.assertIs(one_certificate([*others, good]), good)
        for wrong in (others, [good, certificate()]):
            with self.assertRaises(ApiError):
                one_certificate(wrong)

    def test_refused_when_there_is_one(self):
        for there in (portal_profile(), portal_profile(PROFILE_NAME, 'IOS_APP_STORE', 'B2')):
            with self.assertRaises(ApiError):
                refuse_a_second([there], 'B1')
        refuse_a_second([], 'B1')
        refuse_a_second([portal_profile(bundle='B2'),
                         portal_profile(kind='IOS_APP_STORE')], 'B1')


class Workflow(unittest.TestCase):
    def test_the_release_is_checked_before_it_is_packaged(self):
        with open(os.path.join(REPO, '.github', 'workflows', 'release.yml')) as f:
            text = f.read()
        steps = ['mac_signing.py fetch-profile', 'mac_signing.py entitlements',
                 'mac_signing.py check "$APP"', 'xcrun notarytool submit',
                 'dist/Sennit-$VERSION-macos.zip']
        places = [text.find(step) for step in steps]
        self.assertNotIn(-1, places)
        self.assertEqual(places, sorted(places))

    def test_making_the_profile_lists_no_certificates(self):
        # The logs are public.
        with open(os.path.join(REPO, '.github', 'workflows', 'ios_signing.yml')) as f:
            text = f.read()
        step = text[text.index('- name: List the certificates'):]
        self.assertIn("if: inputs.action != 'mac-profile'", step[:step.index('run:')])

    def test_a_local_build_needs_no_profile(self):
        # In the committed file these would keep `flutter build macos` from
        # starting for anyone without the team's certificate.
        for key in (APP_ID, TEAM_ID, GROUPS):
            self.assertNotIn(key, base())


if __name__ == '__main__':
    unittest.main()
