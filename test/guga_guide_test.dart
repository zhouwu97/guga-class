import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/session.dart' show estimateTokens;

import 'fixtures/figure_guide.dart';

void main() {
  test('图解新语法各档一致，核算完整手册预算', () {
    for (final hybrid in [false, true]) {
      final previous = hybrid ? [2516, 1914, 660] : [4117, 3425, 419];
      for (final level in HandbookLevel.values) {
        final text = level.handbook(hybrid: hybrid);
        stdout.writeln(
          'guide $hybrid $level chars=${text.length} bytes=${utf8.encode(text).length} wire=${utf8.encode(jsonEncode(text)).length} tokens=${estimateTokens(text)}',
        );
        expect(text, isNot(contains('guga-patch')));
        expect(text, isNot(contains('点补全')));
        if (level != HandbookLevel.core) {
          for (final syntax in [
            '{@state x=2,k=0}',
            '{@const y=x*2}',
            '{#each items as item,i}<text>{i} {item.name}</text>{/each}',
            '{#if x>1}多{:else if x===1}一{:else}无{/if}',
            'bind:value={x} 双向绑定 state，onChange={v=>x=v}',
            'onClick={()=>x=x+1}',
            '多次赋值',
          ]) {
            expect(
              text.split('\n').any((line) => line.startsWith(syntax)),
              isTrue,
              reason: syntax,
            );
          }
        }
        final raw = jsonEncode({
          'messages': [
            {'role': 'system', 'content': text},
          ],
        });
        final String old = jsonDecode(
          beforeFigureGuide(raw),
        )['messages'].first['content'];
        expect(estimateTokens(old), previous[level.index]);
        if (!hybrid && level == HandbookLevel.full) {
          expect(utf8.encode(old), hasLength(12708));
          expect(utf8.encode(text).length, 12708 + guideTextDelta);
          expect(utf8.encode(jsonEncode(text)).length, 12972 + guideWireDelta);
        }
        for (final token in [
          '独立',
          '字符串用引号，其余属性用花括号',
          '{@state ',
          '{@const ',
          '{#each ',
          '{#if ',
          'bind:value={x}',
          'onClick=',
          '读数',
          '<button ask>',
          '80',
          '草稿',
          'scatter',
          'trend:true',
          'width',
          'dashed',
          '点按',
          '拟合',
        ]) {
          expect(text, contains(token), reason: '$level $token');
        }
        expect(
          estimateTokens(text),
          lessThanOrEqualTo(previous[level.index] * 1.05),
          reason: '$level',
        );
      }
    }
  });
}
