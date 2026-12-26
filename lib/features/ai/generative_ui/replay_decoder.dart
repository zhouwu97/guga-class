import 'dart:convert';

import 'figure_blocks.dart';
import 'inline_steps.dart';
import 'parser.dart';
import 'replay_validation.dart';
import 'svg_diagram.dart';
import 'text_diagram.dart';

final _block = replyBlocks;
final _partialHeader = RegExp(
  r'^[ \t]{0,3}(`{1,3}[^`\r\n]*)\r?$',
  multiLine: true,
);
final _newParagraph = RegExp(r'\r?\n[ \t]*\r?\n');
final _rawDocument = RegExp(
  r'^(?:guga[-_]ui\s*)?\{\s*"kind"\s*:\s*"(?:start|steps|bars|lookup|quiz|tree|compose|followups)"',
  caseSensitive: false,
);

bool _pendingDocument(String text) {
  final prefix = text
      .toLowerCase()
      .replaceAll('_', '-')
      .replaceAll(RegExp(r'\s+'), '');
  if ('guga-ui'.startsWith(prefix)) return true;
  final body = prefix.replaceFirst(RegExp(r'^guga-ui'), '');
  return {
    'start',
    ...inlineFigureKinds,
  }.any((kind) => '{"kind":"$kind"'.startsWith(body));
}

/// 只读解码早期记录的文本图、简写和 JSONL。没有网络、持久化或工具入口。
class ReplayDecoder {
  ReplayDecoder({
    this.basic = false,
    this.allowFigures = true,
    this.explaining = true,
    this.question = '',
  });

  final String question;
  final bool basic, allowFigures, explaining;
  final _validated = <String, String?>{};
  final compiledBlocks = <String>{};
  final _drawings = <String, String?>{};

  String? _drawing(String body) => _drawings.putIfAbsent(body, () {
    final diagram = readTextDiagram(body);
    return diagram == null ? null : _validate(jsonEncode(diagram));
  });

  /// Re-render eligible old messages without changing their saved contents or
  /// renumbering any existing interactive cards.
  String replayDrawings(String answer) {
    if (!allowFigures ||
        !explaining ||
        !answer.contains('```') ||
        answer.contains('```guga')) {
      return answer;
    }
    return answer.replaceAllMapped(_block, (m) {
      if (m[3]!.isEmpty || !_textFence(m[1]!)) return m[0]!;
      return _drawing(m[2]!) ?? m[0]!;
    });
  }

  static bool _textFence(String label) => const {
    '',
    'text',
    'plaintext',
    'ascii',
  }.contains(label.trim().toLowerCase());

  bool composing = false;
  bool hasFigure = false;
  String? followups;
  final _draftBlocks = <String>{};

  // 标准协议里的教学追问也只保留可见的纯文字。持久化前就去掉发送能力，
  // 复看旧消息时不能再从模型的模板或隐藏字段发起调用。
  String _draftOnly(String doc) {
    if (!explaining || !doc.contains('send_prompt')) return doc;
    return const LineSplitter()
        .convert(doc)
        .map((line) {
          if (!line.contains('send_prompt')) return line;
          final row = jsonDecode(line);
          if (row is! Map || row['type'] != 'button') return line;
          final props = row['props'];
          if (props is! Map || props.length != 2 || props['label'] is! String) {
            return line;
          }
          final action = props['action'];
          if (action is! Map ||
              action['type'] != 'send_prompt' ||
              action.length != 2 ||
              !isDraftQuestion(action['template'])) {
            return line;
          }
          final text = action['template'];
          props['label'] = text;
          props['action'] = {'type': 'draft_prompt', 'text': text};
          return jsonEncode(row);
        })
        .join('\n');
  }

  String? _validate(String raw) {
    try {
      var doc = raw;
      var compiled = false;
      if (raw.startsWith('{') && raw.length <= 16000) {
        try {
          final block = jsonDecode(raw);
          if (block is Map<String, dynamic> &&
              inlineFigureKinds.contains(block['kind'])) {
            doc = expandInlineFigure(block, basic: basic);
            compiled = true;
          }
        } on FormatException {
          // 多行 JSONL 交给标准解析器。
        }
      }
      doc = _draftOnly(deterministicUiPreRepair(doc));
      final parsed = parseGugaUiJsonl(doc);
      validateUiRuntime(parsed);
      final buttons = parsed.nodes.values.where((n) => n.type == 'button');
      final draftsOnly =
          buttons.isNotEmpty &&
          buttons.length <= 2 &&
          buttons.every((n) => n.props['action']['type'] == 'draft_prompt') &&
          parsed.header.state.isEmpty &&
          parsed.header.computed.isEmpty &&
          parsed.nodes.values.every(
            (n) => const {
              'card',
              'row',
              'column',
              'button',
              'text',
            }.contains(n.type),
          );
      if (compiled && parsed.nodes.values.any((n) => n.isDegraded) ||
          basic &&
              parsed.nodes.values.any(
                (n) => !gugaUiBasicTypes.contains(n.type),
              )) {
        return null;
      }
      if (explaining &&
          (buttons.length > 2 ||
              buttons.any((n) => n.props['action']['type'] != 'draft_prompt') ||
              parsed.nodes.values.any(
                (n) => n.type == 'timeline' || n.type == 'week_grid',
              ))) {
        return null;
      }
      if (draftsOnly) _draftBlocks.add(raw);
      if (compiled ||
          buttons.any((n) => n.props['action']['type'] == 'draft_prompt')) {
        compiledBlocks.add(doc.trim());
      }
      return wrapReplay(doc);
    } catch (_) {
      return null;
    }
  }

  String present(String input, {required bool streaming}) {
    composing = false;
    hasFigure = false;
    followups = null;
    final text = normalizeFigureBlocks(
      streaming ? input : input.trimRight(),
      source: false,
      teaching: explaining && allowFigures,
      streaming: streaming,
    );
    if (text.isEmpty) return '';
    final out = StringBuffer();
    final leading = <String>[];
    void figure(String raw, bool closed) {
      if (!allowFigures) return;
      if (streaming && !closed) {
        composing = true;
        return;
      }
      final content = raw.trim();
      final valid = _validated.putIfAbsent(content, () => _validate(content));
      if (valid == null) {
        if (!streaming) out.write(uiFallback);
        return;
      }
      if (_draftBlocks.contains(content)) {
        if (!streaming && followups == null) {
          followups = valid;
          out.write(valid);
        }
        return;
      }
      if (out.toString().trim().isEmpty) {
        leading.add(valid);
      } else {
        out.write(valid);
        hasFigure = true;
      }
    }

    final lead = text.trimLeft();
    if (_rawDocument.hasMatch(lead)) {
      figure(lead.substring(lead.indexOf('{')), false);
    } else if (streaming && lead.length <= 80 && _pendingDocument(lead)) {
      composing = true;
      return '';
    } else {
      var cursor = 0;
      for (final m in _block.allMatches(text)) {
        out.write(text.substring(cursor, m.start));
        final lang = m[1]!.trim().toLowerCase().replaceAll('_', '-');
        if (lang == 'guga-ui') {
          figure(m[2]!, m[3]!.isNotEmpty);
        } else if (lang == 'svg') {
          if (allowFigures && streaming && m[3]!.isEmpty) {
            composing = true;
          } else if (allowFigures &&
              m[3]!.isNotEmpty &&
              parseSafeSvg(m[2]!.trim()) != null) {
            if (out.toString().trim().isEmpty) {
              leading.add(m[0]!);
            } else {
              hasFigure = true;
              out.write(m[0]);
            }
          }
        } else if (allowFigures && explaining && _textFence(lang)) {
          if (streaming && m[3]!.isEmpty) {
            composing = true;
          } else {
            final drawing = m[3]!.isNotEmpty ? _drawing(m[2]!) : null;
            if (drawing == null) {
              out.write(m[0]);
            } else if (out.toString().trim().isEmpty) {
              leading.add(drawing);
            } else {
              hasFigure = true;
              out.write(drawing);
            }
          }
        } else {
          out.write(m[0]);
        }
        cursor = m.end;
      }
      var tail = text.substring(cursor);
      // 截掉尚未拼完整的协议头，保留普通代码和反引号。
      if (streaming) {
        final header = _partialHeader.allMatches(tail).lastOrNull;
        if (header != null && header.end == tail.length) {
          final pending = header[1]!
              .trimRight()
              .toLowerCase()
              .replaceAll('_', '-')
              .replaceFirst(RegExp(r'^```[ \t]*'), '```');
          if ((explaining &&
                  allowFigures &&
                  const [
                    '```text',
                    '```plaintext',
                    '```ascii',
                  ].any((lang) => lang.startsWith(pending))) ||
              '```guga-ui'.startsWith(pending) ||
              '```guga-card'.startsWith(pending) ||
              (allowFigures && '```svg'.startsWith(pending))) {
            tail = tail.substring(0, header.start);
          }
        }
      }
      out.write(tail);
    }
    final reply = out.toString().trim();
    if (leading.isEmpty) return reply;
    final first = leading.join('\n\n');
    // 若模型把图写到了最前面，先等它自己的引入段，不按字数硬切句子。
    // 纯图回答只有在整轮完成后才作为独立图交付。
    final boundary = _newParagraph.firstMatch(reply);
    if (boundary == null && streaming) {
      composing = reply.isEmpty;
      return reply;
    }
    hasFigure = true;
    if (boundary == null) return reply.isEmpty ? first : '$reply\n\n$first';
    return '${reply.substring(0, boundary.start)}\n\n$first\n\n${reply.substring(boundary.end).trimLeft()}';
  }
}

String wrapReplay(String doc) => '```guga-ui\n${doc.trim()}\n```';
