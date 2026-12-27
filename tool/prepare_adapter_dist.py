"""Build and verify the next signed Android school snapshot. No network or git writes."""
import argparse
import hashlib
import re
import shutil
import tempfile
from pathlib import Path
from types import SimpleNamespace

import build_adapter_bundle as bundle

KEY_ID = 'adapter-ci-1'


def native_contract(assets):
    # 这些能力随 APK 发布。两次发布间的普通 HTTPS 学校/解析脚本变化无需升版。
    files = [assets / 'adapters/bridge.js',
             bundle.ROOT / 'android/app/src/main/res/xml/school_network_security.xml']
    raw = [p.read_text('utf-8') for p in files]
    return hashlib.sha256(bundle.encode([*raw, bundle.POLICY])).hexdigest()


def previous(dist, public_key):
    path = dist / 'index.json'
    if not path.exists():
        return None, None
    index = bundle.verify_envelope(path.read_bytes(), public_key, KEY_ID)
    latest = index['candidates'][0]
    raw = (dist / latest['file']).read_bytes()
    if len(raw) != latest['bytes'] or hashlib.sha256(raw).hexdigest() != latest['sha256']:
        raise ValueError('previous distribution is incomplete or corrupt')
    return index, bundle.decode(raw)


def changed_schools(data, old):
    if old is None:
        return [r['id'] for r in data['catalog']]
    before = {r['id']: r for r in old['catalog']}
    if not before.keys() <= {r['id'] for r in data['catalog']}:
        raise ValueError('cannot remove previously published schools')
    return [r['id'] for r in data['catalog']
            if before.get(r['id']) != r or
            old['scripts'].get(r['script']) != data['scripts'][r['script']]]


def prepare(*, dist, date, key, public_key, build, assets):
    index, old = previous(dist, public_key)
    contract = native_contract(assets)
    minimum = build
    sequence = bundle.POLICY['bundledSequence'] + 1
    keep = []
    if old:
        compat = old['compatibility']
        if build < compat['maxBuild']:
            raise ValueError('refusing to publish from an older App build')
        sequence = max(sequence, index['sequence'] + 1, old['sequence'] + 1)
        keep = index['candidates'][1:]
        if contract == index['nativeContract']:
            minimum = compat['minBuild']
        elif build == compat['maxBuild']:
            raise ValueError('bridge, network or policy changed without a new App build')
        else:
            # 旧客户端仍可挑选上次兼容的包。
            keep = index['candidates']

    with tempfile.TemporaryDirectory(prefix='adapter-build-') as temp:
        out = Path(temp)
        bundle.build(SimpleNamespace(
            assets=assets, sequence=sequence, index_sequence=sequence,
            min_build=minimum, max_build=build, platforms='android', date=date,
            notes='学校目录与教务导入规则更新', schools=[], previous_index=None, out=out))
        payload_path = out / 'index-payload.json'
        payload = bundle.decode(payload_path.read_bytes())
        candidate = payload['candidates'][0]
        resource = out / candidate['file']
        data = bundle.decode(resource.read_bytes())
        candidate['schools'] = changed_schools(data, old)
        if old and contract == index['nativeContract']:
            bundle.validate(data, old['catalog'])
            if all(data[k] == old[k] for k in ('catalog', 'scripts', 'licenses', 'compatibility')):
                print('No changes. Reuse the verified distribution for mirror retries.')
                return False

        payload['nativeContract'] = contract
        payload['candidates'].extend(keep)
        payload_path.write_bytes(bundle.encode(payload))
        signed = out / 'index.json'
        bundle.sign(SimpleNamespace(payload=payload_path, key=key, key_id=KEY_ID, out=signed))
        verified = bundle.verify_envelope(signed.read_bytes(), public_key, KEY_ID)
        if verified != payload:
            raise ValueError('signed index does not match the generated distribution')
        for item in verified['candidates']:
            src = resource if item == candidate else dist / item['file']
            if src.stat().st_size != item['bytes'] or hashlib.sha256(src.read_bytes()).hexdigest() != item['sha256']:
                raise ValueError('missing or invalid distribution file')
        dist.mkdir(parents=True, exist_ok=True)
        target = dist / resource.name
        if target.exists() and target.read_bytes() != resource.read_bytes():
            raise ValueError('refusing to overwrite immutable bundle')
        shutil.copyfile(resource, target)
        shutil.copyfile(signed, dist / 'index.json')
        print(f"Verified {len(data['catalog'])} entries, {len(candidate['schools'])} changed.")
        return True


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dist', required=True, type=Path)
    parser.add_argument('--date', required=True)
    parser.add_argument('--key', required=True, type=Path)
    parser.add_argument('--public-key', required=True)
    args = parser.parse_args()
    version = (bundle.ROOT / 'lib/app_info.dart').read_text('utf-8')
    app_build = int(re.search(r'^const appBuild = (\d+);', version, re.M)[1])
    prepare(**vars(args), build=app_build, assets=bundle.ROOT / 'assets')
