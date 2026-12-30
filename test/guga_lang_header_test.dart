import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';

const _head = '''
  @state packs=3,extra=1
  @const rates = [4,8]
  @const total = packs!==null && packs<4 ? packs*rates[0]+extra : packs*rates[1]
''';
const _body = '''<card title="包裹">
<slider min={1} max={8} bind:value={packs}/>
<text>合计{total}</text>
</card>''';
const _template = '$_head$_body';

void main() {
  final parser = GugaParser();
  test('开头逐行声明复用作用域和联动，兼容围栏、缩进、空行与 CRLF', () {
    for (final source in [
      _template,
      '```guga\n$_head\n$_body\n```'.replaceAll('\n', '\r\n'),
    ]) {
      final template = parser.parse(source);
      final view = template.evaluate();
      expect(view.state, {'packs': 3, 'extra': 1});
      expect(view.nodes.single.type, 'card');
      expect(view.nodes.single.children.last.text, '合计13');
      final changed = view.nodes.single.children.first.events['onChange']!(5);
      expect(changed.nodes.single.children.last.text, '合计40');
      expect(
        template.evaluate({'extra': 6}).nodes.single.children.last.text,
        '合计18',
      );
    }
    final report = inspectGuga(_template);
    expect(report.error, isNull);
    expect(report.states, contains('packs'));
    final declared = <String>{};
    expect(parser.unresolvedNames(_template, declarations: declared), isEmpty);
    expect(declared, containsAll(['packs', 'extra', 'rates', 'total']));
  });

  test('流式头部不会闪现源码或预先固定半个初始值', () {
    final session = GugaPrefixSession();
    for (var i = 1; i <= _head.length; i++) {
      final partial = _head.substring(0, i);
      final frame = session.preview(partial);
      expect(
        ReplyProtocol('').present('~~~guga\n$partial', streaming: true),
        isNot(contains('@')),
        reason: '前缀 $i',
      );
      expect(frame?.nodes ?? [], isEmpty, reason: '前缀 $i');
    }
    expect(session.initializedStates, 0);
    final partial = session.preview('$_head<card><text>小计{total}</text>')!;
    expect(partial.nodes.single.children.single.text, '小计13');
    expect(session.initializedStates, 2);
    final complete = session.finish(
      '$_head<card><text>小计{total}</text></card>',
    );
    expect(complete.nodes.single.children.single.text, '小计13');
  });

  test('正文流式到达后不再被当作声明表达式中的比较运算', () {
    final protocol = ReplyProtocol('');
    const prefix = '~~~guga\n@state x=1\n';
    expect(protocol.present(prefix, streaming: true), isEmpty);
    for (final body in ['<text>42', '<card>合计', '<text>{x}</text>']) {
      final shown = protocol.present('$prefix$body', streaming: true);
      expect(shown, '$prefix$body');
    }
  });

  test('普通文字、元素内及不在开头的声明仍按文本处理', () {
    for (final source in [
      '<text>@state packs=8</text>',
      '@state 表示状态\n<text>说明</text>',
      '@statement packs=8\n<text>说明</text>',
      '@state packs=8\n补充说明\n<text>原文</text>',
      '<text>说明</text>\n@state packs=8\n<text>保留</text>',
      '@state packs=8 <text>同行显示</text>',
    ]) {
      final view = parser.parse(source).evaluate();
      expect(view.state, isEmpty);
      expect(view.allNodes.map((n) => n.text).join(), contains('@state'));
    }
  });

  test('简写不能放宽表达式、绑定、来源行列和资源上限', () {
    for (final decl in [
      '@state a=1; a=2',
      '@state a=missing',
      '@state a=1\n@const a=2',
      '@state a=new Array(5)',
      '@const a=globalThis',
      '@const a=({}).constructor',
      '@const a=1+\n@state b=2',
      '@state a=\n@state b=2',
    ]) {
      expect(
        () => parser.parse('$decl\n<text/>'),
        throwsA(isA<GugaLangException>()),
        reason: decl,
      );
    }
    expect(
      () => parser.parse('@const a=1\n<slider bind:value={a}/>'),
      throwsA(isA<GugaLangException>()),
    );
    expect(
      () => parser.parse('@state a=3\n  @const a=1\n<text/>'),
      throwsA(
        isA<GugaLangException>().having((e) => (e.line, e.column), '原文位置', (
          2,
          10,
        )),
      ),
    );
    expect(
      () => parser
          .parse('@const v=Array.from({length:1e100})\n<text/>')
          .evaluate(),
      throwsA(
        isA<GugaLangException>().having(
          (e) => e.message,
          '步数',
          contains('100000'),
        ),
      ),
    );
    expect(
      () => parser.parse('@const v=1\n<text/>\n${' ' * 262144}'),
      throwsA(
        isA<GugaLangException>().having(
          (e) => e.message,
          '大小',
          contains('262144'),
        ),
      ),
    );
  });
}
