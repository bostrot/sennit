"""Tests for the Microsoft Store package: msix_config and its release.yml steps.

    python3 -m unittest discover -s tooling/store
"""

import glob
import os
import re
import unittest

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def read(*parts):
    with open(os.path.join(REPO, *parts), encoding='utf-8') as f:
        return f.read()


CONFIG = read('apps', 'weft', 'pubspec.yaml').split('\nmsix_config:\n', 1)[1]
WORKFLOW = read('.github', 'workflows', 'release.yml')
VARIABLES = ('MS_STORE_IDENTITY_NAME', 'MS_STORE_PUBLISHER',
             'MS_STORE_PUBLISHER_DISPLAY_NAME', 'MS_STORE_DISPLAY_NAME')


def value(key):
    return re.search(rf'^ +{key}: (.+)$', CONFIG, re.M).group(1)


def step(name):
    return WORKFLOW.split(f'- name: {name}\n', 1)[1].split('\n      - ', 1)[0]


class MsixPackageTest(unittest.TestCase):
    def test_the_identity_is_only_placeholders(self):
        for key in ('display_name', 'publisher_display_name', 'identity_name'):
            self.assertTrue(value(key).startswith('PARTNER-CENTER-'), key)
        self.assertEqual(value('publisher'), 'CN=PARTNER-CENTER-PUBLISHER-ID')

    def test_notification_clicks_use_the_apps_guid(self):
        dart = read('apps', 'weft', 'lib', 'services', 'notifications',
                    'notification_service.dart')
        guid = re.search(r"storeToastGuid = '([0-9a-f-]{36})'", dart).group(1)
        self.assertEqual(value('clsid'), guid)

    def test_every_language_of_the_app_is_declared(self):
        declared = {tag.split('-')[0] for tag in value('languages').split(',')}
        arbs = glob.glob(os.path.join(REPO, 'apps', 'weft', 'lib', 'l10n', 'app_*.arb'))
        self.assertEqual(declared, {os.path.basename(p)[4:-4] for p in arbs})

    def test_nothing_is_built_until_all_four_values_are_set(self):
        package = step('Microsoft Store package')
        for name in VARIABLES:
            self.assertIn(f"vars.{name} != ''", package)
            self.assertIn(f'$env:{name}', package)

    def test_a_failure_does_not_stop_the_release(self):
        for name in ('Microsoft Store package', 'Keep the Microsoft Store package'):
            self.assertIn('continue-on-error: true', step(name))

    def test_the_zip_is_made_first_and_the_package_is_not_published(self):
        self.assertLess(WORKFLOW.index('windows-x64.zip"'),
                        WORKFLOW.index('- name: Microsoft Store package'))
        publish = WORKFLOW.split('\n  publish:\n', 1)[1]
        self.assertLess(publish.index('rm -f dist/*.msix'), publish.index('files: dist/*'))


if __name__ == '__main__':
    unittest.main()
