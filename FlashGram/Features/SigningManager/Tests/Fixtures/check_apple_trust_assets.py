#!/usr/bin/env python3
"""Offline checks for the five embedded PUBLIC Apple PKI certificates.

This verifies the exact bytes in GGSigningAppleTrustAssets.swift: SHA-256 pins,
CA basic constraints/key usage, self-issued roots, WWDR-to-root signatures and
issuer names, pinned validity dates and the Apple WWDR marker. It does NOT run
Swift, SecTrust, OCSP/CRL, Apple developer certificate policy, provisioning or
any signing/installation path. A pass is asset integrity only.
"""

import argparse
import base64
import hashlib
from pathlib import Path
import re
import sys

from cryptography import x509
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa


ROOT = Path(__file__).resolve().parents[5]
SOURCE = ROOT / 'FlashGram/Features/SigningManager/Sources/Core/GGSigningAppleTrustAssets.swift'
MAXIMUM_CERTIFICATE_BYTES = 64 * 1024
WWDR_MARKER = '1.2.840.113635.100.6.2.1'

# name: (url, sha256, anchor, issuer anchor, notBefore, notAfter)
PINNED = {
    'AppleIncRootCertificate': (
        'https://www.apple.com/appleca/AppleIncRootCertificate.cer',
        'b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024', True,
        'AppleIncRootCertificate', 1146001236, 2054670036),
    'AppleRootCA-G2': (
        'https://www.apple.com/certificateauthority/AppleRootCA-G2.cer',
        'c2b9b042dd57830e7d117dac55ac8ae19407d38e41d88f3215bc3a890444a050', True,
        'AppleRootCA-G2', 1398881409, 2187799809),
    'AppleRootCA-G3': (
        'https://www.apple.com/certificateauthority/AppleRootCA-G3.cer',
        '63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179', True,
        'AppleRootCA-G3', 1398881946, 2187800346),
    'AppleWWDRCAG3': (
        'https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer',
        'dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f', False,
        'AppleIncRootCertificate', 1582136027, 1897776000),
    'AppleWWDRCAG6': (
        'https://www.apple.com/certificateauthority/AppleWWDRCAG6.cer',
        'bdd4ed6e74691f0c2bfd01be0296197af1379e0418e2d300efa9c3bef642ca30', False,
        'AppleRootCA-G3', 1616013430, 2089497600),
}

ENTRY = re.compile(
    r'Entry\(name: "(?P<name>[^"]+)", url: "(?P<url>[^"]+)",\s*'
    r'sha256: "(?P<sha256>[0-9a-f]{64})",\s*'
    r'notBefore: (?P<notBefore>[0-9]+), notAfter: (?P<notAfter>[0-9]+), '
    r'issuerAnchor: "(?P<issuer>[^"]+)",\s*'
    r'base64: "(?P<base64>[A-Za-z0-9+/=]+)", isAnchor: (?P<anchor>true|false)\),')


class AssetError(Exception):
    pass


def check(condition, message):
    if not condition:
        raise AssetError(message)


def verify_signature(child, issuer):
    key = issuer.public_key()
    algorithm = child.signature_hash_algorithm
    if isinstance(key, rsa.RSAPublicKey):
        key.verify(child.signature, child.tbs_certificate_bytes, padding.PKCS1v15(), algorithm)
    elif isinstance(key, ec.EllipticCurvePublicKey):
        key.verify(child.signature, child.tbs_certificate_bytes, ec.ECDSA(algorithm))
    else:
        raise AssetError('unsupported issuer key type for ' + child.subject.rfc4514_string())


def extension(certificate, oid):
    for item in certificate.extensions:
        if item.oid.dotted_string == oid:
            return item.value
    return None


def load_entries():
    text = SOURCE.read_text(encoding='utf-8')
    check('BEGIN PRIVATE KEY' not in text and 'BEGIN CERTIFICATE' not in text,
          'embedded PEM/private keys are not allowed')
    entries = [match.groupdict() for match in ENTRY.finditer(text)]
    check(len(entries) == 5, 'expected exactly 5 embedded certificates, found %d' % len(entries))
    check(len({entry['name'] for entry in entries}) == 5, 'duplicate certificate names')
    check({entry['name'] for entry in entries} == set(PINNED), 'embedded certificate names differ from pins')
    for entry in entries:
        pinned = PINNED[entry['name']]
        check(entry['url'] == pinned[0], entry['name'] + ': URL differs from pin')
        check(entry['sha256'] == pinned[1], entry['name'] + ': SHA-256 differs from pin')
        check((entry['anchor'] == 'true') == pinned[2], entry['name'] + ': anchor classification differs')
        check(entry['issuer'] == pinned[3], entry['name'] + ': issuer anchor differs')
        check((int(entry['notBefore']), int(entry['notAfter'])) == pinned[4:],
              entry['name'] + ': validity epoch differs from pin')
    return entries


def check_certificates(entries):
    certificates = {}
    raw_by_name = {}
    for entry in entries:
        raw = base64.b64decode(entry['base64'], validate=True)
        check(base64.b64encode(raw).decode('ascii') == entry['base64'],
              entry['name'] + ': non-canonical base64')
        check(0 < len(raw) <= MAXIMUM_CERTIFICATE_BYTES, entry['name'] + ': size limit')
        check(hashlib.sha256(raw).hexdigest() == entry['sha256'], entry['name'] + ': SHA-256 mismatch')
        certificate = x509.load_der_x509_certificate(raw)
        check(certificate.public_bytes(encoding=serialization.Encoding.DER) == raw,
              entry['name'] + ': DER is not canonical')
        check(int(certificate.not_valid_before_utc.timestamp()) == int(entry['notBefore']),
              entry['name'] + ': notBefore differs')
        check(int(certificate.not_valid_after_utc.timestamp()) == int(entry['notAfter']),
              entry['name'] + ': notAfter differs')

        constraints = certificate.extensions.get_extension_for_class(x509.BasicConstraints).value
        check(constraints.ca, entry['name'] + ': not a CA certificate')
        usage = certificate.extensions.get_extension_for_class(x509.KeyUsage).value
        check(usage.key_cert_sign and usage.crl_sign, entry['name'] + ': missing CA key usage')

        iphone_marker = extension(certificate, WWDR_MARKER)
        if entry['anchor'] == 'true':
            check(certificate.issuer == certificate.subject,
                  entry['name'] + ': root is not self-issued')
            verify_signature(certificate, certificate)
        else:
            check(iphone_marker is not None, entry['name'] + ': missing WWDR marker')
            check(iphone_marker.value == b'\x05\x00', entry['name'] + ': WWDR marker is not DER NULL')
        certificates[entry['name']] = certificate
        raw_by_name[entry['name']] = raw

    for entry in entries:
        if entry['anchor'] == 'true':
            continue
        certificate = certificates[entry['name']]
        anchor = certificates[entry['issuer']]
        check(certificate.issuer == anchor.subject, entry['name'] + ': issuer DN does not match anchor subject')
        verify_signature(certificate, anchor)
        subject_key = certificate.extensions.get_extension_for_class(x509.SubjectKeyIdentifier).value
        authority_key = certificate.extensions.get_extension_for_class(x509.AuthorityKeyIdentifier).value
        anchor_key = anchor.extensions.get_extension_for_class(x509.SubjectKeyIdentifier).value
        check(subject_key.digest != anchor_key.digest, entry['name'] + ': duplicate subject key identifier')
        if authority_key.key_identifier is not None:
            check(authority_key.key_identifier == anchor_key.digest,
                  entry['name'] + ': authority key identifier does not match anchor')

    check(len({hashlib.sha256(raw).hexdigest() for raw in raw_by_name.values()}) == 5,
          'duplicate certificate DER')
    return certificates


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='verify without downloading or rewriting')
    parser.parse_args()
    try:
        entries = load_entries()
        check_certificates(entries)
    except Exception as error:
        print('apple trust assets: FAILED: %s' % error, file=sys.stderr)
        return 1
    anchors = sum(1 for entry in entries if entry['anchor'] == 'true')
    print('apple trust assets: OK: %d public certificates (%d anchors, %d WWDR intermediates); '
          'pins, CA signatures, dates, issuers and markers verified offline; '
          'no SecTrust/revocation/provisioning.' % (len(entries), anchors, len(entries) - anchors))
    return 0


if __name__ == '__main__':
    sys.exit(main())
