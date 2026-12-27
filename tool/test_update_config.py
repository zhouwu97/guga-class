import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest

from update_config import read_update_config, validate_update_config

ROOT = Path(__file__).resolve().parents[1]
PUBLIC = json.loads((ROOT / 'test/fixtures/adapter-signature.json').read_text())['publicKey']


class UpdateConfigTests(unittest.TestCase):
    def test_missing_or_malformed_key_rejected(self):
        for config in ({}, {'GUGA_ADAPTER_PUBLIC_KEY': ''}, {'GUGA_ADAPTER_PUBLIC_KEY': '!'},
                       {'GUGA_ADAPTER_PUBLIC_KEY': base64.b64encode(b'x' * 31).decode()},
                       {'GUGA_ADAPTER_PUBLIC_KEY': PUBLIC, 'GUGA_ADAPTER_KEY_ID': ''}):
            with self.assertRaises(ValueError):
                validate_update_config(config)
        with self.assertRaises(ValueError):
            read_update_config(None)
        self.assertEqual(validate_update_config({'GUGA_ADAPTER_PUBLIC_KEY': PUBLIC})['GUGA_ADAPTER_PUBLIC_KEY'], PUBLIC)

    def test_build_and_audit_fail_before_artifacts_when_config_missing(self):
        for command in (['tool/build_editions.py'], ['tool/audit_apk.py', '--full']):
            result = subprocess.run([sys.executable, *command], cwd=ROOT, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b'--update-config', result.stdout + result.stderr)

    def test_automation_key_is_optional_and_separate(self):
        config = {'GUGA_ADAPTER_PUBLIC_KEY': PUBLIC}
        for key in ('!', PUBLIC, None):
            with self.assertRaises(ValueError):
                validate_update_config(dict(config, GUGA_ADAPTER_CI_PUBLIC_KEY=key))
        with self.assertRaises(ValueError):
            validate_update_config(dict(config, GUGA_ADAPTER_KEY_ID='adapter-ci-1'))
        validate_update_config(dict(config, GUGA_ADAPTER_CI_PUBLIC_KEY=base64.b64encode(b'y' * 32).decode()))

    def test_xcode_release_gate(self):
        for configuration, edition, key, success in (
            ('Debug', 'full', '', True), ('Release', 'store', '', True),
            ('Release', 'full', '', False), ('Release', 'full', PUBLIC, True),
        ):
            env = dict(os.environ, CONFIGURATION=configuration,
                       DART_DEFINES=','.join(base64.b64encode(s.encode()).decode() for s in
                           (f'GUGA_EDITION={edition}', f'GUGA_ADAPTER_PUBLIC_KEY={key}')))
            result = subprocess.run([sys.executable, 'tool/validate_release_config.py'], cwd=ROOT,
                                    env=env, capture_output=True)
            self.assertEqual(result.returncode == 0, success)


if __name__ == '__main__':
    unittest.main()
