#!/usr/bin/env python3
"""What lets the Mac download use the keychain.

    mac_signing.py create-profile
    mac_signing.py fetch-profile <embedded.provisionprofile>
    mac_signing.py entitlements <Release.entitlements> <profile> <out.plist>
    mac_signing.py check <Sennit.app>

The app keeps the keys of the Matrix database and the message index in the
data protection keychain. macOS opens that only to an app that is signed with
an application identifier or a keychain access group, and lets an app claim
those only when a provisioning profile inside it allows them. Up to 1.0.52 the
download had neither: every key was refused (-34018) and both databases stayed
unencrypted.

create-profile is portal work: it runs once, by hand, in ios_signing.yml
(`action: mac-profile`). It makes the Developer ID profile for the team's one
Developer ID certificate, and refuses when there is such a profile already. It
prints nothing about the certificate: the logs of this repository are public. The rest runs in release.yml: fetch-profile only reads from
the portal, entitlements writes what the app is signed with, and check looks
at the finished app and fails when it could not use the keychain. The profile
is no secret, a copy of it is in every download. See docs/RELEASING.md,
"macOS (signing + notarization)".

Credentials for the first two as for ios_signing.py. The last two need macOS.
"""

import base64
import datetime
import os
import plistlib
import subprocess
import sys
import tempfile

from iap_products import ASC, ApiError, asc_token, call
from ios_signing import bundle_id, days_left, get, profiles_named

BUNDLE = 'com.bostrot.weft'
PROFILE_TYPE = 'MAC_APP_DIRECT'
PROFILE_NAME = f'Sennit CI Developer ID {BUNDLE}'

APP_ID = 'com.apple.application-identifier'
TEAM_ID = 'com.apple.developer.team-identifier'
GROUPS = 'keychain-access-groups'

# An app stops launching when its profile runs out, updated or not, so a
# release needs one that outlives it by far. They last 18 years.
MIN_DAYS = 5 * 365


def one_certificate(certificates):
    """The Developer ID Application certificate, when there is just one that
    has not run out. With two, a person has to say which."""
    usable = [c for c in certificates
              if c['attributes']['certificateType'].startswith('DEVELOPER_ID_APPLICATION')
              and days_left(c['attributes']['expirationDate']) > 0]
    if len(usable) != 1:
        raise ApiError(f'{len(usable)} usable Developer ID Application certificates, '
                       'expected one; nothing changed')
    return usable[0]


def refuse_a_second(profiles, bundle):
    """Raises when `profiles` has a Developer ID profile for `bundle`, by our
    name or any other, whatever state it is in."""
    for profile in profiles:
        a = profile['attributes']
        owner = ((profile.get('relationships', {}).get('bundleId') or {})
                 .get('data') or {}).get('id')
        if a['name'] == PROFILE_NAME or (a['profileType'] == PROFILE_TYPE
                                         and owner in (None, bundle)):
            raise ApiError('there is a Developer ID profile for this app already; '
                           'nothing changed')


def create_profile(_argv):
    token = asc_token()
    bundle = bundle_id(BUNDLE, token)
    refuse_a_second(profiles_named(PROFILE_NAME, token), bundle)
    refuse_a_second(get('/v1/profiles', token, limit=200, include='bundleId',
                        **{'filter[profileType]': PROFILE_TYPE}), bundle)
    certificate = one_certificate(get('/v1/certificates', token, limit=200))
    call('POST', f'{ASC}/v1/profiles', token, body={'data': {
        'type': 'profiles',
        'attributes': {'name': PROFILE_NAME, 'profileType': PROFILE_TYPE},
        'relationships': {
            'bundleId': {'data': {'type': 'bundleIds', 'id': bundle}},
            'certificates': {'data': [{'type': 'certificates', 'id': certificate['id']}]},
        },
    }})
    print(f'Created {PROFILE_NAME}')


def fetch_profile(argv):
    active = [p for p in profiles_named(PROFILE_NAME, asc_token())
              if p['attributes']['name'] == PROFILE_NAME
              and p['attributes']['profileType'] == PROFILE_TYPE
              and p['attributes']['profileState'] == 'ACTIVE']
    if not active:
        raise ApiError(f'no active profile "{PROFILE_NAME}"; run ios_signing.yml '
                       'with action mac-profile (docs/RELEASING.md)')
    attributes = active[0]['attributes']
    with open(argv[0], 'wb') as f:
        f.write(base64.b64decode(attributes['profileContent']))
    print(f"Fetched {PROFILE_NAME}, {days_left(attributes['expirationDate'])} days left")


def with_keychain(base, profile):
    """[base] plus what opens the keychain. The access group is spelled like
    the app's identifier, which is the group macOS would use anyway."""
    prefix = profile['ApplicationIdentifierPrefix'][0]
    identifier = f'{prefix}.{BUNDLE}'
    return {
        **base,
        APP_ID: identifier,
        TEAM_ID: profile['TeamIdentifier'][0],
        GROUPS: [identifier],
    }


def allows(allowed, claimed):
    """Whether a profile's value covers a claimed one. A profile may end in a
    wildcard."""
    values = allowed if isinstance(allowed, list) else [allowed]
    return any(value == claimed
               or (isinstance(value, str) and value.endswith('*')
                   and claimed.startswith(value[:-1]))
               for value in values)


def problems(signed, profile, certificate, now):
    """What keeps the app out of the keychain, as sentences. Empty when
    nothing does. `profile` is None when there is none in the app;
    `certificate` is the one the app is signed with, in DER."""
    groups = signed.get(GROUPS) or []
    found = [f'the app is not signed with {key}'
             for key in (APP_ID, TEAM_ID, GROUPS) if not signed.get(key)]
    if profile is None:
        return found + ['there is no Contents/embedded.provisionprofile']
    allowed = profile.get('Entitlements', {})
    claims = [(APP_ID, signed.get(APP_ID)), (TEAM_ID, signed.get(TEAM_ID))]
    claims += [(GROUPS, group) for group in groups]
    for key, claimed in claims:
        if claimed and not allows(allowed.get(key, []), claimed):
            found.append(f'the profile does not allow {key} {claimed}; '
                         'macOS would refuse to start the app')
    if not profile.get('ProvisionsAllDevices'):
        found.append('the profile is not for Developer ID: it names devices')
    if certificate not in profile.get('DeveloperCertificates', []):
        found.append('the profile is not for the certificate the app is signed with')
    left = (profile['ExpirationDate'] - now).days
    if left < MIN_DAYS:
        found.append(f'the profile runs out in {left} days, and the app stops '
                     'launching with it')
    return found


def read_profile(path):
    out = subprocess.run(['security', 'cms', '-D', '-i', path],
                         check=True, capture_output=True).stdout
    return plistlib.loads(out)


def entitlements(argv):
    base_path, profile_path, out_path = argv
    with open(base_path, 'rb') as f:
        base = plistlib.load(f)
    with open(out_path, 'wb') as f:
        plistlib.dump(with_keychain(base, read_profile(profile_path)), f)
    print('The app gets a keychain access group of its own')


def check(argv):
    app = argv[0].rstrip('/')
    out = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', app],
                         check=True, capture_output=True).stdout
    signed = plistlib.loads(out) if out.strip() else {}
    path = os.path.join(app, 'Contents', 'embedded.provisionprofile')
    profile = read_profile(path) if os.path.exists(path) else None
    with tempfile.TemporaryDirectory() as folder:
        prefix = os.path.join(folder, 'certificate')
        subprocess.run(['codesign', '-d', f'--extract-certificates={prefix}', app],
                       check=True, capture_output=True)
        certificate = b''
        if os.path.exists(f'{prefix}0'):
            with open(f'{prefix}0', 'rb') as f:
                certificate = f.read()
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    found = problems(signed, profile, certificate, now)
    for problem in found:
        print(f'::error::Sennit could not keep its keys on a Mac: {problem}')
    if found:
        sys.exit(1)
    print('The app may use the keychain: entitlements, profile and certificate fit')


COMMANDS = {
    'create-profile': create_profile,
    'fetch-profile': fetch_profile,
    'entitlements': entitlements,
    'check': check,
}


if __name__ == '__main__':
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        sys.exit(__doc__)
    try:
        COMMANDS[sys.argv[1]](sys.argv[2:])
    except (ApiError, subprocess.CalledProcessError, KeyError, ValueError) as error:
        sys.exit(f'{sys.argv[1]} failed: {type(error).__name__}: {error}')
