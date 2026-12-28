part of 'guga_lang.dart';

typedef _Initial = ({Object? value, int cost, int draws});

/// 一段正在追加的源码拥有一份初始化记录。不会把交互状态带到新消息。
class GugaPrefixSession {
  GugaPrefixSession({this.continues});
  final bool Function(String before, String next)? continues;
  final _initial = <String, _Initial>{};
  final _parser = GugaParser();
  String _source = '';
  GugaResult? _last;
  int get initializedStates => _initial.length;

  static final _boundary = RegExp(r'[>}\n]');
  static bool shouldParse(String before, String next) =>
      !next.startsWith(before) || next.indexOf(_boundary, before.length) >= 0;

  void _advance(String source) {
    if (!(continues?.call(_source, source) ?? source.startsWith(_source))) {
      _initial.clear();
      _last = null;
    }
    _source = source;
  }

  GugaResult? preview(String source) {
    _advance(source);
    try {
      final template = _parser.parsePrefix(source);
      _last = _Runtime(template, initial: _initial).render(const {});
    } on GugaLangException {
      // 末尾声明或循环暂时无法求值时，保留上一帧和已初始化的 state。
    }
    return _last;
  }

  /// 无围栏的后续兄弟可能在前一张卡已可交互后到达。
  void retain(GugaResult result) {
    _last = result;
    for (final entry in result.state.entries) {
      final saved = _initial[entry.key];
      if (saved != null) {
        _initial[entry.key] = (
          value: entry.value,
          cost: saved.cost,
          draws: saved.draws,
        );
      }
    }
  }

  GugaResult finish(String source) {
    _advance(source);
    final template = _parser.parse(source);
    return _Runtime(template, initial: _initial).render(const {});
  }
}
