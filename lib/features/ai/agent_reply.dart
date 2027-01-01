import 'dart:async';

import '../../ai_endpoint.dart';
import 'agent_run.dart';
import 'companion.dart';
import 'completion.dart';
import 'components/availability_binding.dart';
import 'plain_reply.dart';
import 'reply_protocol.dart';
import 'study/course.dart'
    show StudyPhase, readStudyCheck, studyPreview, uncheckedStudy;
import 'turn_access.dart';
import 'generative_ui/decision_marker.dart';
import 'generative_ui/figure_context.dart' show FigureEditTarget;
import 'generative_ui/lang/repair.dart';
import 'generative_ui/lang/reply_blocks.dart';
import 'memory/memory_protocol.dart';
import 'security/repair_privacy.dart';

/// 一次请求的展示生命周期。流式正文、工具中间轮和最终校验共用同一个解析器。
/// 不依赖页面控件，不读取课表、历史、密钥或附件。
class AgentReply {
  AgentReply({required this.run, required this.active, required this.publish});

  final AgentRun run;
  final bool Function() active;
  final void Function(AgentRunView view) publish;
  String Function(String)? project;
  // 仅已完成的消息影响回查资格，不采信流式半截编号。
  bool removedCitation = false;
  String _projectCompleted(String text) {
    final visible = project?.call(text) ?? text;
    removedCitation |= visible != text;
    return visible;
  }

  String? disclosure;
  // 失败、停止和后台副本也从 visible 取正文。失效后整段撤回，包括工具前缀。
  bool Function()? historyCurrent;
  FigureEditTarget? edit;
  FigureEditTarget? Function()? pendingEdit;
  FigureEditTarget? get _sentEdit {
    final target = edit ?? pendingEdit?.call();
    return target != null && target.sent && target.current() ? target : null;
  }

  GugaFrameCheck? renderCheck;
  final _renderErrors = <String, String>{};
  void recordRenderError(String source, String message) {
    if (active()) _renderErrors[source] = message;
  }

  /// 立绘小咕嘎在说话：每轮开头的表情标记交给她，不显示也不入库。
  bool companion = false;
  PetFace? _face;
  PetFace? get face => _face;
  String _round = '';

  String _shown(String text, {required bool streaming}) {
    if (!companion) return text;
    _face = faceIn(text) ?? _face;
    return withoutFaces(text, streaming: streaming);
  }

  // 在拼接前消费本轮表情，紧接其后的协议仍须通过同一套隔离。
  String _live(String text) => stripStreamingMemoryProtocol(
    stripGugaUiDecisionMarker(_prose(text), streaming: true),
  );

  String get _tail {
    final raw = _partial?.text ?? '';
    return _live(_joined ? raw : _shown(raw, streaming: true));
  }

  /// 最近一段话。用过工具时前面几段已经说过，她只说最新的这段。
  String get saying => speech.text;

  ({String text, String? studyWait}) get speech {
    if (historyCurrent?.call() == false) return (text: '', studyWait: null);
    final tail = _tail;
    final text =
        _spokenQuiz ?? (_joined || tail.trim().isEmpty ? _round : tail);
    // 每次出字都会问一遍。她只说开头，卡片标题也在开头，长正文不用反复解析。
    final head = text.length > 1500 ? text.substring(0, 1500) : text;
    final phase = run.state.studyPhase;
    if ((head, phase) == _saidOf) return _said;
    _saidOf = (head, phase);
    if (!run.visualization) {
      return _said = (
        text: plainReply(head, streaming: true, allowCards: false).trim(),
        studyWait: null,
      );
    }
    final quiz = Spoken.firstQuiz(head);
    final wait = quiz == null ? null : phase?.label;
    final preview = quiz == null
        ? head
        : '${head.substring(0, quiz.start)}${wait ?? ''}';
    final body = _protocol?.present(preview, streaming: true) ?? preview;
    return _said = (text: body.trim(), studyWait: wait);
  }

  (String, StudyPhase?)? _saidOf;
  String? _spokenQuiz;
  late ({String text, String? studyWait}) _said;
  bool _joined = false;

  String _stage = '正在准备';
  Timer? _ticker, _clock;
  Completion? _partial;
  String _prefix = '';
  String _studyPrefix = '';
  String _join(String text) {
    if (_prefix.isEmpty || text.isEmpty) return _prefix + text;
    final left = RegExp(r'(?:\r?\n){1,2}$').firstMatch(_prefix)?[0] ?? '';
    final right = RegExp(r'^(?:\r?\n){1,2}').firstMatch(text)?[0] ?? '';
    final breaks = '\n'.allMatches(left + right).length;
    return _prefix + '\n' * (2 - breaks).clamp(0, 2) + text;
  }

  bool _thinking = false;
  ReplyProtocol? _protocol;
  bool get localFigures => _protocol?.decision?.localFigures == true;
  String? _computed;
  bool _ambiguous = false;
  bool get hasFigureAnchor => run.state.figures > 0;
  Set<RepairSource> get repairSources => {
    if (_ambiguous || run.usedUserSkill) RepairSource.localTool,
    if (_memoryProtocol) RepairSource.memoryProtocol,
    for (final name in run.state.toolNames)
      if (name.startsWith('mcp_'))
        RepairSource.remote
      else if (!const {
        'lookup_trace',
        'calculate',
        'describe_numbers',
        'load_skills', // 内置参考不拦截，自定义技能按本机来源单独检查。
        'discover_tools', // 本机查目录，实际远程调用由上面的 mcp_ 判定。
      }.contains(name))
        RepairSource.localTool,
  };
  bool _memoryProtocol = false;

  void start() {
    run.start();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (run.state.body.isEmpty || run.state.awaitingApproval) refresh();
    });
  }

  void configure({
    required String question,
    TurnAccess? decision,
    AvailabilityBinding? availability,
  }) {
    _saidOf = null;
    _protocol = ReplyProtocol(
      question,
      decision: decision,
      availability: availability,
    );
  }

  void verifiedLookup(String input) {
    if (_computed != null && _computed != input) _ambiguous = true;
    _computed = input;
  }

  String _prose(String raw) {
    final text = beforeToolProtocol(raw);
    return RegExp(r'^\s*(?:\x60{3}(?:json)?\s*)?\{\s*"tool"\s*:').hasMatch(text)
        ? ''
        : text;
  }

  // 停止、失败和后台快照保留获准的原图，进度中的视图只显示正文。
  String get visible {
    var patch = false;
    final body = _presentation(() => patch = true, snapshot: true);
    if (!patch) return body;
    final target = edit ?? pendingEdit?.call();
    if (target == null ||
        !target.sent ||
        !target.current() ||
        !target.canPatch ||
        target.originals.length > 1) {
      return '';
    }
    return originalFigureBlock(
      target.bindings[target.originals.keys.singleOrNull]?.original ??
          target.source,
      language: target.isHtml ? 'html' : 'guga',
      forceFence: true,
    );
  }

  Map<String, Object> studyFieldsFor(String text) {
    if (!aiBuiltinEnabled || !run.visualization) return const {};
    final record = run.studySnapshot?.checks ?? _partial?.studyCheck;
    final checks = readStudyCheck(text, record) ?? uncheckedStudy(text);
    if (checks == null) return const {};
    return {
      'studyCheck': checks,
      if (run.studyTailRemoved) 'studyTailRemoved': true,
    };
  }

  // 工具前已经显示过的练习也要与末段一起核对，不能在交付时再拼回原题。
  String includeStudyPrefix(String body) {
    if (_prefix.isEmpty ||
        !replyBlocks(
          _prefix,
        ).any((b) => b.language.replaceAll('_', '-') == 'guga-study')) {
      return body;
    }
    final combined = _join(body);
    _studyPrefix = _prefix;
    _prefix = '';
    _partial = Completion()..text = combined;
    return combined;
  }

  String _presentation(void Function() onPatch, {bool snapshot = false}) {
    if (historyCurrent?.call() == false) return '';
    final draft = snapshot ? run.studySnapshot : null;
    final tail = draft == null
        ? _tail
        : _live(_shown(draft.text, streaming: true));
    var text = _join(project?.call(tail) ?? tail);
    if (!run.visualization) {
      final plain = plainReply(
        text,
        streaming: !snapshot,
        interrupted: snapshot,
        allowCards: _protocol != null,
      );
      return _protocol?.present(plain, streaming: true) ?? plain;
    }
    if ((edit ?? pendingEdit?.call())?.sent == true) {
      // 开围栏也可能被拆成几个流片。已闭合的普通代码示例保持原样。
      final start = text.lastIndexOf('\n') + 1;
      final line = text
          .substring(start)
          .trimLeft()
          .toLowerCase()
          .replaceAll('_', '-');
      if (line.isNotEmpty &&
          ('```guga-patch'.startsWith(line) ||
              '~~~guga-patch'.startsWith(line)) &&
          !replyBlocks(text).any((b) => b.start < start && b.end > start)) {
        onPatch();
        text = text.substring(0, start);
      }
    }
    return run.figures.bind(
      _protocol?.present(
            text,
            streaming: true,
            snapshot: snapshot,
            preserveStudyBoundary: aiBuiltinEnabled,
            onPatch: onPatch,
          ) ??
          text,
      streaming: true,
      originals: _sentEdit?.bindings.values ?? const [],
    );
  }

  void refresh() {
    if (!active() || run.state.ended) return;
    var patch = false;
    final body = _presentation(() => patch = true);
    _thinking = run.state.thinking;
    run.stage(
      patch
          ? AgentRunView.editingFigure
          : body.isNotEmpty && _partial?.text.isNotEmpty == true
          ? '正在回复'
          : run.state.thinking && !run.pendingWeb
          ? '正在思考'
          : _stage,
    );
    run.present(body);
    publish(run.view);
  }

  void stage(String label) {
    _stage = label;
    refresh();
  }

  /// 只累积正文。工具参数、记忆协议不进入下一段，模型侧仍保留原生工具历史。
  void nextRound(Completion answer) {
    _ticker?.cancel();
    // 纯文本工具回退整段都是协议（字段的次序不固定）。
    final raw = answer.calls.isEmpty
        ? ''
        : stripGugaUiDecisionMarker(
            _prose(_shown(answer.text, streaming: false)),
          );
    final prose = withoutMemoryPayload(raw);
    _memoryProtocol |= prose != raw;
    // 在轮次边界截掉未闭合的图解，防止吞掉工具返回后的正常回答。
    final part = _projectCompleted(
      run.visualization ? prose : plainReply(prose, streaming: true),
    );
    _prefix = _join(part);
    // 工具后的新一段也可能直接写出上一段题目的答案。
    if (companion && _spokenQuiz == null) {
      if (Spoken.firstQuiz(part) case final quiz?) {
        _spokenQuiz = '${part.substring(0, quiz.start)}$studyPreview';
      }
    }
    if (part.isNotEmpty) _round = part;
    _partial = null;
    refresh();
  }

  /// 交付核对完整回答，另返回此前已显示的各轮，供末段引用失配时单独复核。
  String assemble(Completion answer) {
    run.studySnapshot = null;
    if (answer.studyCheck != null) _partial = answer;
    final previous = _studyPrefix.isEmpty ? _prefix : _studyPrefix;
    _studyPrefix = '';
    _spokenQuiz = null;
    final part = _shown(answer.text, streaming: false);
    if (part.trim().isNotEmpty) _round = _live(part).trim();
    _joined = true;
    answer.text = _join(_projectCompleted(part));
    _prefix = '';
    return previous;
  }

  void update(Completion value) {
    _partial = value;
    if (run.state.studyPhase == StudyPhase.checking ||
        (run.state.body.isEmpty && value.text.isNotEmpty) ||
        run.state.thinking != _thinking) {
      _ticker?.cancel();
      refresh();
    } else if (_ticker?.isActive != true) {
      _ticker = Timer(const Duration(milliseconds: 50), refresh);
    }
  }

  void _checkCurrent() {
    if (!active()) {
      throw const AiEndpointException('已停止', kind: AiErrorKind.interrupted);
    }
    if (historyCurrent?.call() == false) {
      run.present('');
      throw const AiEndpointException(
        '本次授权或历史资料已变化，请重新发送',
        kind: AiErrorKind.unauthorized,
      );
    }
  }

  Future<String> finalize(
    Completion answer, {
    required String question,
    required int budget,
    GugaReplyAudit? audit,
    required Future<String> Function(String prompt) repair,
  }) async {
    _ticker?.cancel();
    _clock?.cancel();
    _partial = answer;
    refresh();
    final modelText = stripGugaUiDecisionMarker(
      _joined ? answer.text : _shown(answer.text, streaming: false),
    );
    final stripped = withoutMemoryPayload(modelText);
    _memoryProtocol |= stripped.trim() != modelText.trim();
    final protocol = _protocol ?? ReplyProtocol(question);
    if (!run.visualization) {
      // 只交付正文和通过原有权限校验的业务卡，不取原图、不填数据、不请求修复。
      final body = protocol.present(
        plainReply(stripped, interrupted: answer.interrupted),
        streaming: answer.interrupted,
      );
      _checkCurrent();
      run.present(body);
      return body;
    }
    final clean = edit != null && replyBlocks(stripped).any((b) => b.isPatch)
        ? stripEditBusiness(stripped)
        : stripped;
    final body = run.figures.bind(
      protocol.present(
        clean,
        // 断点只交付已经写出的正文，不根据工具记录再生成空档卡。
        streaming: answer.interrupted,
        snapshot: true,
      ),
      originals: _sentEdit?.bindings.values ?? const [],
    );
    _checkCurrent();
    // 合并前不向视图、停止快照和事件流暴露补丁。
    if (replyBlocks(body).any((b) => b.isPatch)) {
      run.stage(AgentRunView.checkingFigure);
      publish(run.view);
    } else {
      run.present(body);
    }
    final checked = await checkGugaReply(
      body,
      run: run,
      active: active,
      contextLimit: budget,
      audit: audit,
      editSource:
          edit?.canPatch == true && replyBlocks(body).any((b) => b.isPatch)
          ? edit?.source
          : null,
      originals: edit?.originals ?? const {},
      bindings: _sentEdit?.bindings ?? const {},
      htmlOriginals: edit?.htmlKeys ?? const {},
      editBusiness: _memoryProtocol || clean != stripped,
      renderCheck: (source, state) =>
          _renderErrors[source] ?? renderCheck?.call(source, state),
      plain: false,
      question: question,
      request: (prompt) {
        run.stage('正在修复图解');
        publish(run.view);
        return repair(prompt);
      },
    );
    _checkCurrent();
    final delivered = checked;
    run.alignSteps(body, delivered);
    run.present(delivered);
    return delivered;
  }

  void close() {
    _ticker?.cancel();
    _clock?.cancel();
  }
}
