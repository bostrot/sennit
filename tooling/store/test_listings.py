"""Tests for listings.py: every listing fits its store, and "What's New"
falls back as described. Run with `python3 -m unittest discover -s tooling/store`."""

import os
import unittest

import listings


class ListingsTest(unittest.TestCase):
    def test_every_language_fits_the_stores(self):
        # load() exits with the list of what does not fit.
        loaded = listings.load()
        self.assertEqual(set(loaded), set(listings.LOCALES))

    def test_app_store_copy_names_no_other_platform(self):
        # Guideline 2.3.10: Play-only lines stay out, and the marker never ships.
        for language, fields in listings.load().items():
            self.assertNotIn('android', fields['appstore_description'].lower(), language)
            self.assertNotIn(listings.PLAY_ONLY, fields['description'], language)
            self.assertIn('Android', fields['description'], language)

    def test_play_copy_leaves_out_apples_terms(self):
        for language, fields in listings.load().items():
            self.assertNotIn('apple.com', fields['description'], language)
            self.assertNotIn(listings.APPSTORE_ONLY, fields['description'], language)
            self.assertNotIn(listings.APPSTORE_ONLY, fields['appstore_description'], language)

    def test_app_store_copy_links_the_terms(self):
        # Guideline 3.1.2(c): with a subscription, every localization's
        # description links the Terms of Use (EULA) and the privacy policy.
        for language, fields in listings.load().items():
            for url in ('https://www.apple.com/legal/internet-services/itunes/dev/stdeula/',
                        'https://erictrenkel.com/apps/sennit/terms.html',
                        listings.PRIVACY_URL):
                self.assertIn(url, fields['appstore_description'], language)

    def test_every_language_has_screenshots(self):
        for language in listings.LOCALES:
            for pattern in {**listings.PLAY_IMAGES, **listings.ASC_IMAGES}.values():
                self.assertTrue(listings.shots(language, pattern), f'{language}/{pattern}')

    def test_whats_new_falls_back_to_a_generic_line(self):
        self.assertEqual(listings.whats_new('fr', 'fr-FR', '0.0.0'),
                         listings.WHATS_NEW['fr'])

    def test_whats_new_reads_the_play_text(self):
        notes = listings.NOTES
        version = '1.0.26'
        if not os.path.exists(os.path.join(notes, f'{version}.play.de-DE.md')):
            self.skipTest('no Play text for 1.0.26')
        text = listings.whats_new('de', 'de-DE', version)
        self.assertTrue(text.startswith('• '))


if __name__ == '__main__':
    unittest.main()
