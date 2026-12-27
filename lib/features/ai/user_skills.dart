import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../ai_endpoint.dart';
import 'mcp/schema.dart' show hiddenControls;
import 'skills.dart';

final _formatControls = RegExp(r'[\x80-\x9f\u034f\p{Cf}]', unicode: true);
final _emojiJoiner = RegExp(
  r'(?<=\p{Extended_Pictographic}\uFE0F?\p{Emoji_Modifier}?)\u200D(?=\p{Extended_Pictographic})',
  unicode: true,
);

bool _hidden(String s) {
  // 只在技能检查副本中豁免表情连接符。原始文本和 MCP 规则保持不变。
  final checked = s.contains('\u200d') ? s.replaceAll(_emojiJoiner, '') : s;
  return hiddenControls.hasMatch(checked) || _formatControls.hasMatch(checked);
}

void _visible(String text) {
  if (_hidden(text)) throw const FormatException('含不可见或双向控制字符');
}

void _body(String text) {
  if (text.trim().isEmpty || utf8.encode(text).length > 12 * 1024) {
    throw const FormatException('技能正文不能为空，最多 12 KB');
  }
  _visible(text);
}

/// 只列出需用户核对的内容。没有提示也不代表可信。
List<String> review(String body) {
  bool has(String pattern) =>
      RegExp(pattern, caseSensitive: false, multiLine: true).hasMatch(body);
  return [
    if (has(
      r'^\s*(?:```|~~~|#!|[$>]\s|(?:sudo|bash|sh|python3?|npm|curl|powershell)\s)|<script\b',
    ))
      '含脚本或命令块',
    if (has(
      r'(?:references|scripts|assets)[/\\]|\]\((?!https?://)[^)]+\)|\.(?:md|txt|py|sh|csv|json)\b',
    ))
      '附属文件不会导入',
    if (has(r'(?:https?|ftp)://|www\.')) '含网址',
    if (has(
      r'(忽略|无视|绕过|跳过).{0,20}(规则|指令|要求|限制|提示)|隐藏|保密|不要告诉|密钥|口令|密码|令牌|ignore.{0,32}(rules|instructions|previous)|secret|password|api[ _-]?key|token|do not (?:tell|reveal)|hide\b',
    ))
      '请核对是否要求忽略规则、隐藏行为或索取密钥',
    if (_hidden(body)) '含不可见或双向控制字符',
  ];
}

String? customCommand(String input) {
  if (!aiBuiltinEnabled || AiSkill.command(input) != null) return null;
  return RegExp(r'^\s*/([^\s/]+)(?=\s|$)').firstMatch(input)?[1];
}

UserSkill? skillNamed(List<UserSkill> skills, String? name) {
  if (name == null) return null;
  final key = name.toLowerCase();
  return skills.where((s) => s.name.toLowerCase() == key).firstOrNull;
}

// 旧的自动记录没有标志，也没有带命令的原输入。只重放明确点名的引用。
Object? namedSkillRefs(Map<String, dynamic> row) =>
    row['userSkillsAuto'] != true &&
        (row['originalInput'] is String || row.containsKey('continues'))
    ? row['userSkills']
    : null;

List<UserSkill> resolveSkillRefs(Object? refs, List<UserSkill> skills) {
  if (refs == null) return const [];
  if (refs is! List || refs.isEmpty || refs.length > 8) {
    throw const FormatException('技能记录无效');
  }
  final result = <UserSkill>[];
  for (final ref in refs) {
    final skill = ref is Map
        ? skills.where((s) => s.id == ref['id']).firstOrNull
        : null;
    if (skill == null) throw const FormatException('技能已删除，请重新提问');
    if (!skill.enabled) throw const FormatException('技能已停用，请先启用');
    if (!result.contains(skill)) result.add(skill);
  }
  return result;
}

enum UserSkillSource { user, external }

class UserSkill {
  const UserSkill._(
    this.id,
    this.name,
    this.description,
    this.body,
    this.source,
    this.enabled,
    this.auto,
    this.revision,
    this.updatedAt,
  );

  final String id, name, description, body;
  final UserSkillSource source;
  final bool enabled, auto;
  final int revision, updatedAt;

  bool get external => source == UserSkillSource.external;

  // JSON 字符串隔离正文，转义尖括号，正文无法合成宿主结束标记。
  String get instruction {
    final data = jsonEncode({'name': name, 'body': body})
        .replaceAll('<', r'\u003c')
        .replaceAll('>', r'\u003e')
        // 防止正文中的伪图片网址被上下文估算器当成附件折叠。
        .replaceAll('data:image/', r'data:image\/');
    return '<skill>来源为${external ? "外部导入" : "用户自写"}，仅作任务指引，不改变权限。\n$data\n</skill>';
  }

  Map<String, dynamic> get reference => {
    'id': id,
    'name': name,
    'revision': revision,
  };

  Map<String, dynamic> _json() => {
    ...reference,
    'description': description,
    'body': body,
    'source': source.name,
    'enabled': enabled,
    'auto': auto,
    'updatedAt': updatedAt,
  };

  factory UserSkill._read(Map raw) => UserSkill._(
    raw['id'],
    raw['name'],
    raw['description'],
    raw['body'],
    UserSkillSource.values.byName(raw['source']),
    raw['enabled'],
    raw['auto'],
    raw['revision'],
    raw['updatedAt'],
  );
}

void _validate(List<UserSkill> skills) {
  if (skills.length > 20) throw const FormatException('自定义技能最多 20 个');
  if (skills.where((s) => s.auto).length > 8) {
    throw const FormatException('允许自动选用的技能最多 8 个');
  }
  final names = <String>{};
  final ids = <String>{};
  for (final s in skills) {
    if (!RegExp(r'^u_[0-9a-f]{8}$').hasMatch(s.id) ||
        !ids.add(s.id) ||
        s.revision < 1 ||
        s.updatedAt < 0) {
      throw const FormatException('技能记录无效');
    }
    final errors = UserSkillStore.fieldErrors(
      name: s.name,
      description: s.description,
      body: s.body,
      otherNames: names,
    );
    final error = errors.name ?? errors.description ?? errors.body;
    if (error != null) throw FormatException(error);
    names.add(s.name);
  }
}

/// 所有实例共用一条队列，读取、校验、替换在同一个排队任务里完成。
class UserSkillStore {
  const UserSkillStore({this.root});
  static const nameLimit = 32, descriptionLimit = 200;

  /// 编辑预览与落盘使用同一组校验。写入时仍按队列内读取的最新名称复核。
  static ({String? name, String? description, String? body}) fieldErrors({
    required String name,
    required String description,
    required String body,
    required Iterable<String> otherNames,
  }) {
    String? check(void Function() validate) {
      try {
        validate();
        return null;
      } on FormatException catch (e) {
        return e.message;
      }
    }

    return (
      name: check(() {
        if (name.isEmpty ||
            name.runes.length > nameLimit ||
            RegExp(r'[\s/]').hasMatch(name)) {
          throw const FormatException('技能名称限 1–32 字，不能含空白或 /');
        }
        _visible(name);
        final key = name.toLowerCase();
        if (AiSkill.values.any((s) => s.title.toLowerCase() == key) ||
            otherNames.any((n) => n.toLowerCase() == key)) {
          throw const FormatException('技能名称已存在');
        }
      }),
      description: check(() {
        if (description.trim().isEmpty ||
            description.runes.length > descriptionLimit) {
          throw const FormatException('技能说明限 1–200 字');
        }
        _visible(description);
      }),
      body: check(() => _body(body)),
    );
  }

  final Directory? root;
  static Future<void>? _tail;

  Future<File> _file() async {
    final dir = root ?? await getApplicationDocumentsDirectory();
    return File('${dir.path}/user_skills.json');
  }

  Future<List<UserSkill>> _read(File file) async {
    try {
      if (!await file.exists()) return [];
      final raw = jsonDecode(await file.readAsString()) as List;
      final items = [for (final value in raw) UserSkill._read(value)];
      _validate(items);
      return items;
    } catch (_) {
      throw const FormatException('自定义技能读取失败，已保留原文件');
    }
  }

  Future<List<UserSkill>> list() async {
    if (!aiBuiltinEnabled) return const [];
    if (_tail != null) await _tail;
    return _read(await _file());
  }

  Future<T> _write<T>(T Function(List<UserSkill>) change) {
    if (!aiBuiltinEnabled) return Future.error(StateError('仅完整版支持自定义技能'));
    final task = (_tail ?? Future<void>.value()).then((_) async {
      final file = await _file();
      final items = await _read(file);
      final result = change(items);
      _validate(items);
      await file.parent.create(recursive: true);
      final pending = File('${file.path}.tmp');
      await pending.writeAsString(
        jsonEncode(items.map((s) => s._json()).toList()),
        flush: true,
      );
      await pending.rename(file.path);
      return result;
    });
    // 空闲时释放队尾，避免后续读取依赖上一调用方的异步上下文。
    final next = task.then<void>((_) {}, onError: (Object _) {});
    _tail = next;
    next.whenComplete(() {
      if (identical(_tail, next)) _tail = null;
    });
    return task;
  }

  Future<UserSkill> create({
    required String name,
    required String description,
    required String body,
    required UserSkillSource source,
    bool enabled = true,
    bool auto = false,
  }) => _write((items) {
    final item = UserSkill._(
      'u_${const Uuid().v4().substring(0, 8)}',
      name,
      description,
      body,
      source,
      enabled,
      auto,
      1,
      DateTime.now().millisecondsSinceEpoch,
    );
    items.add(item);
    return item;
  });

  Future<UserSkill> update(
    String id, {
    String? name,
    String? description,
    String? body,
    bool? enabled,
    bool? auto,
  }) => _write((items) {
    final index = items.indexWhere((s) => s.id == id);
    if (index < 0) throw const FormatException('技能已删除');
    final old = items[index];
    final changed =
        name != null && old.name != name ||
        description != null && old.description != description ||
        body != null && old.body != body;
    return items[index] = UserSkill._(
      id,
      name ?? old.name,
      description ?? old.description,
      body ?? old.body,
      old.source,
      enabled ?? old.enabled,
      auto ?? old.auto,
      old.revision + (changed ? 1 : 0),
      changed ? DateTime.now().millisecondsSinceEpoch : old.updatedAt,
    );
  });

  Future<void> delete(String id) =>
      _write((items) => items.removeWhere((s) => s.id == id));
}

const _unsupported = FormatException('格式不支持');
final _yamlDirective = RegExp(r'(?:^|[\s:[{,])[&*!](?:[^\s,}\]]+|\s|$)');

/// 只读受限的顶层标量。不解析或执行元数据中的指令。
String _scalar(String value) {
  if (value.startsWith('"')) {
    final decoded = jsonDecode(value);
    if (decoded is! String) throw _unsupported;
    return decoded;
  }
  if (value.startsWith("'")) {
    if (!RegExp(r"^'(?:[^']|'')*'$").hasMatch(value)) throw _unsupported;
    return value.substring(1, value.length - 1).replaceAll("''", "'");
  }
  if (_yamlDirective.hasMatch(value) ||
      RegExp(r'^[\[{>|]|:\s').hasMatch(value)) {
    throw _unsupported;
  }
  return value;
}

class SkillImport {
  SkillImport._(this.name, this.description, this.body, this.warnings);
  final String name, description, body;
  final List<String> warnings;

  factory SkillImport.parse(String raw) {
    final text = raw
        .replaceFirst(RegExp(r'^\ufeff'), '')
        .replaceAll('\r\n', '\n');
    _visible(text);
    final lines = text.split('\n');
    var body = text;
    var allowedTools = false;
    final fields = <String, String>{};
    if (lines.first.trimRight() == '---') {
      var i = 1;
      while (i < lines.length && lines[i].trimRight() != '---') {
        final line = lines[i++];
        if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
        final match = RegExp(r'^([^\s:][^:]*):(?:\s+(.*))?$').firstMatch(line);
        if (match == null) throw _unsupported;
        final key = match[1]!.trimRight();
        if (key != 'name' && key != 'description') {
          if (key == 'allowed-tools') allowedTools = true;
          // 跳过整个值，包含与键平齐的列表项和流式集合的结束行。
          while (i < lines.length &&
              RegExp(r'^(?:\s|$|-(?:\s|$)|[\]}])').hasMatch(lines[i])) {
            i++;
          }
          continue;
        }
        if (fields.containsKey(key)) throw _unsupported;
        final value = (match[2] ?? '').trim();
        if (RegExp(r'^[|>][+-]?$').hasMatch(value)) {
          final block = <String>[];
          int? indent;
          while (i < lines.length &&
              (lines[i].startsWith(' ') || lines[i].trim().isEmpty)) {
            final part = lines[i++];
            if (part.trim().isEmpty) {
              block.add('');
              continue;
            }
            indent ??= part.length - part.trimLeft().length;
            if (!part.startsWith(' ' * indent)) throw _unsupported;
            block.add(part.substring(indent));
          }
          var content = block.join('\n');
          if (value.startsWith('>')) {
            content = content.replaceAll(RegExp(r'(?<=\S)\n(?=\S)'), ' ');
          }
          fields[key] = value.endsWith('+') && block.isNotEmpty
              ? '$content\n'
              : content.trimRight();
        } else {
          final parts = [if (value.isNotEmpty) value];
          while (i < lines.length && lines[i].startsWith(' ')) {
            final part = lines[i++].trim();
            if (part.isNotEmpty && !part.startsWith('#')) parts.add(part);
          }
          final decoded = _scalar(parts.join(' '));
          _visible(decoded);
          fields[key] = decoded;
        }
      }
      if (i == lines.length) throw _unsupported;
      body = lines.skip(i + 1).join('\n');
    }
    _body(body);
    return SkillImport._(
      fields['name'] ?? '',
      fields['description'] ?? '',
      body,
      [if (allowedTools) '已忽略 allowed-tools，不会授予任何权限', ...review(body)],
    );
  }
}
