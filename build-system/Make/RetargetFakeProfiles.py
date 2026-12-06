"""Rewrite the self-signed provisioning profiles for a different application id.

`build-system/fake-codesigning` ships profiles issued for `ph.telegra.Telegraph`. A private
build uses its own bundle id, and Make.py refuses to build unless a profile's
`application-identifier` is `<team_id>.<bundle_id>` (it reads `aps-environment` from it), so the
profiles have to be re-issued for that bundle id.

The profiles are only a signing vehicle for an *unsigned* IPA: the certificate inside is
self-signed, so nothing verifies against Apple. That lets us re-issue them without macOS - the
payload is a plain plist and the container is a CMS/PKCS7 signed message, both of which OpenSSL
handles.

    python3 build-system/Make/RetargetFakeProfiles.py \
        --profiles build-system/fake-codesigning/profiles \
        --certs build-system/fake-codesigning/certs \
        --from-id ph.telegra.Telegraph \
        --to-id com.local.telegram
"""

import argparse
import datetime
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

# The self-signed certificate is valid until 2030; a profile that expired would be rejected by
# the signing step, so the re-issued ones are given a comfortable lifetime.
ALWAYS_VALID_UNTIL = datetime.datetime(2035, 1, 1, 0, 0, 0)


def decode_profile(path):
    """Return the plist payload of a `.mobileprovision` file."""
    result = subprocess.run(
        ['openssl', 'smime', '-inform', 'der', '-verify', '-noverify', '-in', path],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE
    )
    if result.returncode != 0:
        raise SystemExit('Could not decode {}: {}'.format(path, result.stderr.decode('utf-8', 'replace')))
    return plistlib.loads(result.stdout)


def load_certificate(certs_path):
    """Extract the certificate (DER) and its key (PEM) from the self-signed p12."""
    p12_path = os.path.join(certs_path, 'SelfSigned.p12')
    if not os.path.exists(p12_path):
        raise SystemExit('{} does not exist'.format(p12_path))

    # OpenSSL 3 needs -legacy for this p12 (RC2/3DES); 1.1 rejects the flag, so try both.
    for extra in (['-legacy'], []):
        result = subprocess.run(
            ['openssl', 'pkcs12', '-in', p12_path, '-passin', 'pass:', '-nodes'] + extra,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE
        )
        if result.returncode == 0:
            break
    else:
        raise SystemExit('Could not read {}: {}'.format(p12_path, result.stderr.decode('utf-8', 'replace')))

    pem = result.stdout
    cert_pem = pem.split(b'-----END CERTIFICATE-----')[0] + b'-----END CERTIFICATE-----\n'
    key_start = pem.index(b'-----BEGIN')
    key_end = pem.index(b'-----END PRIVATE KEY-----') + len(b'-----END PRIVATE KEY-----\n')
    key_pem = pem[key_start:key_end]

    cert_der = subprocess.run(
        ['openssl', 'x509', '-outform', 'DER'], input=cert_pem,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True
    ).stdout
    return cert_der, cert_pem, key_pem


def retarget(payload, from_id, to_id, certificate_der):
    """Point a profile payload at another application id."""
    entitlements = payload.get('Entitlements', {})

    identifier = entitlements.get('application-identifier', '')
    if not identifier.endswith(from_id) and ('.' + from_id) not in identifier:
        raise SystemExit('Unexpected application-identifier: {}'.format(identifier))
    entitlements['application-identifier'] = identifier.replace(from_id, to_id)

    groups = entitlements.get('com.apple.security.application-groups')
    if groups is not None:
        entitlements['com.apple.security.application-groups'] = [g.replace(from_id, to_id) for g in groups]

    for key in (
        'com.apple.developer.icloud-container-identifiers',
        'com.apple.developer.icloud-container-development-container-identifiers',
        'com.apple.developer.ubiquity-container-identifiers',
    ):
        if key in entitlements:
            entitlements[key] = [v.replace(from_id, to_id) for v in entitlements[key]]

    if 'com.apple.developer.ubiquity-kvstore-identifier' in entitlements:
        entitlements['com.apple.developer.ubiquity-kvstore-identifier'] = \
            entitlements['com.apple.developer.ubiquity-kvstore-identifier'].replace(from_id, to_id)

    if 'com.apple.developer.in-app-payments' in entitlements:
        entitlements['com.apple.developer.in-app-payments'] = [
            v.replace('merchant.' + from_id, 'merchant.' + to_id) for v in entitlements['com.apple.developer.in-app-payments']
        ]

    # The host app is the only profile with an aps-environment; Make.py reads it from there.
    payload['DeveloperCertificates'] = [certificate_der]
    payload['ExpirationDate'] = ALWAYS_VALID_UNTIL
    payload.pop('DER-Encoded-Profile', None)
    return payload


def sign_profile(payload, destination, certificate_pem, key_pem):
    """Write the payload as a CMS-signed `.mobileprovision`, the format `security cms -D` reads."""
    with tempfile.TemporaryDirectory() as work_dir:
        plist_path = os.path.join(work_dir, 'payload.plist')
        cert_path = os.path.join(work_dir, 'cert.pem')
        key_path = os.path.join(work_dir, 'key.pem')

        with open(plist_path, 'wb') as f:
            plistlib.dump(payload, f)
        with open(cert_path, 'wb') as f:
            f.write(certificate_pem)
        with open(key_path, 'wb') as f:
            f.write(key_pem)

        result = subprocess.run(
            ['openssl', 'cms', '-sign', '-binary', '-nodetach', '-outform', 'DER',
             '-in', plist_path, '-signer', cert_path, '-inkey', key_path,
             '-md', 'sha256', '-out', destination],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE
        )
        if result.returncode != 0:
            raise SystemExit('Could not sign {}: {}'.format(destination, result.stderr.decode('utf-8', 'replace')))


def team_prefix(identifier):
    """`C67CF9S4VU.com.local.telegram` -> `C67CF9S4VU`."""
    return identifier.split('.', 1)[0]


def detect_source_identifier(profiles_path):
    """Read the application id the profiles are currently issued for."""
    host = os.path.join(profiles_path, 'Telegram.mobileprovision')
    if not os.path.exists(host):
        raise SystemExit('{} does not exist'.format(host))
    return decode_profile(host)['Entitlements']['application-identifier']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--profiles', required=True)
    parser.add_argument('--certs', required=True)
    parser.add_argument('--from-id', required=False, help='Application id to rewrite from; detected from Telegram.mobileprovision when omitted.')
    parser.add_argument('--to-id', required=True)
    args = parser.parse_args()

    certificate_der, certificate_pem, key_pem = load_certificate(args.certs)

    names = sorted(n for n in os.listdir(args.profiles) if n.endswith('.mobileprovision'))
    if not names:
        raise SystemExit('No profiles in {}'.format(args.profiles))

    current = detect_source_identifier(args.profiles)
    from_id = args.from_id or (current[len(team_prefix(current)) + 1:])

    for name in names:
        path = os.path.join(args.profiles, name)
        payload = retarget(decode_profile(path), from_id, args.to_id, certificate_der)

        staged = path + '.new'
        sign_profile(payload, staged, certificate_pem, key_pem)

        # Read the result back the way Make.py will, so a broken signature fails here and not in CI.
        check = decode_profile(staged)
        if check['Entitlements']['application-identifier'] != payload['Entitlements']['application-identifier']:
            raise SystemExit('Round-trip check failed for {}'.format(name))

        shutil.move(staged, path)
        print('{}: {}'.format(name, payload['Entitlements']['application-identifier']))

    host = [n for n in names if n == 'Telegram.mobileprovision']
    for name in host:
        payload = decode_profile(os.path.join(args.profiles, name))
        if 'aps-environment' not in payload['Entitlements']:
            raise SystemExit('{} lost its aps-environment entitlement'.format(name))


if __name__ == '__main__':
    main()
