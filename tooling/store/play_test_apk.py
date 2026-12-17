#!/usr/bin/env python3
"""Turns a branch's App Bundle into a Play-signed APK, on no track.

    play_test_apk.py <bundle.aab> <version code> <out.apk>

For a test build of a branch on the owner's phone, installed over the Play
build so the upgrade is what gets tested. The bundle goes into the app's
bundle library in an edit that names no track, so no tester gets it and
tooling/store/promote.py, which reads only the internal track, never sees
it. Play signs what it generates from the bundle with the app signing key,
the same key as every Play install, and the universal APK it makes is
downloaded to <out.apk>.

The version code must be one main has passed without uploading it: above
everything on any track, so the APK installs as an upgrade, and below
main's own number, so main never needs it.
Credentials as for iap_products.py: GOOGLE_PLAY_SERVICE_ACCOUNT_JSON.
"""

import sys
import time
import urllib.request

from iap_products import PLAY, ApiError, call, play_token

UPLOAD = PLAY.replace('/androidpublisher/v3/', '/upload/androidpublisher/v3/')
TRACKS = ('internal', 'alpha', 'beta', 'production')


def highest_on_tracks(token):
    edit = call('POST', f'{PLAY}/edits', token, body={})['id']
    try:
        codes = [
            int(code)
            for track in (call('GET', f'{PLAY}/edits/{edit}/tracks', token) or {}).get('tracks', [])
            for release in track.get('releases', [])
            for code in release.get('versionCodes', [])
        ]
    finally:
        call('DELETE', f'{PLAY}/edits/{edit}', token)
    return max(codes, default=0)


def on_a_track(token, code):
    edit = call('POST', f'{PLAY}/edits', token, body={})['id']
    try:
        return [
            track['track']
            for track in (call('GET', f'{PLAY}/edits/{edit}/tracks', token) or {}).get('tracks', [])
            for release in track.get('releases', [])
            if str(code) in release.get('versionCodes', [])
        ]
    finally:
        call('DELETE', f'{PLAY}/edits/{edit}', token)


def upload(token, bundle):
    edit = call('POST', f'{PLAY}/edits', token, body={})['id']
    with open(bundle, 'rb') as f:
        data = f.read()
    request = urllib.request.Request(
        f'{UPLOAD}/edits/{edit}/bundles?uploadType=media', data=data, method='POST',
        headers={'Authorization': f'Bearer {token}',
                 'Content-Type': 'application/octet-stream'})
    with urllib.request.urlopen(request, timeout=600) as response:
        response.read()
    # Nothing in this edit asks for review. Play wants the flag only while
    # it holds changes back for review, and refuses it otherwise.
    try:
        call('POST', f'{PLAY}/edits/{edit}:commit', token)
    except ApiError as error:
        if 'changesNotSentForReview' not in str(error):
            raise
        call('POST', f'{PLAY}/edits/{edit}:commit?changesNotSentForReview=true', token)


def universal_apk(token, code, out):
    for _ in range(40):
        apks = (call('GET', f'{PLAY}/generatedApks/{code}', token) or {}).get('generatedApks', [])
        ids = [a['generatedUniversalApk']['downloadId']
               for a in apks if a.get('generatedUniversalApk')]
        if ids:
            request = urllib.request.Request(
                f'{PLAY}/generatedApks/{code}/downloads/{ids[0]}:download?alt=media',
                headers={'Authorization': f'Bearer {token}'})
            with urllib.request.urlopen(request, timeout=600) as response, open(out, 'wb') as f:
                f.write(response.read())
            return
        time.sleep(30)
    raise ApiError(f'Play generated no universal APK for {code}')


def main(argv):
    bundle, code, out = argv[1], int(argv[2]), argv[3]
    token = play_token()
    highest = highest_on_tracks(token)
    if code <= highest:
        raise SystemExit(f'{code} is not above {highest}, the highest code on a track')
    upload(token, bundle)
    tracks = on_a_track(token, code)
    if tracks:
        raise SystemExit(f'{code} is on {", ".join(tracks)}; it must be on none')
    universal_apk(play_token(), code, out)
    print(f'{code}: in the bundle library, on no track; APK at {out}')


if __name__ == '__main__':
    main(sys.argv)
