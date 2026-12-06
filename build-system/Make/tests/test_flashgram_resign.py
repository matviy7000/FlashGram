from datetime import datetime
import importlib.util
from pathlib import Path
import stat
import sys
import tempfile
import unittest
import zipfile


SPEC = importlib.util.spec_from_file_location('FlashGramResign', Path(__file__).parents[2] / 'FlashGramResign.py')
RESIGN = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = RESIGN
SPEC.loader.exec_module(RESIGN)


class FlashGramResignTests(unittest.TestCase):
    def profile(self, identifier, *, identity='A', team='TEAM', day=1, **permissions):
        return RESIGN.Profile(Path(identifier), team, team, datetime(2030, 9, day), {
            'application-identifier': f'{team}.{identifier}',
            'com.apple.developer.team-identifier': team,
            'keychain-access-groups': [f'{team}.*'],
            **permissions,
        }, {identity})

    def test_selects_compatible_identity_and_exact_profile_per_bundle(self):
        requests = [(Path('App.app'), 'com.example', {}),
                    (Path('App.app/PlugIns/Widget.appex'), 'com.example.widget', {'aps-environment': 'development'})]
        wildcard = self.profile('*', day=20)
        parent = self.profile('com.example', day=5)
        wrong_identity = self.profile('com.example.widget', identity='B', **{'aps-environment': 'development'})
        extension = self.profile('com.example.widget', day=10, **{'aps-environment': 'development'})
        identity, plan = RESIGN.choose_plan(requests, [wrong_identity, wildcard, parent, extension], {'A', 'B'})
        self.assertEqual(identity, 'A')
        self.assertEqual([profile for _, profile, _ in plan], [parent, extension])

    def test_cannot_mix_teams_or_silently_drop_capability(self):
        requests = [(Path('App.app'), 'com.example', {}),
                    (Path('Widget.appex'), 'com.example.widget', {'aps-environment': 'development'})]
        other_team = self.profile('com.example.widget', team='OTHER', **{'aps-environment': 'development'})
        with self.assertRaises(RESIGN.ReSignError):
            RESIGN.choose_plan(requests, [self.profile('*'), other_team], {'A'})

    def test_rewrites_root_default_keychain_group_and_keeps_other_grants(self):
        profile = self.profile('com.new.widget', **{'get-task-allow': False})
        actual = RESIGN.application_entitlements(profile, {
            'application-identifier': 'OLD.com.old.widget',
            'com.apple.developer.team-identifier': 'OLD',
            'keychain-access-groups': ['OLD.com.old.widget'],
            'get-task-allow': True,
        }, 'com.new.widget')
        self.assertEqual(actual['keychain-access-groups'], ['TEAM.com.new.widget'])
        self.assertIs(actual['get-task-allow'], False)
        self.assertIsNone(RESIGN.application_entitlements(profile, {'keychain-access-groups': ['OLD.shared']}, 'com.new.widget'))
        self.assertEqual(RESIGN.remap_identifier('com.old.widget', 'com.old', 'com.new'), 'com.new.widget')
        with self.assertRaises(RESIGN.ReSignError):
            RESIGN.remap_identifier('com.oldother.widget', 'com.old', 'com.new')

    def test_expiry_certificate_and_device_checks(self):
        properties = {
            'TeamIdentifier': ['TEAM'], 'ApplicationIdentifierPrefix': ['TEAM'],
            'ExpirationDate': datetime(2030, 9, 1), 'DeveloperCertificates': [b'fixture-cert'],
            'Entitlements': self.profile('com.example').entitlements,
            'Platform': ['iOS'], 'ProvisionedDevices': ['AABB'],
        }
        self.assertIsNotNone(RESIGN.profile_from_plist(Path('profile'), properties, 'aabb'))
        self.assertIsNone(RESIGN.profile_from_plist(Path('profile'), properties, 'another'))
        self.assertIsNone(RESIGN.profile_from_plist(Path('profile'), dict(properties, ExpirationDate=datetime(2000, 1, 1)), 'aabb'))

    def unpack(self, entries, assertion):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            ipa = root / 'app.ipa'
            with zipfile.ZipFile(ipa, 'x') as archive:
                for path, data in entries:
                    archive.writestr(path, data)
            assertion(ipa, root / 'output')

    def test_extracts_one_real_app(self):
        def verify(ipa, output):
            app = RESIGN.unpack(ipa, output)
            self.assertEqual(app.name, 'App.app')
            self.assertEqual((app / 'asset').read_bytes(), b'contents')
        self.unpack([('Payload/App.app/asset', b'contents')], verify)

    def test_rejects_traversal_symlink_and_case_conflict(self):
        symlink = zipfile.ZipInfo('Payload/App.app/link')
        symlink.create_system = 3
        symlink.external_attr = (stat.S_IFLNK | 0o777) << 16
        for entries in [[('Payload/App.app/../../outside', b'x')], [(symlink, b'/')],
                        [('Payload/App.app/Asset', b'x'), ('Payload/app.app/Other', b'y')]]:
            with self.subTest(entries=entries):
                def verify(ipa, output):
                    with self.assertRaises(RESIGN.ReSignError):
                        RESIGN.unpack(ipa, output)
                    self.assertFalse((output.parent / 'outside').exists())
                self.unpack(entries, verify)


if __name__ == '__main__':
    unittest.main()
