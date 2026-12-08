"""Run on a domestic network after publication; download and verify each source.

Never uploads anything. --location is a human-provided network description.
"""
import argparse
import gzip
import hashlib
import json
import time
import urllib.request
from urllib.parse import urlsplit

from build_adapter_bundle import ROOT, POLICY, decode, verify_envelope, validate


class HttpsRedirects(urllib.request.HTTPRedirectHandler):
    max_redirections = 5
    max_repeats = 5

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl).scheme != 'https':
            raise ValueError('HTTP downgrade rejected')
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def get(url, limit, timeout):
    if urlsplit(url).scheme != 'https':
        raise ValueError('HTTPS required')
    request = urllib.request.Request(url, headers={'User-Agent': 'guga-schedule', 'Accept-Encoding': 'identity'})
    with urllib.request.build_opener(HttpsRedirects()).open(request, timeout=timeout) as response:
        stream = gzip.GzipFile(fileobj=response) if response.headers.get('Content-Encoding') == 'gzip' else response
        body = stream.read(limit + 1)
        if len(body) > limit:
            raise ValueError('response exceeds limit')
        return body


def main():
    parser = argparse.ArgumentParser(__doc__)
    parser.add_argument('--source', action='append', required=True)
    parser.add_argument('--public-key', required=True)
    parser.add_argument('--key-id', default='release-1')
    parser.add_argument('--location', required=True, help='e.g. Shanghai / China Telecom; do not enter an IP')
    parser.add_argument('--output')
    args = parser.parse_args()
    baseline = decode((ROOT / 'assets/schools.json').read_bytes())
    results = []
    for source in args.source:
        source = source.rstrip('/') + '/'
        started = time.monotonic()
        result = {'source': source, 'location': args.location}
        try:
            index = verify_envelope(get(source + 'index.json', POLICY['indexLimit'], 20), args.public_key, args.key_id)
            candidates = [c for c in index['candidates'] if c['compatibility']['schemaVersion'] == POLICY['schemaVersion']]
            if not candidates:
                raise ValueError('no supported schema')
            candidate = max(candidates, key=lambda c: c['sequence'])
            raw = get(source + candidate['file'], candidate['bytes'], 120)
            if len(raw) != candidate['bytes'] or hashlib.sha256(raw).hexdigest() != candidate['sha256']:
                raise ValueError('resource digest mismatch')
            data = decode(raw)
            if data['sequence'] != candidate['sequence'] or data['compatibility'] != candidate['compatibility']:
                raise ValueError('resource metadata mismatch')
            validate(data, baseline)
            result.update(status='verified', index=index['sequence'], sequence=candidate['sequence'],
                          bytes=len(raw), sha256=candidate['sha256'])
        except Exception as error:
            result.update(status='failed', reason=type(error).__name__)
        result['seconds'] = round(time.monotonic() - started, 2)
        results.append(result)
    report = json.dumps(results, ensure_ascii=False, indent=2) + '\n'
    print(report)
    if args.output:
        from pathlib import Path
        Path(args.output).write_text(report, encoding='utf-8')
    if any(r['status'] != 'verified' for r in results):
        raise SystemExit(1)


if __name__ == '__main__':
    main()
