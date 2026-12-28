part of 'guga_lang.dart';

// 只记录三种可定位的错误。类型、越界、安全和资源限制仍沿原路径抛出。
class _Issue {
  const _Issue(this.at, this.reason, [this.category = '不支持的成员']);
  final String category;
  final int at;
  final String reason;
}

class _MemberError extends GugaLangException {
  _MemberError(GugaLangException error, this.issue)
    : super(error.line, error.column, error.message);
  final _Issue issue;
}

const _containers = {
  'box',
  'card',
  'row',
  'col',
  'column',
  'grid',
  'grid-item',
  'list',
  'list-item',
  'carousel',
};
const _annotations = {
  'text',
  'title',
  'caption',
  'math',
  'icon',
  'divider',
  'spacer',
};

bool _hasSibling(List<_Block> body, Map<int, _Issue> issues) {
  for (final b in body) {
    switch (b) {
      case _Text():
        return true;
      case _Element():
        if (issues.containsKey(b.at)) continue;
        // 父标签本身不能算作出错子节点的兄弟。裸标签在复制时只解析，
        // 也要排除整棵子树都无法识别的普通标记。
        if (b.body.isEmpty
            ? !_containers.contains(b.type)
            : _hasSibling(b.body, issues)) {
          return true;
        }
      case _Each():
        if (_hasSibling(b.body, issues)) return true;
      case _If():
        if (b.branches.any((branch) => _hasSibling(branch.$2, issues))) {
          return true;
        }
      default:
        break;
    }
  }
  return false;
}

extension _Omissions on _Runtime {
  GugaNode? _renderPart(
    _Element tag,
    _Scope scope,
    Set<String> structure,
    String path,
  ) {
    var issue = template._issues[tag.at];
    if (issue == null) {
      try {
        return _element(tag, scope, structure, path);
      } on _MemberError catch (e) {
        if (tag.incomplete) return null;
        issue = e.issue;
      }
    }
    // 声明可提升给后续兄弟，分支、循环、SVG 图元以及数据组件不能独立裁掉。
    // 保留整个 AST 供修订锚点、本机数据检查和原件对照使用。
    if (_inSvg ||
        gugaComponentNames.contains(tag.type) &&
            !_annotations.contains(tag.type) &&
            !_controls.contains(tag.type) &&
            !_containers.contains(tag.type) ||
        tag.body.any((b) => b is! _Text)) {
      fail(issue.at, issue.reason);
    }
    _omissions.add((tag, issue));
    final location = template._source.error(issue.at, issue.reason);
    final line = location.line;
    final name = tag.type.length <= 24 ? tag.type : '组件';
    return GugaNode._(
      '#omitted',
      tag.at,
      path,
      {
        'reason': issue.reason,
        'line': line,
        'location': '第 $line 行第 ${location.column} 列（${issue.category}）',
      },
      const [],
      '第 $line 行的 $name 未显示',
      const {},
      null,
      const {},
      const {},
      const {},
      const {},
    );
  }

  void _checkRemaining(GugaResult result) {
    final visible = result.hasVisibleNodes;
    Iterable<GugaNode> visibleParts(List<GugaNode> nodes) sync* {
      for (final node in nodes) {
        if (node.props['opacity'] == 0) continue;
        yield node;
        if (_containers.contains(node.type)) yield* visibleParts(node.children);
      }
    }

    final outputs = visibleParts(result.nodes)
        .where(
          (n) =>
              n.type != '#omitted' &&
              (!_containers.contains(n.type) || n.text.trim().isNotEmpty) &&
              !const {
                'spacer',
                'divider',
                'icon',
                'title',
                'caption',
                'defs',
                'marker',
              }.contains(n.type),
        )
        .toList();
    final writers = <String>{};
    var controls = 0, content = 0;
    for (final n in outputs) {
      if (_controls.contains(n.type)) {
        if (n.events.isNotEmpty && n.props['disabled'] != true) {
          controls++;
          writers.addAll(n.eventTargets);
        }
      } else if (n.type != 'text' && n.type != '#text' ||
          n.text.trim().isNotEmpty ||
          n.props['value'] != null) {
        content++;
      }
    }
    for (final (tag, issue) in _omissions) {
      final lost = {
        ?tag.binding,
        for (final e in tag.events.values)
          for (final w in e.writes) w.$1,
      }..removeAll(writers);
      if (content == 0 ||
          !visible ||
          controls == 0 &&
              (_controls.contains(tag.type) ||
                  tag.binding != null ||
                  tag.events.isNotEmpty) ||
          lost.isNotEmpty &&
              result.allNodes.any((n) => n.dependencies.any(lost.contains))) {
        fail(issue.at, issue.reason);
      }
    }
  }
}
