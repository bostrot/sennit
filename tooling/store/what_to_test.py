#!/usr/bin/env python3
"""Puts "What to Test" on an internal test build, and touches nothing else.

    what_to_test.py <version> <build number> <notes file>

build_notes.py would also write "What's New" on an open App Store version.
Credentials as for iap_products.py.
"""

import sys

from build_notes import find_build, what_to_test
from iap_products import ASC, PACKAGE, asc_token, call


def main(argv):
    version, build, path = argv
    with open(path, encoding='utf-8') as f:
        notes = f.read().strip()
    app = call('GET', f'{ASC}/v1/apps?filter[bundleId]={PACKAGE}', asc_token())['data'][0]['id']
    what_to_test(find_build(app, version, build), notes)


if __name__ == '__main__':
    main(sys.argv[1:])
