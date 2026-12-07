"""Build, sign and verify adapter releases locally; never uploads anything.

Requires Python cryptography. Private keys are created outside the repository.
Run with --help for commands. All limits come from assets/adapter-policy.json.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
from datetime import datetime
from urllib.parse import urlsplit

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

ROOT = Path(__file__).resolve().parents[1]
POLICY = json.loads((ROOT / 'assets/adapter-policy.json').read_text('utf-8'))


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f'duplicate JSON key: {key}')
        result[key] = value
    return result


def decode(raw):
    return json.loads(raw, object_pairs_hook=unique)


def encode(data):
    return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False).encode('utf-8')


def origin(value):
    u = urlsplit(value)
    if u.scheme not in ('http', 'https') or not u.hostname or '*' in u.hostname or u.username or u.password:
        raise ValueError(f'invalid origin: {value}')
    suffix = f':{u.port}' if u.port and u.port != (443 if u.scheme == 'https' else 80) else ''
    return f'{u.scheme}://{u.hostname}{suffix}'


def validate(data, baseline):
    if data['schemaVersion'] != POLICY['schemaVersion']:
        raise ValueError('unsupported schema')
    catalog, scripts = data['catalog'], data['scripts']
    if not 0 < len(catalog) <= POLICY['maxEntries'] or not 0 < len(scripts) <= POLICY['maxEntries']:
        raise ValueError('invalid inventory size')
    for name, source in scripts.items():
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.-]*\.js', name) or name == 'bridge.js' or not source or len(source.encode()) > POLICY['scriptLimit']:
            raise ValueError(f'invalid script: {name}')
    for name in POLICY['requiredLicenses']:
        if not data['licenses'].get(name, '').strip():
            raise ValueError(f'missing license: {name}')
    ids = set()
    allowed_http = {o for row in baseline for o in row['origins'] if o.startswith('http://')}
    for row in catalog:
        for key in ('id', 'school', 'title', 'url', 'script', 'source', 'status'):
            if not isinstance(row[key], str) or not 0 < len(row[key]) <= 2048:
                raise ValueError(f'invalid field: {key}')
        for key in ('aliases', 'category', 'family', 'accessNote', 'reason', 'path', 'targetUrl', 'redirectUrl', 'prepareUrl', 'semesterStart'):
            if key in row and (not isinstance(row[key], str) or len(row[key]) > 10000):
                raise ValueError('invalid optional field')
        for key in ('prepareSelection', 'useDefaultPeriods'):
            if key in row and type(row[key]) is not bool:
                raise ValueError('invalid capture flag')
        for key in ('delayMs', 'weekCount'):
            if key in row and (type(row[key]) is not int or not 0 <= row[key] <= (30000 if key == 'delayMs' else 100)):
                raise ValueError('capture parameter out of bounds')
        if 'periods' in row:
            periods = row['periods']
            if not isinstance(periods, list) or len(periods) > 100 or any(not isinstance(p, list) or len(p) != 2 or any(not isinstance(t, str) or not re.fullmatch(r'(?:[01]\d|2[0-3]):[0-5]\d', t) for t in p) for p in periods):
                raise ValueError('invalid periods')
        if row['id'] in ids or row['id'].startswith('custom') or row['script'] not in scripts:
            raise ValueError(f'invalid school: {row["id"]}')
        ids.add(row['id'])
        if row['status'] not in ('synthetic', 'script', 'unsupported') or (row['status'] == 'unsupported' and not row.get('reason')):
            raise ValueError('invalid support status')
        nav, capture = row['origins'], row['captureOrigins']
        if not nav or not capture or len(nav) > 100 or len(capture) > 100:
            raise ValueError('invalid origins')
        for o in nav:
            if origin(o) != o or (o.startswith('http:') and o not in allowed_http):
                raise ValueError(f'origin not allowed: {o}')
        if origin(row['url']) not in nav or not set(capture).issubset(nav):
            raise ValueError('invalid capture domain')
        if any(origin(row[k]) not in nav for k in ('targetUrl', 'redirectUrl', 'prepareUrl') if k in row):
            raise ValueError('navigation URL outside allowed origins')
        if 'path' in row and row['path'] != f'assets/adapters/{row["script"]}':
            raise ValueError('invalid script path')
    if not {r['id'] for r in baseline}.issubset(ids):
        raise ValueError('release deletes official school IDs')


def build(args):
    datetime.fromisoformat(args.date.replace('Z', '+00:00'))
    if args.sequence < 1 or args.index_sequence < 1 or args.min_build < 1 or args.max_build < args.min_build or not args.notes or len(args.notes) > 20000:
        raise ValueError('invalid release metadata')
    if not args.platforms.split(',') or any(p not in ('android', 'ios') for p in args.platforms.split(',')):
        raise ValueError('invalid platform')
    assets = args.assets
    baseline = decode((ROOT / 'assets/schools.json').read_bytes())
    catalog = decode((assets / 'schools.json').read_bytes())
    for row in catalog:
        row['path'] = 'assets/adapters/' + row['script']
    compat = dict(platforms=args.platforms.split(','), minBuild=args.min_build,
                  maxBuild=args.max_build, schemaVersion=POLICY['schemaVersion'], bridgeApi=POLICY['bridgeApi'])
    data = dict(schemaVersion=POLICY['schemaVersion'], sequence=args.sequence,
                publishedAt=args.date, compatibility=compat, notes=args.notes,
                catalog=catalog,
                scripts={name: (assets / 'adapters' / name).read_text('utf-8') for name in sorted({r['script'] for r in catalog})},
                licenses={name: (assets / 'licenses' / name).read_text('utf-8') for name in POLICY['requiredLicenses']})
    validate(data, baseline)
    raw = encode(data)
    if len(raw) > POLICY['bundleLimit']:
        raise ValueError('bundle exceeds limit')
    digest = hashlib.sha256(raw).hexdigest()
    filename = f'adapters-{args.sequence}-{digest[:12]}.json'
    candidate = dict(sequence=args.sequence, compatibility=compat, file=filename,
                     bytes=len(raw), sha256=digest, notes=args.notes, schools=args.schools)
    candidates = [candidate]
    if args.previous_index:
        # 旧候选必须来自已独立验签的索引。
        if not args.public_key:
            raise ValueError('--previous-index requires --public-key')
        old = verify_envelope(args.previous_index.read_bytes(), args.public_key, args.key_id)
        if args.index_sequence <= old['sequence']:
            raise ValueError('index sequence must increase')
        if any(c['sequence'] == args.sequence and c['sha256'] != digest for c in old['candidates']):
            raise ValueError('resource sequence already has a different digest')
        candidates += [c for c in old['candidates'] if c['sequence'] != args.sequence]
    payload = dict(channel=POLICY['channel'], sequence=args.index_sequence,
                   publishedAt=args.date, candidates=candidates)
    args.out.mkdir(parents=True, exist_ok=True)
    dest = args.out / filename
    if dest.exists() and dest.read_bytes() != raw:
        raise ValueError('refusing to overwrite immutable bundle')
    dest.write_bytes(raw)
    (args.out / 'index-payload.json').write_bytes(encode(payload))
    print(f'{filename}: {len(raw)} bytes; SHA-256 {digest}')


def verify_envelope(raw, public_key, key_id):
    if len(raw) > POLICY['indexLimit']:
        raise ValueError('index exceeds limit')
    envelope = decode(raw)
    if envelope['keyId'] != key_id:
        raise ValueError('unknown key ID')
    payload = base64.b64decode(envelope['payload'], validate=True)
    Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key, validate=True)).verify(
        base64.b64decode(envelope['signature'], validate=True), payload)
    index = decode(payload)
    if index['channel'] != POLICY['channel'] or type(index['sequence']) is not int or index['sequence'] < 1:
        raise ValueError('wrong channel')
    datetime.fromisoformat(index['publishedAt'].replace('Z', '+00:00'))
    if not isinstance(index['candidates'], list) or not 0 < len(index['candidates']) <= 100:
        raise ValueError('invalid candidate inventory')
    seen = set()
    for c in index['candidates']:
        seq, digest = c['sequence'], c['sha256']
        if (type(seq) is not int or seq < 1 or seq in seen or
                not isinstance(digest, str) or not re.fullmatch('[a-f0-9]{64}', digest) or
                c['file'] != f'adapters-{seq}-{digest[:12]}.json' or
                type(c['bytes']) is not int or not 0 < c['bytes'] <= POLICY['bundleLimit'] or
                not isinstance(c['notes'], str) or len(c['notes']) > 20000 or
                not isinstance(c['schools'], list) or any(not isinstance(s, str) for s in c['schools'])):
            raise ValueError('invalid candidate metadata')
        seen.add(seq)
        compatibility = c['compatibility']
        if (not isinstance(compatibility['platforms'], list) or not compatibility['platforms'] or
                any(p not in ('android', 'ios') for p in compatibility['platforms']) or
                any(type(compatibility[k]) is not int for k in ('minBuild', 'maxBuild', 'schemaVersion', 'bridgeApi')) or
                compatibility['minBuild'] < 1 or compatibility['maxBuild'] < compatibility['minBuild']):
            raise ValueError('invalid compatibility')
    return index


def sign(args):
    payload = args.payload.read_bytes()
    decode(payload)
    key = serialization.load_pem_private_key(args.key.read_bytes(), password=None)
    if not isinstance(key, Ed25519PrivateKey):
        raise ValueError('not an Ed25519 private key')
    raw = encode(dict(keyId=args.key_id, payload=base64.b64encode(payload).decode(),
                      signature=base64.b64encode(key.sign(payload)).decode()))
    if len(raw) > POLICY['indexLimit']:
        raise ValueError('index exceeds limit')
    args.out.write_bytes(raw)


def verify(args):
    index = verify_envelope(args.index.read_bytes(), args.public_key, args.key_id)
    baseline = decode((ROOT / 'assets/schools.json').read_bytes())
    seen = set()
    for candidate in index['candidates']:
        seq, digest = candidate['sequence'], candidate['sha256']
        filename = f'adapters-{seq}-{digest[:12]}.json'
        if candidate['file'] != filename or seq in seen or not re.fullmatch('[a-f0-9]{64}', digest):
            raise ValueError('invalid candidate')
        seen.add(seq)
        path = args.index.parent / filename
        if path.stat().st_size > POLICY['bundleLimit']:
            raise ValueError('bundle too large')
        raw = path.read_bytes()
        if len(raw) != candidate['bytes'] or hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError('digest or length mismatch')
        data = decode(raw)
        if data['sequence'] != seq or data['compatibility'] != candidate['compatibility'] or data['notes'] != candidate['notes']:
            raise ValueError('index/bundle mismatch')
        validate(data, baseline)
        if args.extract:
            target = args.extract / str(seq)
            (target / 'adapters').mkdir(parents=True, exist_ok=True)
            (target / 'schools.json').write_bytes(encode(data['catalog']))
            (target / 'adapters/bridge.js').write_bytes((ROOT / 'assets/adapters/bridge.js').read_bytes())
            for name, source in data['scripts'].items():
                (target / 'adapters' / name).write_text(source, encoding='utf-8')
        print(f'Verified resource {seq}: {len(data["catalog"])} schools')


def keygen(args):
    path = args.out.resolve()
    if path == ROOT or ROOT in path.parents:
        raise ValueError('private key must be outside the repository')
    key = Ed25519PrivateKey.generate()
    with path.open('xb') as stream:
        stream.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    print('Public key:', base64.b64encode(key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode())


def main():
    parser = argparse.ArgumentParser(__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    p = commands.add_parser('build')
    p.add_argument('--assets', type=Path, default=ROOT / 'assets')
    p.add_argument('--sequence', type=int, required=True)
    p.add_argument('--index-sequence', type=int, required=True)
    p.add_argument('--date', required=True, help='UTC ISO-8601 release date, fixed for reproducibility')
    p.add_argument('--notes', required=True)
    p.add_argument('--schools', nargs='*', default=[])
    p.add_argument('--platforms', default='android')
    p.add_argument('--min-build', type=int, default=1)
    p.add_argument('--max-build', type=int, default=1)
    p.add_argument('--previous-index', type=Path)
    p.add_argument('--public-key')
    p.add_argument('--key-id', default='release-1')
    p.add_argument('--out', type=Path, required=True)
    p.set_defaults(run=build)
    p = commands.add_parser('sign')
    p.add_argument('--payload', type=Path, required=True)
    p.add_argument('--key', type=Path, required=True)
    p.add_argument('--key-id', default='release-1')
    p.add_argument('--out', type=Path, required=True)
    p.set_defaults(run=sign)
    p = commands.add_parser('verify')
    p.add_argument('--index', type=Path, required=True)
    p.add_argument('--public-key', required=True)
    p.add_argument('--key-id', default='release-1')
    p.add_argument('--extract', type=Path)
    p.set_defaults(run=verify)
    p = commands.add_parser('keygen')
    p.add_argument('--out', type=Path, required=True)
    p.set_defaults(run=keygen)
    args = parser.parse_args()
    args.run(args)


if __name__ == '__main__':
    main()
