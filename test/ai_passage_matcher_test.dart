import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/research.dart' show SearchPrivacy;

// 固定旧版的归一化、分词和计数，独立核对每条来源。
final _other = RegExp(r'[^\p{L}\p{N}]', unicode: true);
final _units = RegExp(r'[a-z0-9]+|[\p{L}\p{N}]', unicode: true);

String _plain(String value) => value.toLowerCase().replaceAll(_other, '');

Iterable<String> _runs(String value) sync* {
  final parts = [for (final m in _units.allMatches(value.toLowerCase())) m[0]!];
  for (var i = 0; i < parts.length; i++) {
    final run = StringBuffer();
    var size = 0;
    for (var j = i; j < parts.length && size < 10; j++) {
      run.write(parts[j]);
      size += parts[j].length > 1 || parts[j].codeUnitAt(0) < 0x80 ? 2 : 1;
    }
    if (size < 10) break;
    yield run.toString();
  }
}

bool _clear(String plain, String source) {
  if (source.length < 4) return true;
  final width = min(source.length, 7);
  for (var i = 0; i <= plain.length - width; i++) {
    if (source.contains(plain.substring(i, i + width))) return false;
  }
  return true;
}

void main() {
  test('照抄核对逐组对照旧算法，保留跨词截断、短记忆和本轮原话豁免', () {
    final random = Random(27031);
    const tokens = [
      '湖',
      '光',
      '林',
      '桥',
      '晨',
      '鸟',
      '沙',
      '雨',
      '３',
      '７',
      '8',
      '42',
      'Bay',
      'pier',
      'PINE9',
      'É',
      'ñ',
      'ß',
      'İ',
      '𐐀',
      '𠀀',
      '🌲',
      '。',
      '—',
      ',',
      ' ',
      '\n',
      '\u0301',
    ];
    String draw(int n) =>
        List.generate(n, (_) => tokens[random.nextInt(tokens.length)]).join();
    var hits = 0, misses = 0;
    for (var i = 0; i < 300; i++) {
      final body = i % 5 == 0
          ? draw(i % 14)
          : '${draw(30)} Bay 霜É３𐐀林岸光 ${draw(24)}';
      final runs = _runs(body).toSet();
      final plain = _plain(body);
      final match = SearchPrivacy.passageMatcher(body);
      final sources = [
        '',
        body,
        draw(48),
        draw(64),
        'eastBAY霜-É３𐐀林岸光west',
        '霜É３𐐀林',
        if (runs.isNotEmpty) ...[
          '${draw(8)}${runs.first}',
          '${runs.last}${draw(9)}',
          runs.elementAt(random.nextInt(runs.length)).split('').join('·'),
          runs.first.substring(1),
        ],
      ];
      for (final (j, source) in sources.indexed) {
        final normalized = _plain(source);
        final expected = runs.any(normalized.contains);
        final reason = '组 $i 来源 $j';
        expect(match(source), expected, reason: reason);
        if (expected) {
          hits++;
        } else {
          misses++;
        }
        final privacy = SearchPrivacy()..protectText(source, quotable: true);
        expect(
          privacy.permits(body),
          _clear(plain, normalized),
          reason: reason,
        );
        for (final said in ['', plain, runs.firstOrNull ?? '']) {
          privacy.said(said);
          final copied =
              normalized.length >= 4 &&
              (normalized.length < 7 &&
                      plain.contains(normalized) &&
                      !said.contains(normalized) ||
                  runs.any(
                    (run) => !said.contains(run) && normalized.contains(run),
                  ));
          expect(privacy.permitsSearch(body), !copied, reason: reason);
        }
      }
    }
    expect(hits, greaterThan(800));
    expect(misses, greaterThan(800));
  });
}
