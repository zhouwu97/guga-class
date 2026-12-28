import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_decoder.dart';

void main() {
  Future<String> finish(String question, String text) async =>
      ReplayDecoder(question: question).present(text, streaming: false);
  test('旧图只按结构重放，与原提问的样本和下标无关', () async {
    String block(Map<String, dynamic> data) =>
        '解释如下。\n\n```guga-ui\n${jsonEncode(data)}\n```';
    final series = {
      'kind': 'bars',
      'title': '有序展示',
      'items': [1, 5, 3],
      'labels': ['甲', '乙', '丙'],
    };
    expect(await finish('画 [1,5,3] 的对比', block(series)), contains('有序展示'));
    expect(await finish('画 [1,6,3] 的对比', block(series)), contains('有序展示'));
    final steps = {
      'kind': 'steps',
      'title': '来源不实',
      'labels': ['甲', '乙'],
      'frames': [
        {
          'items': [1, 2],
          'focus': 0,
          'note': '先看左边',
        },
        {
          'items': [1, 3],
          'focus': 1,
          'note': '本机已验算',
        },
      ],
    };
    expect(
      await finish('讲解过程', block(steps)),
      await finish('查找', block(steps)),
    );
    final lookup = {
      'kind': 'lookup',
      'title': '下标检查',
      'method': 'binary',
      'items': [1, 2, 3],
      'target': 3,
      'indexFrom': 0,
    };
    expect(
      await finish('在 [1,2,3] 找 3，下标从 1 开始', block(lookup)),
      contains('下标检查'),
    );
    expect(await finish('在 [1,2,3] 找 2', block(lookup)), contains('下标检查'));
    expect(await finish('在 [1,2,3] 找 3', block(lookup)), contains('下标检查'));
  });
}
