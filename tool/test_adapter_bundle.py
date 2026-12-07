"""Release tool regression checks, including a shared Ed25519 test vector."""
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
import build_adapter_bundle as bundle


class BundleTests(unittest.TestCase):
    def test_deterministic_build_sign_verify(self):
        with tempfile.TemporaryDirectory(prefix='guga-resource-test-') as directory:
            root = Path(directory)
            key = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
            private = root / 'test-key.pem'
            private.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
            public = base64.b64encode(key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
            tool = str(Path(bundle.__file__))
            for name in ('first', 'second'):
                out = root / name
                subprocess.run([sys.executable, tool, 'build', '--sequence', '1', '--index-sequence', '1',
                                '--date', '2026-12-06T00:00:00Z', '--notes', 'baseline', '--out', str(out)], check=True, capture_output=True)
            first = root / 'first'
            for file in first.iterdir():
                self.assertEqual(file.read_bytes(), (root / 'second' / file.name).read_bytes())
            subprocess.run([sys.executable, tool, 'sign', '--payload', str(first / 'index-payload.json'),
                            '--key', str(private), '--key-id', 'test', '--out', str(first / 'index.json')], check=True)
            subprocess.run([sys.executable, tool, 'verify', '--index', str(first / 'index.json'),
                            '--public-key', public, '--key-id', 'test', '--extract', str(root / 'extracted')], check=True, capture_output=True)
            raw = (first / 'index.json').read_bytes()
            self.assertEqual(bundle.verify_envelope(raw, public, 'test')['sequence'], 1)
            envelope = json.loads(raw)
            envelope['payload'] = base64.b64encode(b'{}').decode()
            with self.assertRaises(Exception):
                bundle.verify_envelope(bundle.encode(envelope), public, 'test')

    def test_duplicates_and_paths(self):
        with self.assertRaises(ValueError):
            bundle.decode(b'{"a":1,"a":2}')
        with self.assertRaises(ValueError):
            bundle.origin('https://user:password@school.invalid/')

    def test_shared_signature_vector(self):
        vector = json.loads((bundle.ROOT / 'test/fixtures/adapter-signature.json').read_bytes())
        self.assertEqual(bundle.verify_envelope(bundle.encode(vector['envelope']), vector['publicKey'], 'test')['sequence'], 1)
        payload = base64.b64decode(vector['envelope']['payload'])
        self.assertEqual(hashlib.sha256(payload).hexdigest(), vector['payloadSha256'])


if __name__ == '__main__':
    unittest.main()
