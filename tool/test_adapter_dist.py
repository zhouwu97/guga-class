"""Exercise the real distribution builder with a disposable signing key."""
import base64
from pathlib import Path
import shutil
import tempfile
import unittest

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import build_adapter_bundle as bundle
import prepare_adapter_dist as dist


class DistributionTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix='guga-dist-test-')
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.assets = root / 'assets'
        self.output = root / 'dist'
        self.key = root / 'key.pem'
        k = Ed25519PrivateKey.generate()
        self.key.write_bytes(k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                             serialization.NoEncryption()))
        self.public = base64.b64encode(k.public_key().public_bytes_raw()).decode()
        for folder in ('adapters', 'licenses'):
            shutil.copytree(bundle.ROOT / 'assets' / folder, self.assets / folder)
        self.catalog = self.assets / 'schools.json'
        shutil.copyfile(bundle.ROOT / 'assets/schools.json', self.catalog)

    def prepare(self, build=2022, public=None):
        return dist.prepare(dist=self.output, date='2026-12-27T10:00:00Z', key=self.key,
                            public_key=public or self.public, build=build, assets=self.assets)

    def test_first_publish_mirror_retry_and_new_school(self):
        self.assertTrue(self.prepare())
        index, data = dist.previous(self.output, self.public)
        self.assertEqual(index['sequence'], 1)
        self.assertIn('dgut/undergraduate', {row['id'] for row in data['catalog']})
        self.assertNotIn('bridge.js', data['scripts'])
        self.assertFalse(self.prepare())
        self.assertEqual(dist.previous(self.output, self.public)[0], index)

        rows = bundle.decode(self.catalog.read_bytes())
        origin = 'https://new.example.edu'
        rows.append(dict(rows[0], id='new/test', school='新增院校', url=origin,
                         origins=[origin], captureOrigins=[origin], script='new.js'))
        for field in ('targetUrl', 'prepareUrl', 'redirectUrl'):
            rows[-1].pop(field, None)
        self.catalog.write_bytes(bundle.encode(rows))
        script = self.assets / 'adapters/new.js'
        script.write_text('return 1;', encoding='utf-8')
        self.assertTrue(self.prepare())
        new, data = dist.previous(self.output, self.public)
        self.assertEqual(new['sequence'], 2)
        self.assertEqual(new['candidates'][0]['schools'], ['new/test'])
        self.assertEqual(data['scripts']['new.js'], 'return 1;')
        script.write_text('return 2;', encoding='utf-8')
        self.assertTrue(self.prepare(build=2023))
        updated, data = dist.previous(self.output, self.public)
        self.assertEqual(updated['candidates'][0]['schools'], ['new/test'])
        self.assertEqual(data['compatibility']['minBuild'], 2022)
        self.assertEqual(data['compatibility']['maxBuild'], 2023)
        self.catalog.write_bytes(bundle.encode(rows[:-1]))
        with self.assertRaisesRegex(ValueError, 'remove previously published'):
            self.prepare(build=2023)
        self.assertEqual(dist.previous(self.output, self.public)[0], updated)

    def test_native_changes_require_new_build_and_preserve_previous_candidate(self):
        self.prepare()
        bridge = self.assets / 'adapters/bridge.js'
        bridge.write_text('// new bridge', encoding='utf-8')
        with self.assertRaisesRegex(ValueError, 'new App build'):
            self.prepare()
        self.prepare(build=2023)
        index, data = dist.previous(self.output, self.public)
        self.assertEqual(data['compatibility']['minBuild'], 2023)
        self.assertEqual([c['compatibility']['maxBuild'] for c in index['candidates']], [2023, 2022])
        with self.assertRaisesRegex(ValueError, 'older App'):
            self.prepare()

    def test_wrong_key_corruption_and_new_http_do_not_replace_previous_index(self):
        wrong = base64.b64encode(Ed25519PrivateKey.generate().public_key().public_bytes_raw()).decode()
        with self.assertRaises(InvalidSignature):
            self.prepare(public=wrong)
        self.assertFalse((self.output / 'index.json').exists())
        self.prepare()
        index, _ = dist.previous(self.output, self.public)
        rows = bundle.decode(self.catalog.read_bytes())
        rows[0]['origins'].append('http://new.invalid')
        self.catalog.write_bytes(bundle.encode(rows))
        with self.assertRaisesRegex(ValueError, 'origin not allowed'):
            self.prepare()
        self.assertEqual(dist.previous(self.output, self.public)[0], index)
        (self.output / index['candidates'][0]['file']).write_bytes(b'corrupt')
        with self.assertRaisesRegex(ValueError, 'incomplete or corrupt'):
            self.prepare()


if __name__ == '__main__':
    unittest.main()
