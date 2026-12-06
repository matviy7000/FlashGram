#!/usr/bin/env python3
"""PUBLIC synthetic developer-purpose certificates; never Apple trust evidence.

One ephemeral non-Apple RSA key signs controls and deliberately defective TBS
fields. No private key is retained. --check checks hashes, fresh DER/X509 fields
and raw certificate signatures, NOT Swift execution, Apple trust or revocation.
"""

import argparse
import base64
from datetime import datetime, timezone
import hashlib
from pathlib import Path
import re

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

from generate_cms import DER, integer, seq, tlv


OUTPUT = Path(__file__).resolve().parents[1] / 'GGSigningSyntheticDeveloperCertificates.swift'
TEAM = 'TEAMID1234'
CONTROLS = ('iphone', 'unified', 'noBasicConstraints', 'printableTeam',
            'multiAttributeRDN', 'futureGeneralized', 'unknownNoncritical')
NEGATIVES = {
    'noTeam': 'invalidTeam', 'duplicateTeam': 'invalidTeam', 'lowerTeam': 'invalidTeam',
    'unicodeTeam': 'invalidTeam', 'whitespaceTeam': 'invalidTeam', 'nulTeam': 'invalidTeam',
    'noMarker': 'unsupportedPurpose', 'macOnly': 'unsupportedPurpose',
    'otherApplePurpose': 'unsupportedPurpose', 'ca': 'unsupportedPurpose',
    'noKU': 'unsupportedPurpose', 'noEKU': 'unsupportedPurpose',
    'extraKU': 'unsupportedPurpose', 'nonDigitalKU': 'unsupportedPurpose',
    'serverEKU': 'unsupportedPurpose', 'multipleEKU': 'unsupportedPurpose',
    'unknownCritical': 'unsupportedPurpose', 'invalidMarkerValue': 'unsupportedPurpose',
    'duplicateExtension': 'malformedCertificate', 'explicitFalse': 'malformedCertificate',
    'noncanonicalTrue': 'malformedCertificate', 'nonminimalOID': 'malformedCertificate',
}
OID = {
    'ou': bytes.fromhex('55040b'), 'cn': bytes.fromhex('550403'),
    'ku': bytes.fromhex('551d0f'), 'eku': bytes.fromhex('551d25'), 'basic': bytes.fromhex('551d13'),
    'code': bytes.fromhex('2b06010505070303'), 'server': bytes.fromhex('2b06010505070301'),
    'iphone': bytes.fromhex('2a864886f76364060102'), 'mac': bytes.fromhex('2a864886f7636406010c'),
    'distribution': bytes.fromhex('2a864886f76364060104'), 'unknown': bytes.fromhex('2a0304'),
}


def attribute(name, value, tag=12):
    return seq(tlv(6, OID[name]), tlv(tag, value.encode('utf-8')))


def extension(name, value, critical=False):
    return seq(tlv(6, OID[name]), b'\x01\x01\xff' if critical else b'', tlv(4, value))


def at(raw, path):
    node = DER(raw)
    for index in path:
        node = node.children()[index]
    return node


def mutate(name, baseline):
    fields = [node.raw for node in at(baseline, [0]).children()]
    rdns = [node.raw for node in DER(fields[5]).children()]
    extensions = [node.raw for node in at(fields[7], [0]).children()]

    def replace_extension(kind, replacement):
        index = next(i for i, raw in enumerate(extensions) if DER(raw).children()[0].content == OID[kind])
        extensions[index] = replacement

    def remove_extension(kind):
        extensions[:] = [raw for raw in extensions if DER(raw).children()[0].content != OID[kind]]

    ou_index = next(i for i, raw in enumerate(rdns) if DER(raw).children()[0].children()[0].content == OID['ou'])
    if name == 'noTeam': rdns.pop(ou_index)
    if name == 'duplicateTeam': rdns.append(rdns[ou_index])
    for variant, value in {'lowerTeam': TEAM.lower(), 'unicodeTeam': 'ＴEAMID1234',
                           'whitespaceTeam': TEAM + ' ', 'nulTeam': TEAM + '\0'}.items():
        if name == variant: rdns[ou_index] = tlv(0x31, attribute('ou', value))
    if name == 'printableTeam': rdns[ou_index] = tlv(0x31, attribute('ou', TEAM, tag=19))
    if name == 'multiAttributeRDN':
        rdns[ou_index] = tlv(0x31, b''.join(sorted([attribute('ou', TEAM), attribute('cn', 'PUBLIC multi-RDN')])))
    fields[5] = seq(*rdns)
    if name == 'futureGeneralized': fields[4] = seq(tlv(0x17, b'491231235959Z'), tlv(0x18, b'20510101000000Z'))
    if name in ('noMarker', 'macOnly'):
        remove_extension('iphone')
    if name in ('macOnly', 'unified'): extensions.append(extension('mac', b'\x05\x00'))
    if name == 'otherApplePurpose': extensions.append(extension('distribution', b'\x05\x00'))
    if name == 'noBasicConstraints': remove_extension('basic')
    if name == 'ca': replace_extension('basic', extension('basic', seq(b'\x01\x01\xff'), critical=True))
    if name == 'noKU': remove_extension('ku')
    if name == 'noEKU': remove_extension('eku')
    if name == 'extraKU': replace_extension('ku', extension('ku', b'\x03\x02\x05\xa0', critical=True))
    if name == 'nonDigitalKU': replace_extension('ku', extension('ku', b'\x03\x02\x05\x20', critical=True))
    if name == 'serverEKU': replace_extension('eku', extension('eku', seq(tlv(6, OID['server']))))
    if name == 'multipleEKU': replace_extension('eku', extension('eku', seq(tlv(6, OID['code']), tlv(6, OID['server']))))
    if name in ('unknownCritical', 'unknownNoncritical'):
        extensions.append(extension('unknown', b'\x05\x00', critical=name == 'unknownCritical'))
    if name == 'invalidMarkerValue': replace_extension('iphone', extension('iphone', b'\x30\x00', critical=True))
    if name == 'duplicateExtension': extensions.append(extensions[0])
    if name == 'explicitFalse':
        replace_extension('eku', seq(tlv(6, OID['eku']), b'\x01\x01\x00', tlv(4, seq(tlv(6, OID['code'])))))
    if name == 'noncanonicalTrue':
        replace_extension('ku', seq(tlv(6, OID['ku']), b'\x01\x01\x01', tlv(4, b'\x03\x02\x07\x80')))
    if name == 'nonminimalOID':
        extensions.append(seq(tlv(6, OID['unknown'] + b'\x80\x01'), tlv(4, b'\x05\x00')))
    fields[7] = tlv(0xa3, seq(*extensions))
    return seq(*fields)


def generate():
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'PUBLIC non-Apple developer-purpose fixture'),
                      x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, TEAM)])
    baseline = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(400).not_valid_before(datetime(2024, 1, 1, tzinfo=timezone.utc))
                .not_valid_after(datetime(2034, 1, 1, tzinfo=timezone.utc))
                .add_extension(x509.KeyUsage(True, False, False, False, False, False, False, False, False), critical=True)
                .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.CODE_SIGNING]), critical=False)
                .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
                .add_extension(x509.UnrecognizedExtension(x509.ObjectIdentifier('1.2.840.113635.100.6.1.2'), b'\x05\x00'), critical=True)
                .sign(key, hashes.SHA256()).public_bytes(serialization.Encoding.DER))
    algorithm = at(baseline, [1]).raw
    blobs = {}
    for name in (*CONTROLS, *NEGATIVES):
        tbs = mutate(name, baseline)
        signature = key.sign(tbs, padding.PKCS1v15(), hashes.SHA256())
        blobs[name] = seq(tbs, algorithm, tlv(3, b'\0' + signature))
    return blobs


def check_blob(name, raw, key, baseline):
    certificate = DER(raw).children()
    assert len(certificate) == 3 and certificate[2].tag == 3 and certificate[2].content[0] == 0
    key.verify(certificate[2].content[1:], certificate[0].raw, padding.PKCS1v15(), hashes.SHA256())
    assert certificate[0].raw == mutate(name, baseline)
    fields = certificate[0].children()
    assert fields[0].raw == b'\xa0\x03\x02\x01\x02' and fields[1].raw == integer(400)
    assert fields[2].raw == certificate[1].raw
    extensions = at(fields[7].raw, [0]).children()
    values = {}
    for ext in extensions:
        parts = ext.children()
        values.setdefault(parts[0].content, []).append(parts)
    if name in CONTROLS:
        cert = x509.load_der_x509_certificate(raw)
        assert cert.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)[0].value == TEAM
        assert list(cert.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value) == [ExtendedKeyUsageOID.CODE_SIGNING]
        assert cert.extensions.get_extension_for_class(x509.KeyUsage).critical
        assert cert.extensions.get_extension_for_class(x509.KeyUsage).value.digital_signature
        assert values[OID['iphone']][0][-1].content == b'\x05\x00'
        assert (OID['mac'] in values) == (name == 'unified')
        before = datetime(2049, 12, 31, 23, 59, 59, tzinfo=timezone.utc) if name == 'futureGeneralized' else datetime(2024, 1, 1, tzinfo=timezone.utc)
        after = datetime(2051, 1, 1, tzinfo=timezone.utc) if name == 'futureGeneralized' else datetime(2034, 1, 1, tzinfo=timezone.utc)
        assert cert.not_valid_before_utc == before and cert.not_valid_after_utc == after
    if name in ('noMarker', 'macOnly'): assert OID['iphone'] not in values
    if name == 'otherApplePurpose': assert OID['distribution'] in values
    if name == 'noKU': assert OID['ku'] not in values
    if name == 'noEKU': assert OID['eku'] not in values
    if name == 'duplicateExtension': assert len(values[OID['ku']]) == 2
    if name == 'explicitFalse': assert values[OID['eku']][0][1].raw == b'\x01\x01\x00'
    if name == 'noncanonicalTrue': assert values[OID['ku']][0][1].raw == b'\x01\x01\x01'
    if name == 'nonminimalOID': assert OID['unknown'] + b'\x80\x01' in values
    if name == 'ca': assert values[OID['basic']][0][-1].content == seq(b'\x01\x01\xff')
    if name in ('extraKU', 'nonDigitalKU'): assert values[OID['ku']][0][-1].content != b'\x03\x02\x07\x80'
    if name == 'serverEKU': assert values[OID['eku']][0][-1].content == seq(tlv(6, OID['server']))
    if name == 'multipleEKU': assert len(DER(values[OID['eku']][0][-1].content).children()) == 2
    if name == 'unknownCritical': assert values[OID['unknown']][0][1].raw == b'\x01\x01\xff'
    if name == 'invalidMarkerValue': assert values[OID['iphone']][0][-1].content == b'\x30\x00'
    if name in ('noTeam', 'duplicateTeam', 'lowerTeam', 'unicodeTeam', 'whitespaceTeam', 'nulTeam'):
        teams = [p.children()[1].content for rdn in fields[5].children() for p in rdn.children() if p.children()[0].content == OID['ou']]
        assert (len(teams) == 0 if name == 'noTeam' else len(teams) == 2 if name == 'duplicateTeam' else teams != [TEAM.encode('ascii')])


def check():
    text = OUTPUT.read_text(encoding='utf-8')
    encoded_section = text.split('static let sha256:')[0]
    rows = re.findall(r'^        "([A-Za-z0-9]+)": "([A-Za-z0-9+/=]+)",$', encoded_section, re.M)
    sha_rows = re.findall(r'^        "([A-Za-z0-9]+)": "([a-f0-9]{64})",$', text, re.M)
    blobs = {name: base64.b64decode(value, validate=True) for name, value in rows}
    assert len(rows) == len(blobs) == len(CONTROLS) + len(NEGATIVES) and set(blobs) == set(CONTROLS) | set(NEGATIVES)
    assert len(sha_rows) == len(blobs) and dict(sha_rows) == {n: hashlib.sha256(v).hexdigest() for n, v in blobs.items()}
    baseline = blobs['iphone']
    key = x509.load_der_x509_certificate(baseline).public_key()
    assert isinstance(key, rsa.RSAPublicKey) and key.key_size == 2048
    for name, raw in blobs.items(): check_blob(name, raw, key, baseline)
    print('Developer-certificate Python oracles: {} controls, {} signed negative cases, {} hash-pinned blobs; NOT native/Apple trust.'.format(
        len(CONTROLS), len(NEGATIVES), len(blobs)))


def write(blobs):
    lines = ['// Generated by Tests/Fixtures/generate_developer_certificates.py.',
             '// PUBLIC synthetic non-Apple certificates; no retained private keys or trust assertion.',
             'enum GGSigningSyntheticDeveloperCertificates {', '    static let base64: [String: String] = [']
    lines += ['        "{}": "{}",'.format(n, base64.b64encode(v).decode('ascii')) for n, v in sorted(blobs.items())]
    lines += ['    ]', '    static let sha256: [String: String] = [']
    lines += ['        "{}": "{}",'.format(n, hashlib.sha256(v).hexdigest()) for n, v in sorted(blobs.items())]
    lines += ['    ]', '}', '']
    OUTPUT.write_text('\n'.join(lines), encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    if not args.check: write(generate())
    check()
