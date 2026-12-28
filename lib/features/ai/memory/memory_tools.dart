import 'dart:convert';

import '../security/memory_policy.dart';
import '../session.dart' show Data, estimateTokens;
import 'memory_model.dart';
import 'memory_service.dart';

const memoryToolNames = {
  'get_memory': '读取单条记忆',
  'list_memory_paths': '查看记忆分类路径',
  'read_memory_path': '读取路径下的记忆',
  'update_memory': '更新长期记忆',
  'forget_memory': '遗忘长期记忆',
};

/// 根据统一 [MemoryPolicy] 动态构建暴露给模型的原生记忆工具定义。
List<Data> memoryToolsFor(MemoryPolicy policy) {
  final readAllowed = policy.evaluate(MemoryOperation.activeSearch).isAllowed;
  final writeAllowed =
      policy.builtinEnabled &&
      !policy.incognito &&
      policy.memoryEnabled &&
      policy.capabilities.allowsMemoryTool('update_memory') &&
      !policy.storeReadOnlyProtected;
  if (!readAllowed && !writeAllowed) return const [];

  return [
    if (readAllowed) ...[
      {
        'type': 'function',
        'function': {
          'name': 'get_memory',
          'description': '按记忆 ID 读取单条记忆详情。',
          'parameters': {
            'type': 'object',
            'properties': {
              'id': {'type': 'string'},
            },
            'required': ['id'],
          },
        },
      },
      {
        'type': 'function',
        'function': {
          'name': 'list_memory_paths',
          'description': '总览不够时查已授权的记忆目录和条数，再按需读取具体路径。',
          'parameters': {
            'type': 'object',
            'properties': {
              'scope': {
                'type': 'string',
                'enum': ['global', 'workspace', 'session'],
              },
            },
          },
        },
      },
      {
        'type': 'function',
        'function': {
          'name': 'read_memory_path',
          'description': '读取指定记忆路径（如 user/preferences、study/english）下的全部授权记忆。',
          'parameters': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'scope': {
                'type': 'string',
                'enum': ['global', 'workspace', 'session'],
              },
            },
            'required': ['path'],
          },
        },
      },
    ],
    if (writeAllowed) ...[
      {
        'type': 'function',
        'function': {
          'name': 'update_memory',
          'description':
              '提出批量记忆操作（add/replace/move/remove/merge）。text 写独立短句，相对日期换为绝对日期，保留条件。新增、替换、合并须给 evidence，连续引用本轮用户原话。课表、考试及凭据不可写入。个人信息、偏好、作息、目标默认 global，主题和项目默认 workspace。仅限本学期或本对话时指定 workspace 或 session。带日期的目标归 goal，用 days 或最后有效日 expires（YYYY-MM-DD）。',
          'parameters': {
            'type': 'object',
            'properties': {
              'operations': {
                'type': 'array',
                'items': {
                  'type': 'object',
                  'properties': {
                    'op': {
                      'type': 'string',
                      'enum': ['add', 'replace', 'move', 'remove', 'merge'],
                    },
                    'id': {'type': 'string'},
                    'ids': {
                      'type': 'array',
                      'items': {'type': 'string'},
                    },
                    'type': {
                      'type': 'string',
                      'enum': ['user', 'context'],
                    },
                    'category': {
                      'type': 'string',
                      'enum': [
                        for (final category in MemoryCategory.values)
                          if (category.writableByModel) category.name,
                      ],
                    },
                    'path': {'type': 'string'},
                    'scope': {
                      'type': 'string',
                      'enum': ['global', 'workspace', 'session'],
                    },
                    'text': {'type': 'string'},
                    'evidence': {'type': 'string'},
                    'subject': {'type': 'string'},
                    'key': {'type': 'string'},
                    'qualifier': {'type': 'string'},
                    'days': {'type': 'integer'},
                    'expires': {'type': 'string'},
                    'reason': {'type': 'string'},
                  },
                  'required': ['op'],
                },
              },
            },
            'required': ['operations'],
          },
        },
      },
      {
        'type': 'function',
        'function': {
          'name': 'forget_memory',
          'description': '按 ID 或关键词遗忘过时或错误的长期记忆。高影响删除需用户确认。',
          'parameters': {
            'type': 'object',
            'properties': {
              'id': {'type': 'string'},
              'query': {'type': 'string'},
            },
          },
        },
      },
    ],
  ];
}

/// 单次用户请求中的所有工具轮次共享同一份输出预算。
class MemoryToolBudget {
  int _rows = 12, _tokens = 1600;
  String encode(Object output, int rows, {void Function(String)? onEncoded}) {
    final encoded = jsonEncode(output);
    final cost = estimateTokens(encoded);
    if (rows > _rows || cost > _tokens) {
      return jsonEncode({'error': '记忆输出预算不足'});
    }
    _tokens -= cost;
    _rows -= rows;
    onEncoded?.call(encoded);
    return encoded;
  }
}

Future<String> executeMemoryTool({
  required MemoryService service,
  required MemoryPolicy policy,
  required String name,
  required Object? rawArgs,
  String userText = '',
  DateTime? spokenAt,
  int? messageIndex,
  bool defer = false,
  bool external = false,
  MemoryToolBudget? budget,
  bool Function()? stillActive,
  String? sessionId,
  void Function(String label)? onTool,
  void Function(PendingMemoryConfirmation pending)? onPendingConfirmation,
  void Function(int count)? onMemorySaved,
  void Function(String, Iterable<MemoryItem>)? onRead,
  DateTime? now,
}) async {
  final quota = budget ?? MemoryToolBudget();
  String encode(Object output, [Iterable<MemoryItem>? items]) {
    if (!(stillActive?.call() ?? true)) return jsonEncode({'error': '请求已取消'});
    final count = output is List
        ? output.length
        : output is Map && output['paths'] is Map
        ? (output['paths'] as Map).length
        : 1;
    return quota.encode(
      output,
      count,
      onEncoded: items == null ? null : (value) => onRead?.call(value, items),
    );
  }

  String err(String reason) => jsonEncode({'error': reason});
  if (!(stillActive?.call() ?? true)) return err('请求已取消');
  if (!memoryToolNames.containsKey(name)) return err('未知记忆工具');
  if (quota._rows <= 0 || quota._tokens < 64) return err('记忆输出预算不足');
  if (!policy.capabilities.allowsMemoryTool(name)) {
    return err('当前能力策略不允许该记忆操作');
  }

  Map<String, dynamic> args;
  try {
    final decoded = rawArgs is String
        ? (rawArgs.trim().isEmpty ? <String, dynamic>{} : jsonDecode(rawArgs))
        : (rawArgs ?? <String, dynamic>{});
    if (decoded is! Map) return err('参数格式应为 JSON 对象');
    args = Map<String, dynamic>.from(decoded);
    if (args.containsKey('scope') &&
        MemoryScope.byName(args['scope'] as String?) == null) {
      return err('作用域无效');
    }
  } catch (_) {
    return err('参数 JSON 格式错误');
  }

  try {
    switch (name) {
      case 'get_memory':
        final id = args['id'] is String ? (args['id'] as String).trim() : '';
        if (id.isEmpty) return err('缺少记忆 ID');
        final item = await service.getById(policy: policy, id: id, now: now);
        onTool?.call(memoryToolNames[name]!);
        if (item == null) return encode({'found': false});
        return encode(
          {
            'found': true,
            'id': item.id,
            'type': item.type.name,
            'category': item.category.name,
            'path': item.path,
            'scope': item.scope.name,
            'text': item.text,
            'pinned': item.pinned,
            'locked': item.locked,
          },
          [item],
        );

      case 'list_memory_paths':
        final scope = MemoryScope.byName(args['scope'] as String?);
        final paths = await service.listPaths(
          policy: policy,
          scope: scope,
          now: now,
        );
        onTool?.call(memoryToolNames[name]!);
        return encode({'paths': Map.fromEntries(paths.entries.take(8))});

      case 'read_memory_path':
        final path = args['path'] is String
            ? (args['path'] as String).trim()
            : '';
        if (path.isEmpty) return err('缺少记忆路径');
        final scope = MemoryScope.byName(args['scope'] as String?);
        final items = await service.readPath(
          policy: policy,
          path: path,
          scope: scope,
          now: now,
        );
        onTool?.call(memoryToolNames[name]!);
        final shown = items.take(8);
        return encode([
          for (final m in shown)
            {
              'id': m.id,
              'category': m.category.name,
              'path': m.path,
              'text': m.text,
            },
        ], shown);

      case 'update_memory':
        final rawOps = args['operations'];
        if (rawOps is! List) return err('缺少 operations 列表');
        final ops = <Map<String, dynamic>>[
          for (final e in rawOps)
            if (e is Map) Map<String, dynamic>.from(e),
        ];
        if (ops.length != rawOps.length) return err('operations 格式不正确');
        final outcome = await service.applyToolOperations(
          messageIndex: messageIndex,
          external: external,
          defer: defer,
          policy: policy,
          operations: ops,
          userText: userText,
          spokenAt: spokenAt,
          stillActive: stillActive,
          sessionId: sessionId,
          now: now,
        );
        if (outcome.pendingConfirmation case final pending?) {
          onPendingConfirmation?.call(pending);
          if (pending.automatic) {
            return encode({
              'pending_delivery': true,
              'message': '已核对原话，将在回答交付时处理，无需重复提交。',
            });
          }
        } else if (!outcome.ok) {
          return err(outcome.toolError ?? outcome.message);
        }
        if (outcome.ok && outcome.savedCount > 0) {
          onMemorySaved?.call(outcome.savedCount);
        }
        if (outcome.ok) onTool?.call(memoryToolNames[name]!);
        return encode({
          'ok': outcome.ok,
          'message': outcome.message,
          if (outcome.requiresConfirmation) 'requires_confirmation': true,
        });

      case 'forget_memory':
        final id = args['id'] is String ? args['id'] as String : null;
        final query = args['query'] is String ? args['query'] as String : null;
        final deleteAll = args['all'] == true || args['delete_all'] == true;
        final outcome = await service.forget(
          policy: policy,
          id: id,
          query: query,
          deleteAll: deleteAll,
          stillActive: stillActive,
          now: now,
        );
        if (outcome.pendingConfirmation != null) {
          onPendingConfirmation?.call(outcome.pendingConfirmation!);
        } else if (outcome.toolError != null) {
          return err(outcome.toolError!);
        }
        if (outcome.ok && outcome.savedCount > 0) {
          onMemorySaved?.call(outcome.savedCount);
        }
        if (outcome.ok) onTool?.call(memoryToolNames[name]!);
        return encode({
          'ok': outcome.ok,
          'message': outcome.message,
          if (outcome.requiresConfirmation) 'requires_confirmation': true,
        });

      default:
        return err('未知记忆工具');
    }
  } catch (_) {
    return err('本地记忆操作暂不可用');
  }
}
