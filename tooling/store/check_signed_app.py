#!/usr/bin/env python3
"""Fails when a signed Sennit for iPhone lacks what iOS wants before it offers
the app for SMS, MMS and RCS.

    check_signed_app.py <Runner.app | Sennit.ipa>

iOS says nothing when one of these is missing: the app is just not in the list
under Settings, Apps, Default Apps, Messaging. 1.0.50 had the entitlement and
not the sms scheme. Reads the finished app and not the repository, because
signing takes the entitlements from the profile as well. Needs macOS.
"""

import os
import plistlib
import subprocess
import sys
import tempfile

ENTITLEMENT = 'com.apple.developer.carrier-messaging-app'

# What LaunchServices asks of a candidate besides the entitlement. Apple
# documents the like only for the other messaging default (`im`); see
# docs/architecture/sms-integration.md.
SCHEME = 'sms'


def problems(info, entitlements, profile_entitlements):
    """What keeps an app from being offered, as sentences. Empty when
    nothing does."""
    found = []
    if entitlements.get(ENTITLEMENT) is not True:
        found.append(f'the app is not signed with {ENTITLEMENT}')
    if profile_entitlements.get(ENTITLEMENT) is not True:
        found.append(f'the embedded profile does not allow {ENTITLEMENT}; '
                     'run ios_signing.yml (see adr-002, "Renewal")')
    schemes = {scheme.lower()
               for kind in info.get('CFBundleURLTypes', [])
               for scheme in kind.get('CFBundleURLSchemes', [])}
    if SCHEME not in schemes:
        found.append(f'Info.plist does not claim the {SCHEME} URL scheme')
    if 1 not in info.get('UIDeviceFamily', []):
        found.append('the app is not built for iPhone')
    return found


def _plist(command):
    out = subprocess.run(command, check=True, capture_output=True).stdout
    return plistlib.loads(out) if out.strip() else {}


def check_app(app):
    with open(os.path.join(app, 'Info.plist'), 'rb') as f:
        info = plistlib.load(f)
    profile = os.path.join(app, 'embedded.mobileprovision')
    allowed = {}
    if os.path.exists(profile):
        allowed = _plist(['security', 'cms', '-D', '-i', profile]).get('Entitlements', {})
    signed = _plist(['codesign', '-d', '--entitlements', '-', '--xml', app])
    return problems(info, signed, allowed)


def main(argv):
    if len(argv) != 1:
        sys.exit(__doc__)
    path = argv[0].rstrip('/')
    if path.endswith('.ipa'):
        with tempfile.TemporaryDirectory() as folder:
            subprocess.run(['ditto', '-x', '-k', path, folder], check=True)
            found = check_app(os.path.join(folder, 'Payload', 'Runner.app'))
    else:
        found = check_app(path)
    for problem in found:
        print(f'::error::iOS will not offer Sennit for SMS: {problem}')
    if found:
        sys.exit(1)
    print('Signed for SMS, MMS and RCS: the entitlement, the profile and the sms scheme are there')


if __name__ == '__main__':
    main(sys.argv[1:])
