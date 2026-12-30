import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../../ai_endpoint.dart';
import '../workspaces/workspace.dart';
import 'agent_budget.dart';
import 'chat_turn.dart';
import 'session.dart';
import 'user_skills.dart';

/// 只恢复目标和剩余额度。操作参数、批准、临时凭据、工具输出和未核验正文均不可恢复。
class TaskRecovery {
  TaskRecovery(
    this.storage,
    this.turn,
    this.endpoint,
    this.question,
    this.term,
  );
  final ChatStorage storage;
  final ChatTurn turn;
  final AiEndpoint endpoint;
  final String question;
  final LocalTerm term;
  bool _armed = true;
  Data? _pending;
  Data? get pending => _pending;

  // 已切走的会话要同时保住问题和安全恢复点。撤销继续入口也不能删掉问题。
  ChatSession _copy() =>
      (turn.keepInterrupted ? turn.interruptedCopy() : null) ??
      turn.committedCopy();
  late final _version = _digest(term);
  static Future<String> _digest(LocalTerm t) async => base64Encode(
    (await Sha256().hash(utf8.encode(jsonEncode(t.toJson())))).bytes,
  );

  void install() {
    turn.run.checkpoint = _checkpoint;
    turn.run.suspendCheckpoint = () async {
      // 检索或读页进行中不保留可能少计一次发包的断点。下一次模型请求会重新创建。
      if (!_armed) return;
      await discard();
      _armed = turn.active();
    };
  }

  Future<void> _checkpoint({required bool unsafe}) async {
    if (!_armed || !turn.active()) return;
    if (unsafe) {
      // 先撤销磁盘上的继续入口，成功后才允许任何可能产生副作用的调用。
      await discard();
      return;
    }
    final version = await _version;
    if (!_armed || !turn.active()) return;
    final copy = _copy();
    final run = turn.run;
    final row = turn.target.messages.lastOrNull;
    final current =
        row != null && row['role'] == 'user' && row['content'] == question;
    copy.pendingTask = {
      'version': 1,
      'run': run.runId,
      'session': copy.id,
      'term': copy.term,
      'schedule': version,
      'url': endpoint.url,
      'model': endpoint.model,
      'text': question,
      if (current && row['studyIntent'] == 'quote') ...{
        'studyIntent': 'quote',
        if (row['studySpans'] is List) 'studySpans': row['studySpans'],
      },
      if (current && namedSkillRefs(row) is List) ...{
        'userSkills': row['userSkills'],
        'originalInput': row['originalInput'],
      },
      'at': DateTime.now().millisecondsSinceEpoch,
      'budget': run.budget.snapshot,
      'steps': run.state.tools,
    };
    if (copy.title.isEmpty) copy.title = '未完成的任务';
    _pending = copy.pendingTask;
    await storage.save(copy);
  }

  Future<void> discard() async {
    _armed = false;
    if (_pending == null || !turn.historyCurrent) return;
    _pending = null;
    final before = _copy()..pendingTask = null;
    await storage.save(
      before,
      delete: before.messages.isEmpty && !before.hasQueuedMessages,
    );
  }

  /// 仅由用户在原会话内主动调用。校验通过也必须走完整的发送和授权流程。
  static Future<({String question, AgentBudget budget, List<String> steps})>
  inspect(
    ChatSession session,
    LocalTerm term,
    AiEndpoint endpoint,
    TaskLimits limits, {
    UserSkillStore? skills = const UserSkillStore(),
  }) async {
    final v = session.pendingTask;
    if (!limits.recovery ||
        v == null ||
        !session.canResumeTask ||
        v['version'] != 1 ||
        v['session'] != session.id ||
        v['term'] != term.id ||
        session.term != term.id ||
        v['url'] != endpoint.url ||
        v['model'] != endpoint.model ||
        v['text'] is! String ||
        v['budget'] is! Map ||
        v['at'] is! int) {
      throw const AiEndpointException(
        '请检查原接口、模型和任务恢复设置',
        kind: AiErrorKind.unauthorized,
      );
    }
    final age = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(v['at']),
    );
    if (age.isNegative || age > const Duration(days: 1)) {
      throw const AiEndpointException(
        '任务已过期，请重新提问',
        kind: AiErrorKind.unauthorized,
      );
    }
    if (v['schedule'] != await _digest(term)) {
      throw const AiEndpointException(
        '课表或考试已变化，请按最新安排重新提问',
        kind: AiErrorKind.unauthorized,
      );
    }
    final refs = namedSkillRefs(v);
    if (refs != null) {
      try {
        resolveSkillRefs(refs, await skills?.list() ?? const []);
      } on FormatException catch (e) {
        throw AiEndpointException(e.message, kind: AiErrorKind.unauthorized);
      }
    }
    if (!identical(session.pendingTask, v) || !session.canResumeTask) {
      throw const AiEndpointException(
        '任务来源已失效，请重新提问',
        kind: AiErrorKind.unauthorized,
      );
    }
    final budget = AgentBudget.restore(v['budget'], limits);
    return (
      question: v['text'] as String,
      budget: budget,
      steps: List<String>.from(v['steps'] as List),
    );
  }
}
