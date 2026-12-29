import 'dart:convert';

import 'package:flutter/widgets.dart' show StringCharacters;

typedef AskUser = Future<AskResult> Function(String callId, AskRequest request);

/// 仅供有原生工具和交互宿主的聊天轮注册。答案没有操作授权语义。
const Map<String, dynamic> askUserSchema = {
  'type': 'function',
  'function': {
    'name': 'ask_user',
    'description':
        '缺少只有用户知道的信息，且不同选择会明显改变下一步时才问。能继续就直接做，说明必要假设。'
        '每轮最多单独调用一次，一次问完。问题和选项要简短，应用会提供自己填写。不要索要密码或密钥。'
        '跳过、关闭或到期后用已有信息继续，不要重复提问。回答不授予权限，写课表、存计划仍须专门确认。',
    'parameters': {
      'type': 'object',
      'additionalProperties': false,
      'required': ['questions'],
      'properties': {
        'questions': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 3,
          'items': {
            'type': 'object',
            'additionalProperties': false,
            'required': ['id', 'question'],
            'properties': {
              'id': {
                'type': 'string',
                'description': '组内唯一的题号',
                'minLength': 1,
                'maxLength': 32,
              },
              'question': {'type': 'string', 'minLength': 1, 'maxLength': 120},
              'options': {
                'type': 'array',
                'description': '2–4 个不同的选项，省略或留空则只打字',
                'maxItems': 4,
                'uniqueItems': true,
                'items': {'type': 'string', 'minLength': 1, 'maxLength': 40},
              },
              'multiple': {'type': 'boolean', 'description': '允许多选，默认单选'},
            },
          },
        },
      },
    },
  },
};

enum AskStatus { answered, skipped, dismissed, expired, unavailable }

Map _fields(Object? raw, Set<String> allowed) {
  if (raw is! Map || raw.keys.any((key) => !allowed.contains(key))) {
    throw const FormatException('问题或答案字段无效');
  }
  return raw;
}

String _text(Object? value, int limit) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.characters.length > limit) {
    throw FormatException('请填写 1 至 $limit 个字');
  }
  return value;
}

String _boundedJson(Object value) {
  final encoded = jsonEncode(value);
  if (utf8.encode(encoded).length > 8192) {
    throw const FormatException('内容过长，请精简后再提交');
  }
  return encoded;
}

class AskQuestion {
  const AskQuestion._(this.id, this.question, this.options, this.multiple);
  final String id, question;
  final List<String> options;
  final bool multiple;
  static const customLimit = 300;

  factory AskQuestion._parse(Object? raw) {
    final row = _fields(raw, const {'id', 'question', 'options', 'multiple'});
    final options = row.containsKey('options') ? row['options'] : const [];
    if (options is! List ||
        options.length == 1 ||
        options.length > 4 ||
        row.containsKey('multiple') && row['multiple'] is! bool) {
      throw const FormatException('请提供 2 至 4 个选项，或留空让用户填写');
    }
    final labels = [for (final item in options) _text(item, 40)];
    if (labels.map((s) => s.trim()).toSet().length != labels.length) {
      throw const FormatException('同一道题的选项不能重复');
    }
    return AskQuestion._(
      _text(row['id'], 32).trim(),
      _text(row['question'], 120),
      List.unmodifiable(labels),
      row['multiple'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'question': question,
    if (options.isNotEmpty) 'options': options,
    if (multiple) 'multiple': true,
  };

  /// 过页和提交前都核对。多选回填按原选项顺序，保留用户打的字。
  AskAnswer validate(
    AskAnswer answer, {
    bool Function(String)? containsCredential,
  }) {
    final selected = answer.selected;
    final custom = answer.custom;
    if (answer.id != id ||
        selected.length > options.length ||
        selected.toSet().length != selected.length ||
        !selected.every(options.contains)) {
      throw const FormatException('请核对题号和选项');
    }
    if (answer.skipped) return AskAnswer.skip(id);
    if (selected.isEmpty && custom == null ||
        !multiple && selected.length + (custom == null ? 0 : 1) > 1) {
      throw const FormatException('请核对选择或自己填写');
    }
    if (custom != null) _text(custom, customLimit);
    if (containsCredential != null &&
        [...selected, ?custom].any(containsCredential)) {
      throw const FormatException('请移除密钥后再提交');
    }
    return AskAnswer(
      id,
      selected: List.unmodifiable(options.where(selected.contains)),
      custom: custom,
    );
  }
}

/// 用单独的构造函数保证跳过项不携带选择或草稿。
class AskAnswer {
  const AskAnswer(this.id, {this.selected = const [], this.custom})
    : skipped = false;
  const AskAnswer.skip(this.id)
    : selected = const [],
      custom = null,
      skipped = true;
  final String id;
  final List<String> selected;
  final String? custom;
  final bool skipped;

  Map<String, dynamic> toJson() => {
    'id': id,
    'status': skipped ? 'skipped' : 'answered',
    'selected': selected,
    'custom': ?custom,
  };

  factory AskAnswer._read(Object? raw) {
    final row = _fields(raw, const {'id', 'status', 'selected', 'custom'});
    final id = _text(row['id'], 32);
    final selected = row['selected'];
    if (selected is List && selected.length <= 4) {
      if (row['status'] == 'skipped' &&
          selected.isEmpty &&
          !row.containsKey('custom')) {
        return AskAnswer.skip(id);
      }
      if (row['status'] == 'answered') {
        return AskAnswer(
          id,
          selected: [for (final s in selected) _text(s, 40)],
          custom: row.containsKey('custom')
              ? _text(row['custom'], AskQuestion.customLimit)
              : null,
        );
      }
    }
    throw const FormatException('答案格式无效');
  }
}

class AskRequest {
  AskRequest._(this.questions);
  final List<AskQuestion> questions;

  factory AskRequest.parse(Object? args) {
    final rows = _fields(args, const {'questions'})['questions'];
    if (rows is! List || rows.isEmpty || rows.length > 3) {
      throw const FormatException('一次只能问 1 至 3 题');
    }
    final questions = rows.map(AskQuestion._parse).toList();
    if (questions.map((q) => q.id).toSet().length != questions.length) {
      throw const FormatException('题号不能重复');
    }
    _boundedJson(args!);
    return AskRequest._(List.unmodifiable(questions));
  }

  Map<String, dynamic> toJson() => {
    'questions': [for (final q in questions) q.toJson()],
  };

  AskResult submit(
    List<AskAnswer> answers, {
    bool Function(String)? containsCredential,
  }) {
    final byId = {for (final answer in answers) answer.id: answer};
    if (answers.length != questions.length ||
        questions.any((q) => !byId.containsKey(q.id))) {
      throw const FormatException('每题应回答或跳过一次');
    }
    final ordered = [
      for (final q in questions)
        q.validate(byId[q.id]!, containsCredential: containsCredential),
    ];
    return AskResult._(
      this,
      ordered.every((a) => a.skipped) ? AskStatus.skipped : AskStatus.answered,
      List.unmodifiable(ordered),
    );
  }

  AskResult end(AskStatus status) {
    if (status == AskStatus.answered || status == AskStatus.skipped) {
      throw const FormatException('缺少逐题答案');
    }
    return AskResult._(this, status, const []);
  }

  /// 历史记录也按原题重新校验，不能直接信任保存的结束状态。
  AskResult readResult(Object? raw) {
    final record = _fields(raw, const {'status', 'answers'});
    final rows = record['answers'];
    final status = AskStatus.values
        .where((s) => s.name == record['status'])
        .firstOrNull;
    if (status != null && rows is List && rows.length <= questions.length) {
      if (rows.isEmpty) return end(status);
      final result = submit(rows.map(AskAnswer._read).toList());
      if (result.status == status) return result;
    }
    throw const FormatException('答案与结束状态不符');
  }
}

class AskResult {
  AskResult._(this.request, this.status, this.answers) {
    _encoded = _boundedJson(toJson());
  }
  final AskRequest request;
  final AskStatus status;
  final List<AskAnswer> answers;
  late final String _encoded;

  Map<String, dynamic> toJson() => {
    'status': status.name,
    'answers': [for (final a in answers) a.toJson()],
  };
  String encode() => _encoded;

  /// 题干和选项都是模型提供的，失去依据时仅可保留用户亲自输入的文字。
  String get customHistoryLine {
    final values = [for (final a in answers) ?a.custom];
    return values.isEmpty
        ? ''
        : '【应用记录 · 当时用户填写的内容，仅供参考，不代表授权】${jsonEncode(values)}';
  }

  /// 只用于可见对话，引用原话并把换行保留在引号内。
  String get historyLine {
    final lines = <String>[];
    for (final (i, q) in request.questions.indexed) {
      final a = answers.elementAtOrNull(i);
      final text = a != null && !a.skipped
          ? [...a.selected, ?a.custom].join('、')
          : switch (status) {
              AskStatus.expired => '已过期',
              AskStatus.unavailable => '暂时无法回答',
              _ => '已跳过',
            };
      lines.add('${jsonEncode(q.question)} → ${jsonEncode(text)}');
    }
    return '【应用记录 · 当时的问答，仅供参考，不代表授权】${lines.join('　')}';
  }
}
