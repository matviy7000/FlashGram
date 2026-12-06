#!/usr/bin/env python3
"""Re-sign an unencrypted iOS development IPA using local Apple provisioning materials."""

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
from pathlib import Path
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unicodedata
import zipfile


MAX_BYTES = 8 * 1024 ** 3
MAX_PLIST = 4 * 1024 ** 2
IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]{0,254}\Z")
MACHO = {bytes.fromhex(magic) for magic in (
    'feedface', 'cefaedfe', 'feedfacf', 'cffaedfe', 'cafebabe', 'bebafeca', 'cafebabf', 'bfbafeca'
)}


class ReSignError(Exception):
    pass


def command(*args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180, check=False)
    if result.returncode:
        detail = result.stderr.decode(errors='replace').strip()[-1500:]
        raise ReSignError(f'{Path(str(args[0])).name} failed ({result.returncode}): {detail}')
    return result.stdout


def unpack(source, destination):
    if source.stat().st_size > MAX_BYTES:
        raise ReSignError('The IPA is too large.')
    originals = {}
    entries = set()
    with zipfile.ZipFile(source) as archive:
        inventory = archive.infolist()
        expanded = sum(item.file_size for item in inventory)
        if len(inventory) > 60_000 or expanded > MAX_BYTES:
            raise ReSignError('The IPA exceeds the entry or unpacked size limit.')
        if expanded > shutil.disk_usage(destination.parent).free // 2:
            raise ReSignError('There is not enough free space to unpack and repack the IPA.')
        for item in inventory:
            raw = item.orig_filename.removesuffix('/')
            parts = raw.split('/')
            mode = (item.external_attr >> 16) & 0xFFFF
            file_type = stat.S_IFMT(mode)
            if (item.flag_bits & 1 or len(parts) > 32 or '\\' in raw or ':' in raw or
                    any(not part or part in {'.', '..'} or len(part.encode()) > 255 or
                        any(ord(char) < 32 or ord(char) == 127 for char in part) for part in parts) or
                    file_type not in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG)):
                raise ReSignError('The IPA contains an unsupported ZIP entry.')
            for index in range(1, len(parts) + 1):
                original = '/'.join(parts[:index])
                key = unicodedata.normalize('NFC', original).casefold()
                if originals.setdefault(key, original) != original:
                    raise ReSignError('The IPA contains conflicting paths.')
            if raw in entries:
                raise ReSignError('The IPA contains duplicate entries.')
            entries.add(raw)
            target = destination.joinpath(*parts)
            if item.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(item) as reader, target.open('xb') as writer:
                    shutil.copyfileobj(reader, writer, 1024 ** 2)
                target.chmod(0o755 if mode & 0o111 else 0o644)
    payload = destination / 'Payload'
    bundles = sorted(payload.glob('*.app'))
    if len(bundles) != 1 or not bundles[0].is_dir():
        raise ReSignError('The IPA must contain one main .app in Payload.')
    return bundles[0]


def read_plist(path):
    if path.stat().st_size > MAX_PLIST:
        raise ReSignError(f'The property list is too large: {path.name}')
    value = plistlib.loads(path.read_bytes())
    if not isinstance(value, dict):
        raise ReSignError(f'Invalid property list: {path.name}')
    return value


@dataclass
class Profile:
    source: Path
    team: str
    prefix: str
    expiry: datetime
    entitlements: dict
    identities: set


def profile_from_plist(source, data, device):
    entitlements = data.get('Entitlements')
    teams = data.get('TeamIdentifier')
    prefixes = data.get('ApplicationIdentifierPrefix')
    end = data.get('ExpirationDate')
    devices = data.get('ProvisionedDevices')
    identities = data.get('DeveloperCertificates')
    if (not isinstance(entitlements, dict) or not isinstance(teams, list) or len(teams) != 1 or
            not isinstance(prefixes, list) or not isinstance(end, datetime) or
            end <= datetime.now(timezone.utc).replace(tzinfo=None) or
            not isinstance(devices, list) or device.lower() not in {str(value).lower() for value in devices} or
            not isinstance(identities, list) or 'iOS' not in data.get('Platform', [])):
        return None
    application_id = entitlements.get('application-identifier')
    if not isinstance(application_id, str) or not isinstance(teams[0], str):
        return None
    prefix, _, suffix = application_id.partition('.')
    if prefix not in prefixes or not suffix or entitlements.get('com.apple.developer.team-identifier') != teams[0]:
        return None
    return Profile(source, teams[0], prefix, end, entitlements,
                   {hashlib.sha1(der).hexdigest().upper() for der in identities if isinstance(der, bytes)})


def load_profile(path, device, work, roots, index):
    if not path.is_file() or path.stat().st_size > MAX_PLIST:
        raise ReSignError(f'Invalid provisioning profile: {path.name}')
    # Pin the source bytes across validation, profile selection and embedding.
    source = work / f'profile-{index}.mobileprovision'
    shutil.copyfile(path, source)
    leaf = work / f'profile-signer-{index}.pem'
    content = command('/usr/bin/openssl', 'cms', '-verify', '-binary', '-inform', 'DER', '-in', source,
                      '-CAfile', roots, '-CApath', work / 'empty-ca-directory', '-purpose', 'any', '-signer', leaf)
    signer = command('/usr/bin/openssl', 'x509', '-in', leaf, '-noout', '-subject', '-nameopt', 'RFC2253')
    if leaf.read_bytes().count(b'-----BEGIN CERTIFICATE-----') != 1 or not re.search(
            br'(?:subject=\s*|,)CN=Apple iPhone OS Provisioning Profile Signing(?:,|\r?\n|$)', signer):
        raise ReSignError(f'Unrecognized Apple provisioning signer: {path.name}')
    properties = plistlib.loads(content)
    if not isinstance(properties, dict):
        raise ReSignError(f'Invalid provisioning property list: {path.name}')
    return profile_from_plist(source, properties, device)


def load_profiles(paths, device, work, allow_unusable):
    roots = work / 'apple-roots.pem'
    (work / 'empty-ca-directory').mkdir()
    roots.write_bytes(command('/usr/bin/security', 'find-certificate', '-a', '-p', '-c', 'Apple Root CA',
                              '/System/Library/Keychains/SystemRootCertificates.keychain'))
    profiles = []
    for index, path in enumerate(paths):
        try:
            profile = load_profile(path, device, work, roots, index)
        except (OSError, ValueError, ReSignError, plistlib.InvalidFileException, subprocess.SubprocessError):
            if not allow_unusable:
                raise
            continue
        if profile:
            profiles.append(profile)
    return profiles


def local_profiles():
    library = Path.home() / 'Library'
    folders = [library / 'Developer/Xcode/UserData/Provisioning Profiles',
               library / 'MobileDevice/Provisioning Profiles']
    return sorted({path for folder in folders for path in folder.glob('*.mobileprovision') if path.is_file()})


def permits(grant, value):
    if isinstance(value, list):
        return isinstance(grant, list) and all(any(permits(candidate, element) for candidate in grant) for element in value)
    if type(grant) is not type(value):
        return False
    if isinstance(value, str) and grant.endswith('*') and '*' not in grant[:-1]:
        return value.startswith(grant[:-1])
    return grant == value


def application_entitlements(profile, requested, identifier):
    allowed = profile.entitlements
    application_id = f'{profile.prefix}.{identifier}'
    if not permits(allowed['application-identifier'], application_id):
        return None
    selected = dict(requested)
    previous_id = requested.get('application-identifier')
    selected['application-identifier'] = application_id
    selected['com.apple.developer.team-identifier'] = profile.team
    if isinstance(selected.get('keychain-access-groups'), list):
        selected['keychain-access-groups'] = [application_id if group == previous_id else group
                                             for group in selected['keychain-access-groups']]
    if 'get-task-allow' in selected:
        selected['get-task-allow'] = allowed.get('get-task-allow', False)
    if any(not permits(allowed.get(key), value) for key, value in selected.items()):
        return None
    return selected


def choose_plan(requests, profiles, identities, preferred_team=None):
    if not requests:
        raise ReSignError('The IPA has no application targets to sign.')
    candidates = []
    for identity in sorted(identities):
        for team in sorted({profile.team for profile in profiles if identity in profile.identities}):
            selected = []
            for target, identifier, requested in requests:
                matches = []
                for profile in profiles:
                    if profile.team != team or identity not in profile.identities:
                        continue
                    entitlements = application_entitlements(profile, requested, identifier)
                    if entitlements is not None:
                        exact = not profile.entitlements['application-identifier'].endswith('*')
                        matches.append((exact, profile.expiry, profile, entitlements))
                if not matches:
                    break
                _, _, profile, entitlements = max(matches, key=lambda match: match[:2])
                selected.append((target, profile, entitlements))
            if len(selected) == len(requests):
                candidates.append((team == preferred_team, min(profile.expiry for _, profile, _ in selected), identity, selected))
    if not candidates:
        raise ReSignError('No single local identity and profile set covers the device, app, extensions and requested entitlements.')
    _, _, identity, selected = max(candidates, key=lambda candidate: candidate[:3])
    return identity, selected


def is_macho(path):
    with path.open('rb') as stream:
        return stream.read(4) in MACHO


def targets(app):
    bundles, executables = {}, set()
    for bundle in [app] + sorted(path for path in app.rglob('*') if path.is_dir() and path.suffix in {'.app', '.appex', '.framework'}):
        plist = bundle / 'Info.plist'
        if not plist.is_file():
            raise ReSignError(f'The code bundle has no Info.plist: {bundle.name}')
        info = read_plist(plist)
        name = info.get('CFBundleExecutable')
        if not isinstance(name, str) or name in {'', '.', '..'} or '/' in name:
            raise ReSignError(f'Invalid bundle executable name: {bundle.name}')
        executable = bundle / name
        if not executable.is_file() or not is_macho(executable):
            raise ReSignError(f'Invalid executable: {bundle.name}')
        executables.add(executable)
        bundles[bundle] = info
    loose_code = set()
    for path in app.rglob('*'):
        if path.is_file() and (path in executables or path.suffix == '.dylib' or path.stat().st_mode & 0o111) and is_macho(path):
            commands = command('/usr/bin/xcrun', 'otool', '-arch', 'all', '-l', path)
            if any(int(value, 0) != 0 for value in re.findall(rb'^\s*cryptid\s+(0x[0-9a-fA-F]+|[0-9]+)', commands, re.M)):
                raise ReSignError(f'An executable has an encrypted segment: {path.name}')
            path.chmod(0o755)
            if path not in executables:
                loose_code.add(path)
    return bundles, loose_code


def remap_identifier(identifier, original_id, replacement):
    if identifier == original_id or identifier.startswith(original_id + '.'):
        return replacement + identifier[len(original_id):]
    raise ReSignError(f'The nested identifier {identifier} is outside the root bundle namespace.')


def resign(source, destination, profile_paths, device, identity_option, replacement=None, allow_unusable_profiles=False):
    if source.resolve() == destination.resolve() or destination.exists():
        raise ReSignError('Choose a new output IPA so the original and existing copies stay intact.')
    with tempfile.TemporaryDirectory(prefix='.flashgram-sign-', dir=destination.parent) as temp:
        work = Path(temp)
        contents = work / 'contents'
        contents.mkdir()
        app = unpack(source, contents)
        profiles = load_profiles(profile_paths, device, work, allow_unusable_profiles)
        output = command('/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning')
        identities = {match.decode() for match in re.findall(rb'^\s*\d+\) ([0-9A-F]{40}) ', output, re.M)}
        if identity_option:
            identities &= {identity_option.upper()}
        bundles, loose_code = targets(app)
        original_id = bundles[app].get('CFBundleIdentifier')
        if not isinstance(original_id, str) or not IDENTIFIER.fullmatch(original_id):
            raise ReSignError('The main bundle identifier is invalid.')
        requests = []
        for bundle, info in bundles.items():
            if bundle.suffix == '.framework':
                continue
            identifier = info.get('CFBundleIdentifier')
            if not isinstance(identifier, str) or not IDENTIFIER.fullmatch(identifier):
                raise ReSignError(f'Invalid bundle identifier: {bundle.name}')
            proc = subprocess.run(['/usr/bin/codesign', '-d', '--entitlements', '-', '--xml', bundle], capture_output=True, timeout=45)
            if proc.returncode and b'code object is not signed at all' not in proc.stderr:
                raise ReSignError(f'Unable to read existing entitlements: {bundle.name}')
            requested = plistlib.loads(proc.stdout) if proc.stdout else {}
            if not isinstance(requested, dict):
                raise ReSignError(f'Invalid entitlements: {bundle.name}')
            if replacement:
                identifier = remap_identifier(identifier, original_id, replacement)
            requests.append((bundle, identifier, requested))

        preferred_team = requests[0][2].get('com.apple.developer.team-identifier')
        identity, plan = choose_plan(requests, profiles, identities, preferred_team)
        entitlements_by_bundle = {}
        for index, (bundle, profile, entitlements) in enumerate(plan):
            if replacement:
                info = bundles[bundle]
                info['CFBundleIdentifier'] = remap_identifier(info['CFBundleIdentifier'], original_id, replacement)
                for key in ('WKCompanionAppBundleIdentifier', 'WKAppBundleIdentifier', 'NSParentApplicationBundleIdentifier'):
                    reference = info.get(key)
                    if isinstance(reference, str):
                        info[key] = remap_identifier(reference, original_id, replacement)
                if 'BGTaskSchedulerPermittedIdentifiers' in info:
                    info['BGTaskSchedulerPermittedIdentifiers'] = [
                        remap_identifier(value, original_id, replacement) if value.startswith(original_id + '.') else value
                        for value in info['BGTaskSchedulerPermittedIdentifiers']
                    ]
                (bundle / 'Info.plist').write_bytes(plistlib.dumps(info))
            shutil.copyfile(profile.source, bundle / 'embedded.mobileprovision')
            path = work / f'entitlements-{index}.plist'
            path.write_bytes(plistlib.dumps(entitlements))
            entitlements_by_bundle[bundle] = path
        for target in sorted(set(bundles) | loose_code, key=lambda path: (-len(path.parts), str(path))):
            args = ['/usr/bin/codesign', '--force', '--sign', identity, '--timestamp=none', '--generate-entitlement-der']
            if target in entitlements_by_bundle:
                args += ['--entitlements', entitlements_by_bundle[target]]
            command(*args, target)
        command('/usr/bin/codesign', '--verify', '--deep', '--strict', '--all-architectures', app)
        archive = work / 'signed.ipa'
        with zipfile.ZipFile(archive, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=5) as zip_out:
            for path in sorted(contents.rglob('*')):
                zip_out.write(path, path.relative_to(contents))
        with zipfile.ZipFile(archive) as zip_out:
            if zip_out.testzip() is not None:
                raise ReSignError('The output IPA failed its archive check.')
        os.link(archive, destination)
        return min(profile.expiry for _, profile, _ in plan)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--profile', action='append', type=Path, help='Apple-issued .mobileprovision; defaults to local Xcode profiles')
    parser.add_argument('--device', required=True, help='UDID of the device in the profiles')
    parser.add_argument('--identity', help='Optional SHA-1 fingerprint of the local signing identity')
    parser.add_argument('--bundle-id', help='Optional registered replacement for the root bundle identifier')
    args = parser.parse_args(argv)
    if sys.platform != 'darwin':
        parser.exit(1, 'FlashGramResign requires macOS and Apple Command Line Tools.\n')
    if args.bundle_id and not IDENTIFIER.fullmatch(args.bundle_id):
        parser.error('--bundle-id must be a valid bundle identifier')
    profiles = args.profile if args.profile else local_profiles()
    if not profiles:
        parser.error('No local provisioning profiles found. Supply --profile.')
    if len(profiles) > 1024:
        parser.error('Too many local profiles. Narrow the set with --profile.')
    try:
        expiry = resign(args.source.absolute(), args.output.absolute(), profiles, args.device, args.identity,
                        args.bundle_id, allow_unusable_profiles=args.profile is None)
    except (OSError, ValueError, ReSignError, plistlib.InvalidFileException, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        parser.exit(1, f'Signing failed: {error}\n')
    print(f'{args.output} · profile expires {expiry.isoformat()} UTC')


if __name__ == '__main__':
    main()
