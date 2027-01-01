"""Tests for check_signed_app.py, and that the repository would pass it.

    python3 -m unittest discover -s tooling/store
"""

import os
import plistlib
import unittest

from check_signed_app import ENTITLEMENT, problems

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
RUNNER = os.path.join(REPO, 'apps', 'weft', 'ios', 'Runner')

GOOD = {ENTITLEMENT: True}


def info(*schemes, family=(1, 2)):
    return {'CFBundleURLTypes': [{'CFBundleURLSchemes': [s]} for s in schemes],
            'UIDeviceFamily': list(family)}


def read(name):
    with open(os.path.join(RUNNER, name), 'rb') as f:
        return plistlib.load(f)


class SignedApp(unittest.TestCase):
    def test_everything_there(self):
        self.assertEqual(problems(info('weft', 'sms'), GOOD, GOOD), [])

    def test_as_1_0_50_was_signed(self):
        found = problems(info('weft'), GOOD, GOOD)
        self.assertEqual(len(found), 1)
        self.assertIn('sms URL scheme', found[0])

    def test_entitlement_lost_while_signing(self):
        for lost in ({}, {ENTITLEMENT: False}):
            found = problems(info('sms'), lost, GOOD)
            self.assertEqual(len(found), 1)
            self.assertIn('not signed with', found[0])

    def test_profile_without_the_capability(self):
        found = problems(info('sms'), GOOD, {})
        self.assertEqual(len(found), 1)
        self.assertIn('profile', found[0])

    def test_no_url_types_and_not_for_iphone(self):
        self.assertEqual(len(problems({'UIDeviceFamily': [2]}, GOOD, GOOD)), 2)


class Repository(unittest.TestCase):
    """The same in the sources, so a pull request fails and not a release."""

    def test_sources_carry_both(self):
        plist = {**read('Info.plist'), 'UIDeviceFamily': [1, 2]}
        entitlements = read('Runner.entitlements')
        self.assertEqual(problems(plist, entitlements, entitlements), [])

    def test_the_release_is_checked_before_it_is_uploaded(self):
        path = os.path.join(REPO, '.github', 'workflows', 'deploy_testflight.yml')
        with open(path) as f:
            workflow = f.read()
        steps = ['xcodebuild archive', 'Sennit.xcarchive/Products/Applications/Runner.app',
                 'xcodebuild -exportArchive', 'check_signed_app.py "$ipa"']
        at = [workflow.index(step) for step in steps]
        self.assertEqual(at, sorted(at))


if __name__ == '__main__':
    unittest.main()
