import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';

void main() {
  test('图解追问是纯文字，拒绝双重动作、隐藏载荷和超长内容', () {
    for (final src in [
      '<button ask/>',
      '<button ask label="隐藏">显示</button>',
      '<button ask><text>问题</text></button>',
      '<button ask>/命令</button>',
      '<button ask>一行\n两行</button>',
      '<button ask>看\u202e什么</button>',
      '<button ask>${"字" * 81}</button>',
      '{@state x=1}<button ask onClick={()=>x=2}>继续</button>',
    ]) {
      expect(inspectGuga(src).failed, isTrue, reason: src);
    }
    final r = inspectGuga('<button ask label="继续？"/>');
    expect(r.controls, contains('button'));
    expect(r.samples, 0);
    expect(r.warnings, isEmpty);
  });
  for (final mode in Brightness.values) {
    testWidgets('图解追问只在主动点击时填写，预览与流式只读 $mode', (t) async {
      final received = <String>[];
      const question = '**文字** & 当前读数为 7，这个结果适用于哪些情形？';
      const source = '<button ask>**文字** &amp; 当前读数为 {7}，这个结果适用于哪些情形？</button>';
      for (final state in ['预览', '流式', '聊天', '预览']) {
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: mode),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: SizedBox(
                  width: 320,
                  child: SingleChildScrollView(
                    child: GugaLangView(
                      source,
                      streaming: state == '流式',
                      onDraftPrompt: state == '预览'
                          ? null
                          : (s) {
                              received.add(s);
                              return true;
                            },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text(question), findsOneWidget);
        final button = t.widget<TextButton>(find.byType(TextButton));
        expect(button.enabled, state == '聊天');
        if (button.enabled) {
          expect(received, isEmpty);
          await t.tap(find.text(question));
        }
        expect(t.takeException(), isNull);
      }
      expect(received, [question]);
    });
  }
}
