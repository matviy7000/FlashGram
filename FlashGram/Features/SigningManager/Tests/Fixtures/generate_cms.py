#!/usr/bin/env python3
"""Independent synthetic detached CMS fixtures; no Apple keys or signer library.

Generation creates ephemeral non-Apple keys, retaining only certificates, signed
CMS and non-installable Mach-O/code-directory bytes. --check uses fresh DER/X509
decodes + cryptography signature/hash oracles without regenerating randomness.
Passing this Python check is NOT execution of Swift, Apple trust or full signing.
"""

import argparse
import base64
from datetime import datetime, timezone
import hashlib
from pathlib import Path
import plistlib
import re
import struct

from cryptography import x509
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.x509.oid import NameOID


OUTPUT = Path(__file__).resolve().parents[1] / 'GGSigningSyntheticCMS.swift'
OIDS = {
    'signedData': '1.2.840.113549.1.7.2', 'data': '1.2.840.113549.1.7.1',
    'sha1': '1.3.14.3.2.26', 'sha256': '2.16.840.1.101.3.4.2.1', 'sha384': '2.16.840.1.101.3.4.2.2',
    'rsa': '1.2.840.113549.1.1.1', 'rsaSHA256': '1.2.840.113549.1.1.11', 'ec': '1.2.840.10045.4.3.2',
    'contentType': '1.2.840.113549.1.9.3', 'messageDigest': '1.2.840.113549.1.9.4',
    'signingTime': '1.2.840.113549.1.9.5', 'v1': '1.2.840.113635.100.9.1', 'v2': '1.2.840.113635.100.9.2',
    'unknown': '1.2.840.113549.1.9.15',
}
CONTROLS = {
    'rsa': [2], 'rsaSHA256': [2], 'ec256': [2], 'ec384': [2], 'ec521': [2],
    'sha1Primary': [1], 'truncatedPrimary': [3], 'rsaAgility': [1, 2, 4],
    'reversedSlots': [4, 2, 1], 'v2Only': [1, 2, 4], 'primaryV1': [2],
    'primaryV2': [2], 'withDecoy': [2], 'rsaSecond': [2], 'ecSecond': [2],
}
NEGATIVES = {
    'missingV2': [1, 2, 4], 'wrongV1': [1, 2, 4], 'wrongV2': [1, 2, 4],
    'shortV2': [1, 2, 4], 'duplicateV2': [1, 2, 4], 'extraV2': [2],
    'duplicateAttribute': [2], 'unknownAttribute': [2], 'noDigest': [2], 'noContentType': [2],
    'wrongContentType': [2], 'encapsulated': [2], 'unsignedAttribute': [2],
    'twoSigners': [2], 'missingSigner': [2], 'ambiguousSigner': [2],
    'wrongSignerKey': [2], 'implicitSignatureInput': [2], 'weakRSA': [2],
    'truncatedAndFull': [2, 3], 'v1Reversed': [1, 2, 4],
}


def tlv(tag, content):
    length = len(content)
    if length < 128:
        size = bytes([length])
    else:
        raw = length.to_bytes((length.bit_length() + 7) // 8, 'big')
        size = bytes([0x80 | len(raw)]) + raw
    return bytes([tag]) + size + content


def seq(*items):
    return tlv(0x30, b''.join(items))


def bag(*items, tag=0x31):
    return tlv(tag, b''.join(sorted(items)))


def integer(number):
    raw = number.to_bytes(max(1, (number.bit_length() + 7) // 8), 'big')
    return tlv(2, b'\0' + raw if raw[0] & 0x80 else raw)


def oid(name):
    numbers = [int(n) for n in OIDS[name].split('.')]
    encoded = bytearray([40 * numbers[0] + numbers[1]])
    for number in numbers[2:]:
        chunks = [number & 0x7f]
        number >>= 7
        while number:
            chunks.insert(0, 0x80 | (number & 0x7f))
            number >>= 7
        encoded.extend(chunks)
    return tlv(6, bytes(encoded))


def algorithm(name, null=True):
    return seq(oid(name), b'\x05\x00' if null else b'')


def attribute(name, *values):
    return seq(oid(name), bag(*values))


def code(subtype=0):
    # Fixed 8192-byte signature allocation keeps LC_CODE_SIGNATURE inside the
    # signed code independent of CMS length. No executable segment/entry point.
    raw = bytearray((n * 17 + n // 251) & 255 for n in range(4096))
    raw[:48] = struct.pack('<8I4I', 0xfeedfacf, 0x0100000c, subtype, 2, 1, 16, 0, 0,
                           0x1d, 16, 4096, 8192)
    return bytes(raw)


def directory(raw, hash_type):
    size = {1: 20, 2: 32, 3: 20, 4: 48}[hash_type]
    identifier = b'fixture.test\0'
    offset = 44 + len(identifier)
    digest = hashlib.new({1: 'sha1', 2: 'sha256', 3: 'sha256', 4: 'sha384'}[hash_type], raw).digest()
    return (struct.pack('>9I4BI', 0xfade0c02, offset + size, 0x20001, 0, offset, 44, 0, 1,
                        len(raw), size, hash_type, 0, 12, 0) + identifier + digest[:size])


def full_digest(raw):
    return hashlib.new({1: 'sha1', 2: 'sha256', 3: 'sha256', 4: 'sha384'}[raw[37]], raw).digest()


def certificate(key, serial):
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'PUBLIC synthetic non-Apple CMS test')])
    return (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(serial).not_valid_before(datetime(2024, 1, 1, tzinfo=timezone.utc))
            .not_valid_after(datetime(2034, 1, 1, tzinfo=timezone.utc)).sign(key, hashes.SHA256()))


def make_cms(key, cert, directories, *, variant='', candidates=None, signature_oid=None):
    attrs = [attribute('contentType', oid('data')), attribute('messageDigest', tlv(4, hashlib.sha256(directories[0]).digest())),
             attribute('signingTime', tlv(0x17, b'260101000000Z'))]
    need_v1 = variant in ('agility', 'wrongV1', 'wrongV2', 'shortV2', 'duplicateV2', 'missingV2', 'v1Reversed', 'primaryV1')
    need_v2 = variant in ('agility', 'v2Only', 'wrongV1', 'wrongV2', 'shortV2', 'duplicateV2', 'extraV2', 'v1Reversed', 'primaryV2')
    if need_v1:
        ordered = sorted(directories, key=lambda d: d[37])
        values = [full_digest(d)[:20] for d in ordered]
        if variant == 'wrongV1':
            values[-1] = bytes([values[-1][0] ^ 1]) + values[-1][1:]
        if variant == 'v1Reversed':
            values.reverse()
        attrs.append(attribute('v1', tlv(4, plistlib.dumps({'cdhashes': values}, fmt=plistlib.FMT_XML))))
    if need_v2:
        values = [seq(oid({1: 'sha1', 2: 'sha256', 3: 'sha256', 4: 'sha384'}[d[37]]), tlv(4, full_digest(d))) for d in directories]
        if variant == 'wrongV2':
            values[-1] = values[-1][:-1] + bytes([values[-1][-1] ^ 1])
        if variant == 'shortV2':
            values.pop()
        if variant == 'duplicateV2':
            d = directories[0]
            digest = full_digest(d)
            values.append(seq(oid('sha1'), tlv(4, bytes([digest[0] ^ 1]) + digest[1:])))
        if variant == 'extraV2':
            values.append(seq(oid('sha384'), tlv(4, b'\x55' * 48)))
        attrs.append(attribute('v2', *values))
    if variant == 'noDigest':
        attrs.remove(attribute('messageDigest', tlv(4, hashlib.sha256(directories[0]).digest())))
    if variant == 'noContentType':
        attrs.remove(attribute('contentType', oid('data')))
    if variant == 'wrongContentType':
        attrs.remove(attribute('contentType', oid('data')))
        attrs.append(attribute('contentType', oid('signedData')))
    if variant == 'unknownAttribute':
        attrs.append(attribute('unknown', seq()))
    if variant == 'duplicateAttribute':
        attrs.append(attribute('messageDigest', tlv(4, b'\x55' * 32)))
    signed = bag(*attrs)
    implicit = bytes([0xa0]) + signed[1:]
    signature_input = implicit if variant == 'implicitSignatureInput' else signed
    if isinstance(key, rsa.RSAPrivateKey):
        signature = key.sign(signature_input, padding.PKCS1v15(), hashes.SHA256())
        signature_algorithm = algorithm(signature_oid or 'rsa')
    else:
        signature = key.sign(signature_input, ec.ECDSA(hashes.SHA256()))
        signature_algorithm = algorithm('ec', null=False)
    signer = seq(integer(1), seq(cert.issuer.public_bytes(), integer(cert.serial_number)), algorithm('sha256'), implicit,
                 signature_algorithm, tlv(4, signature))
    if variant == 'unsignedAttribute':
        signer = seq(integer(1), seq(cert.issuer.public_bytes(), integer(cert.serial_number)), algorithm('sha256'), implicit,
                     signature_algorithm, tlv(4, signature), bag(attribute('unknown', seq()), tag=0xa1))
    signer_set = [signer]
    if variant == 'twoSigners':
        other = seq(integer(1), seq(cert.issuer.public_bytes(), integer(cert.serial_number + 1)), algorithm('sha256'), implicit,
                    signature_algorithm, tlv(4, signature))
        signer_set.append(other)
    candidate_bytes = [(c.public_bytes(serialization.Encoding.DER)) for c in (candidates or [cert])]
    content = seq(oid('data'), tlv(0xa0, tlv(4, directories[0]))) if variant == 'encapsulated' else seq(oid('data'))
    return seq(oid('signedData'), tlv(0xa0, seq(integer(1), bag(algorithm('sha256')), content,
                                            bag(*candidate_bytes, tag=0xa0), bag(*signer_set))))


def generate():
    keys = {'rsa': rsa.generate_private_key(public_exponent=65537, key_size=2048),
            'weakRSA': rsa.generate_private_key(public_exponent=65537, key_size=1024)}
    keys.update({name: ec.generate_private_key(curve) for name, curve in
                 [('ec256', ec.SECP256R1()), ('ec384', ec.SECP384R1()), ('ec521', ec.SECP521R1())]})
    certs = {name: certificate(key, 100 + i) for i, (name, key) in enumerate(keys.items())}
    decoy = certificate(keys['ec256'], 800)
    collision = certificate(rsa.generate_private_key(public_exponent=65537, key_size=2048), certs['rsa'].serial_number)
    blobs = {'code': code(), 'codeSecond': code(2)}
    blobs.update({'directory' + str(t): directory(blobs['code'], t) for t in range(1, 5)})
    blobs['directorySecond2'] = directory(blobs['codeSecond'], 2)
    for name, layout in {**CONTROLS, **NEGATIVES}.items():
        owner = name if name in keys else ('ec256' if name == 'ecSecond' else 'rsa')
        dirs = [blobs['directory' + str(t)] for t in layout]
        if name in ('rsaSecond', 'ecSecond'):
            dirs = [blobs['directorySecond2']]
        variant = 'agility' if name in ('rsaAgility', 'reversedSlots', 'truncatedAndFull') else name
        candidates = None
        if name == 'withDecoy': candidates = [decoy, certs[owner]]
        if name == 'missingSigner': candidates = [decoy]
        if name == 'ambiguousSigner': candidates = [collision, certs[owner]]
        if name == 'wrongSignerKey': candidates = [collision]
        blobs[name] = make_cms(keys[owner], certs[owner], dirs, variant=variant, candidates=candidates,
                               signature_oid='rsaSHA256' if name == 'rsaSHA256' else None)
    return blobs


class DER:
    """Fresh independent reader for fixture oracles, never imports Swift/signer."""
    def __init__(self, raw):
        assert len(raw) >= 2
        self.raw = raw
        self.tag = raw[0]
        size, start = raw[1], 2
        if size & 0x80:
            count = size & 0x7f
            assert 1 <= count <= 4 and len(raw) >= 2 + count and raw[2] != 0
            size = int.from_bytes(raw[2:2 + count], 'big')
            start += count
            assert size >= 128
        assert start + size == len(raw)
        self.content = raw[start:]

    def children(self, sorted_set=False):
        children, cursor = [], 0
        while cursor < len(self.content):
            raw = self.content[cursor:]
            count = (raw[1] & 0x7f) if raw[1] & 0x80 else 0
            start = 2 + count
            size = int.from_bytes(raw[2:start], 'big') if count else raw[1]
            child = DER(raw[:start + size])
            children.append(child)
            cursor += len(child.raw)
        if sorted_set:
            assert all(a.raw < b.raw for a, b in zip(children, children[1:]))
        return children


def decode_cms(raw):
    outer = DER(raw).children()
    assert outer[0].raw == oid('signedData') and outer[1].tag == 0xa0
    signed = outer[1].children()[0].children()
    certificates = [x509.load_der_x509_certificate(c.raw) for c in signed[3].children(sorted_set=True)]
    signer_nodes = signed[4].children(sorted_set=True)
    signer = signer_nodes[0].children()
    identity = signer[1].children()
    serial = int.from_bytes(identity[1].content, 'big')
    matches = [c for c in certificates if c.serial_number == serial and c.issuer.public_bytes() == identity[0].raw]
    attrs = {}
    duplicates = False
    for node in signer[3].children(sorted_set=True):
        fields = node.children()
        duplicates |= fields[0].raw in attrs
        attrs[fields[0].raw] = fields[1].children(sorted_set=True)
    return signed, signer_nodes, signer, matches, attrs, duplicates


def check_blob(name, raw, blobs):
    layout = {**CONTROLS, **NEGATIVES}[name]
    dirs = [blobs['directory' + str(t)] for t in layout]
    if name in ('rsaSecond', 'ecSecond'): dirs = [blobs['directorySecond2']]
    signed, signer_nodes, signer, matches, attrs, duplicates = decode_cms(raw)
    assert duplicates == (name == 'duplicateAttribute')
    assert len(signer_nodes) == (2 if name == 'twoSigners' else 1)
    assert len(signer) == (7 if name == 'unsignedAttribute' else 6)
    assert len(matches) == (0 if name == 'missingSigner' else (2 if name == 'ambiguousSigner' else 1))
    if len(matches) == 1:
        key = matches[0].public_key()
        signature_input = bytes([0x31]) + signer[3].raw[1:]
        try:
            if isinstance(key, rsa.RSAPublicKey):
                key.verify(signer[5].content, signature_input, padding.PKCS1v15(), hashes.SHA256())
            else:
                key.verify(signer[5].content, signature_input, ec.ECDSA(hashes.SHA256()))
            valid_signature = True
        except InvalidSignature:
            valid_signature = False
        assert valid_signature == (name not in ('wrongSignerKey', 'implicitSignatureInput'))
    assert (oid('messageDigest') in attrs) == (name != 'noDigest')
    assert (oid('contentType') in attrs) == (name != 'noContentType')
    if oid('messageDigest') in attrs and not duplicates:
        assert attrs[oid('messageDigest')][0].content == hashlib.sha256(dirs[0]).digest()
    if oid('contentType') in attrs:
        assert attrs[oid('contentType')][0].raw == oid('signedData' if name == 'wrongContentType' else 'data')
    assert len(signed[2].children()) == (2 if name == 'encapsulated' else 1)
    if name in CONTROLS:
        if oid('v1') in attrs:
            cdhashes = plistlib.loads(attrs[oid('v1')][0].content)['cdhashes']
            assert cdhashes == [full_digest(d)[:20] for d in sorted(dirs, key=lambda d: d[37])]
        if oid('v2') in attrs:
            expected = sorted(seq(oid({1: 'sha1', 2: 'sha256', 3: 'sha256', 4: 'sha384'}[d[37]]), tlv(4, full_digest(d))) for d in dirs)
            assert [v.raw for v in attrs[oid('v2')]] == expected
    # Signed negative cases must really encode their claimed defect, rather than
    # becoming generic invalid signatures or unintended malformed test data.
    if name == 'missingV2': assert oid('v2') not in attrs and oid('v1') in attrs
    if name in ('wrongV1', 'v1Reversed'):
        assert plistlib.loads(attrs[oid('v1')][0].content)['cdhashes'] != [full_digest(d)[:20] for d in sorted(dirs, key=lambda d: d[37])]
    if name == 'wrongV2':
        assert any(v.children()[1].content not in [full_digest(d) for d in dirs] for v in attrs[oid('v2')])
    if name in ('shortV2', 'extraV2'): assert len(attrs[oid('v2')]) != len(dirs)
    if name in ('duplicateV2', 'truncatedAndFull'):
        types = [v.children()[0].raw for v in attrs[oid('v2')]]
        assert len(set(types)) != len(types)
    if name == 'unknownAttribute': assert oid('unknown') in attrs
    if name == 'weakRSA': assert matches[0].public_key().key_size == 1024


def check():
    text = OUTPUT.read_text(encoding='utf-8')
    sha_rows = re.findall(r'^        "([A-Za-z0-9]+)": "([a-f0-9]{64})",$', text, re.M)
    # Base64 regex can also match hexadecimal; separate the two generated maps.
    encoded_section = text.split('static let sha256:')[0]
    rows = re.findall(r'^        "([A-Za-z0-9]+)": "([A-Za-z0-9+/=]+)",$', encoded_section, re.M)
    blobs = {name: base64.b64decode(value, validate=True) for name, value in rows}
    expected = set(CONTROLS) | set(NEGATIVES) | {'code', 'codeSecond', 'directorySecond2'} | {'directory' + str(t) for t in range(1, 5)}
    assert len(rows) == len(blobs) == len(expected) and set(blobs) == expected
    assert len(sha_rows) == len(blobs) and dict(sha_rows) == {n: hashlib.sha256(v).hexdigest() for n, v in blobs.items()}
    assert blobs['code'] == code() and blobs['codeSecond'] == code(2)
    for t in range(1, 5): assert blobs['directory' + str(t)] == directory(code(), t)
    assert blobs['directorySecond2'] == directory(code(2), 2)
    for name in {**CONTROLS, **NEGATIVES}: check_blob(name, blobs[name], blobs)
    print('Synthetic CMS Python oracles: {} controls, {} signed negative cases, {} hash-pinned blobs; NOT native/Apple trust.'.format(
        len(CONTROLS), len(NEGATIVES), len(blobs)))


def write(blobs):
    lines = ['// Generated by Tests/Fixtures/generate_cms.py. PUBLIC synthetic non-Apple data.',
             '// No private keys, Apple credentials, installable app or trust assertion.', 'enum GGSigningSyntheticCMS {',
             '    static let base64: [String: String] = [']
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
