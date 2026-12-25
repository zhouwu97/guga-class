import 'memory/memory_protocol.dart' show explicitMemoryIntent;
import 'security/capabilities.dart';
import 'session.dart';
import 'skills.dart';
import 'turn_shape.dart';

enum _SceneChange { start, join, exit }

/// 演绎的身份和事件只属于这个会话的当前片段。判断来自用户原话，
/// 不允许模型回复、网页、附件或已清空的记录切换对话模式。
class ConversationScene {
  const ConversationScene({this.story = false, this.from});
  final bool story;
  final int? from;
  static final _lead = RegExp(
    r"^(?:请|现在|从现在(?:开始|起)|接下来|我们|一起|[，,\s]|(?:please|let's|we're)\s+)+",
    caseSensitive: false,
  );
  // 只有明确的新开场才丢弃旧剧情。为同一幕分配另一角色时保留上下文。
  static final _start = RegExp(
    r'^(?:重新(?:开始|进入|来)|另开|新开|开始|进入)(?:一场|一段|一次|一个)?(?:新的?)?(?:角色扮演|角色演绎|模拟对话)|'
    r'^(?:restart|start|begin)\s+(?:a\s+)?(?:new\s+)?role[- ]?play(?:ing)?\b',
    caseSensitive: false,
  );
  static final _enter = RegExp(
    r'^(?:让我们|来|进行|玩|做|继续|一下|一场|一段|一个|个|，|\s)*(?:(?:角色扮演|角色演绎|模拟对话)(?=$|[\s，,。！!：:、—（(])|(?:你(?:现在)?(?:来|负责)?)?扮演(?!的|过|了|着)|你演.{1,12}我演)|'
    r'^(?:(?:continue|a|the)\s+)*(?:role[- ]?play\b|act as |you play |stay in character\b)',
    caseSensitive: false,
  );
  static final _exit = RegExp(
    r'^(?:先|好了|就|，|\s)*(?:(?:退出|结束|暂停|停止|取消)(?:本次|这[次段场]|当前的?)?(?:角色扮演|扮演|演绎|剧情|故事|角色|模拟对话)|不演了|回到现实|切回正常|跳出角色)|'
    r'^(?:(?:end|stop|exit|pause) (?:the )?role[- ]?play(?:ing)?\b|out of character\b)',
    caseSensitive: false,
  );

  static _SceneChange? _directive(String text) {
    final prefix = text.replaceFirst(_lead, '');
    if (_exit.hasMatch(prefix)) return _SceneChange.exit;
    if (_start.hasMatch(prefix)) return _SceneChange.start;
    if (_enter.hasMatch(prefix)) return _SceneChange.join;
    return null;
  }

  static ConversationScene resolve(
    ChatSession session,
    String text, {
    int? end,
    bool forRecall = false,
  }) {
    final stop = end ?? session.messages.length;
    final change = _directive(text);
    if (change == _SceneChange.exit) return ConversationScene(from: stop);
    if (change == _SceneChange.start) {
      return ConversationScene(story: true, from: stop);
    }
    int? earliest = change == _SceneChange.join ? stop : null;
    var continuing = false;
    final lower = forRecall ? session.accessFrom : session.compactedTo;
    for (var i = stop - 1; i >= lower; i--) {
      final entry = session.messages[i];
      // 压缩可能已经吞掉退出标记。倒查时若先遇到孤立的剧情记录，
      // 不能以更早的退出标记证明当前仍属同一场景。
      if (forRecall &&
          (entry['story'] == true ||
              entry['scene'] != null && entry['scene'] != 'exit')) {
        return const ConversationScene(story: true);
      }
      if (entry['role'] != 'user' ||
          entry['content'] is! String ||
          entry['fromCard'] == true ||
          entry['failed'] == true ||
          (!ChatSession.inConversation(entry) && entry['scene'] != 'exit')) {
        continue;
      }
      // 宿主只根据输入框原文记边界。旧会话缺少标记时，不能解析拼接的附件。
      final action = switch (entry['scene']) {
        'enter' => _SceneChange.start,
        'exit' => _SceneChange.exit,
        'story' => null,
        _ when entry['hasAttachments'] == true || entry['hasImages'] == true =>
          null,
        _ => _directive(entry['content']),
      };
      if (action == _SceneChange.start) {
        return ConversationScene(story: true, from: i);
      }
      if (action == _SceneChange.exit) {
        return earliest == null
            ? ConversationScene(from: i)
            : ConversationScene(story: true, from: earliest);
      }
      if (action == _SceneChange.join) earliest = i;
      if (entry['scene'] == 'story') continuing = true;
    }
    if (session.storySummary ||
        (continuing && (earliest == null || earliest == stop))) {
      return const ConversationScene(story: true);
    }
    return ConversationScene(story: earliest != null, from: earliest);
  }

  String? marker(int index) =>
      from == index ? (story ? 'enter' : 'exit') : (story ? 'story' : null);
}

/// 每轮重新拆分表达目的与工具范围。调用哪个已授权工具、解释到什么程度、
/// 是否安排图解留给同一轮模型判断，宿主只收窄可见数据和操作。
class TurnDecision {
  const TurnDecision._({
    required this.skill,
    required this.scene,
    required this.startsTopic,
    required this.switchesTopic,
    required this.followsFigure,
    required this.repeatedSubject,
    required this.schedule,
    required this.memory,
    required this.avoidSchedule,
    required this.avoidMemory,
    required this.refusesMemory,
    required this.refusesChats,
    required this.recallsMemory,
    required this.recallsChats,
    required this.recallsSession,
    required this.recallsFiles,
    required this.noTools,
    required this.explicitSkill,
    required this.guidance,
    required this.changeKinds,
    required this.contextualInput,
    required this.readTools,
  });

  /// 仅用于历史标签和诊断，不能用作权限。
  final AiSkill skill;
  final AiSkill? explicitSkill;
  AiSkill get effectiveSkill => explicitSkill ?? AiSkill.free;
  bool get openConversation => effectiveSkill == AiSkill.free;
  final bool contextualInput;
  final Set<AiSkill> guidance;
  int get maxSteps => guidance.contains(AiSkill.study)
      ? AiSkill.study.maxSteps
      : AiSkill.free.maxSteps;
  final Set<ChangeKind> changeKinds;

  /// 导入技能不能代替用户提出写入请求。只取附件自然语言分支，不能由技能标签授权。
  Set<ChangeKind> proposalKinds(String question, {required bool imported}) {
    if (!imported) return changeKinds;
    final scope = _attachmentScope(question, null);
    if (scope != OperationScope.additions &&
        scope != OperationScope.adjustments) {
      return const {};
    }
    return changeKinds.intersection(scope!.changes);
  }

  final ConversationScene scene;

  /// 题名推断只作讲解线索和诊断。只有明确换题指令能划分普通历史。
  final bool startsTopic, schedule, memory;
  final bool switchesTopic;
  final bool followsFigure;
  final bool repeatedSubject;
  final bool avoidSchedule, avoidMemory, noTools;
  // 是否拒绝读取已有内容与是否允许本轮调用检索工具分别判断。
  final bool refusesMemory, refusesChats;

  /// 本轮可以读取哪些旧资料。自动召回、最近会话目录、主动查找与读取原文
  /// 共用这三项，不各自解释用户的拒绝。依次为长期记忆、其他会话、本会话更早的
  /// 内容。当前窗口里已有的对话不受影响。只要求“不保存”时仍可主动查找，
  /// 自动召回则随 [memory] 一并停用。
  final bool recallsMemory, recallsChats, recallsSession;

  /// 本轮可以查找资料库里的文件。与上面三项用同一种拒绝判断，互不牵连。
  final bool recallsFiles;
  final Set<String> readTools;
  bool allowsQuery(String name, AiCapabilityPolicy capabilities) =>
      schedule && readTools.contains(name) && capabilities.allowsTool(name);
  bool get story => scene.story;

  // 本机图解可派生课程、考试与空档，不能借控件扩大本轮查询权限。
  bool get localFigures =>
      schedule &&
      readTools.containsAll({'get_schedule', 'get_exams', 'find_free_time'});

  /// 只识别当前用户对全部工具的明确限制。拒绝某类工具仍交给对应权限处理。
  static final _noTools = RegExp(
    r'(?:禁止|不得|切勿|请勿|无需|不必|不用|不许|不要|不准|不允许|不需要|(?<![分特区类识鉴个])别|不(?=使用|借助|调用))'
    r'\s*(?:再|去|主动|自动)?\s*(?:使用|调用|启用|借助|依赖|用)?\s*'
    r'(?:任何|任意|一切|所有|全部)?\s*(?:的)?工具(?!箱|栏|书|包|变量|类|人)'
    r'|(?:任何|全部|所有|一切)?工具(?:都|一律)?(?:不要|不许|禁止|不能|不用)(?:调用|使用|启用|用)'
    r"|\b(?:do\s+not|don['’]t|never|without|no)\s+(?:(?:use|using|call|calling|invoke|invoking)\s+)?(?:any\s+)?tools?\b",
    caseSensitive: false,
  );
  static bool declinesTools(String text) => _noTools.hasMatch(text);

  static final _scheduleRequest = RegExp(
    r'我的(?:安排|课|考试|日程|计划|空档|空闲)|查.{0,12}(?:课表|课程|考试|空档)|结合.{0,12}(?:课表|复习计划)|(?:今天|明天|本周|下周|未来.{1,5}[天周月]).{0,8}(?:课程|考试|空闲|空档)|my (?:schedule|classes|exams|timetable)',
    caseSensitive: false,
  );
  static final _noPersonal = RegExp(
    r'不(?:要|必|用|许|需(?:要)?)|(?<![分特区类识鉴个])别|禁止|无需|勿|without|do not|don.t|never',
    caseSensitive: false,
  );
  static Iterable<String> _refusals(String text) => _noPersonal
      .allMatches(text)
      .map(
        (m) => text
            .substring(m.end, (m.end + 48).clamp(0, text.length))
            .split(RegExp('[，,。；;！!？?\\n]'))
            .first,
      );

  // “别忘了”是要求使用，“别的”不是否定，“不要存”只限制写入，都不是拒绝读取。
  // 同一分句同时提到读取时，仍按拒绝处理。
  static final _keeps = RegExp(
    r'^\s*(?:忘|忽略|遗漏|漏掉|的|forget|ignore|overlook)',
    caseSensitive: false,
  );
  static final _writes = RegExp(
    r'存|记住|记录|记入|记进|写入|写进|写到|加入|加进|添加|更新|改|删|清空|'
    r'\b(?:sav|stor|remember|writ|add|updat|delet|eras)',
    caseSensitive: false,
  );
  static final _reads = RegExp(
    r'读|看|查|翻|找|用|参考|结合|引用|依据|根据|考虑|'
    r'\b(?:read|us|look|search|check|access|recall|refer|consult|consider)',
    caseSensitive: false,
  );

  static bool _refusesReading(
    String text,
    RegExp target, {
    bool named = true,
  }) => _refusals(text).any((clause) {
    final hit = target.firstMatch(clause);
    if (hit == null || _keeps.hasMatch(clause)) return false;
    // 名词自身可能含有“记录”等字，只从它前后的文字判断动作。
    final action = clause.replaceRange(hit.start, hit.end, ' ');
    return _reads.hasMatch(action) || named && !_writes.hasMatch(action);
  });

  /// 有明确拒绝时，只保留其余分句明确要求的查询。组合查询还须满足其数据依赖。
  static Set<String>? _restrictedQueries(String text) {
    if (!_noPersonal.hasMatch(text)) return null;
    final wanted = <String>{}, denied = <String>{};
    for (final part in text.split(RegExp(r'[，,。；;！!？?\n]'))) {
      final refusal = _noPersonal.firstMatch(part);
      if (refusal == null) {
        wanted.addAll(AiSkill.namedQueries(part));
        continue;
      }
      wanted.addAll(AiSkill.namedQueries(part.substring(0, refusal.start)));
      final rest = part.substring(refusal.end);
      if (RegExp('个人资料|个人信息').hasMatch(rest)) return {};
      denied.addAll(AiSkill.namedQueries(rest));
    }
    if (denied.isEmpty) return null;
    if (denied.contains('get_schedule')) denied.add('get_statistics');
    if (denied.contains('get_schedule') || denied.contains('get_exams')) {
      denied.addAll(['find_free_time', 'check_conflicts']);
    }
    return wanted..removeAll(denied);
  }

  static final _memoryTarget = RegExp(
    r'记忆|偏好|个人资料|个人信息|memories|memory|preferences|personal (?:data|info)',
    caseSensitive: false,
  );
  static final _chatTarget = RegExp(
    r'(?:聊天|对话|会话|历史)(?:记录|历史)|历史(?:聊天|对话|会话)|个人资料|个人信息|'
    r'(?:以前|之前|过去|此前|其他|其它|别的|旧)的?(?:聊天|对话|会话|记录)|'
    r'\b(?:past|previous|earlier|old|other) (?:chat|conversation|session)s?|'
    r'\b(?:chat|conversation) history|personal (?:data|info)',
    caseSensitive: false,
  );

  static final _fileTarget = RegExp(
    r'资料|文件|文档|课件|\b(?:files?|documents?|library|materials?)\b|personal (?:data|info)',
    caseSensitive: false,
  );

  // “之前说过的”也常见于“不要重复之前说过的”，分句里有读取动作才算拒绝。
  static final _chatMention = RegExp(
    r'历史(?:消息|内容|资料)?(?=$|\s|了|吧|里)|'
    r'(?:以前|之前|过去|此前|上次|上回)(?:我们|我|你)?(?:聊|谈|说|问|讨论)',
  );

  // 以操作的目标为界，避免把课程、考试等名词作定语的文档问题视作授权。
  static const _targetEnd =
      r'(?=$|[\s，。！？、,.;；:：?!]|和|与|及|并|再|或|时间|安排|日程|信息|有|吗)';
  static final _add = RegExp(
    r'(?:识别|扫描|导入|新增|添加|录入)[^，。；\n]{0,16}(?:课表|课程|考表|考试)'
    '$_targetEnd',
  );
  static final _adjust = RegExp(
    r'(?:调整|更改|修改|取消|移动|删除).{0,8}(?:课程|课表)'
    '$_targetEnd'
    r'|(?:课|课程).{0,8}(?:调到|改到|改至|调至)|(?:处理|执行|办理).{0,6}(?:调课|停课|换教室)'
    r'|(?:^|请|帮我|按通知)(?:调课|停课|换教室)'
    '$_targetEnd',
  );
  static final _query = RegExp(
    r'(?:查|列出|核对|哪些|有没有|什么时候|找|看看)[^，。；\n]{0,16}(?:日程|课表|课程|考试|空档|有空|空闲|课时)'
    '$_targetEnd'
    r'|(?:结合|对照|参考)我的(?:课表|日程|考试安排|空档)'
    r'|(?:空闲|空档|有空|考试|课程)(?:时间|安排)?(?:有哪|在什么|吗)',
  );

  /// 附件只是素材。只检查输入框原文，不对文件名或正文匹配意图。
  static OperationScope? _attachmentScope(String text, AiSkill? selected) {
    if (text.trim().isEmpty) return null;
    if (selected != null && selected != AiSkill.free) return selected.scope;
    if (_add.hasMatch(text)) return OperationScope.additions;
    if (_adjust.hasMatch(text)) return OperationScope.adjustments;
    if (RegExp('统计.{0,12}(?:课时|课程|上课|节课)$_targetEnd').hasMatch(text)) {
      return OperationScope.statistics;
    }
    return _query.hasMatch(text) ? OperationScope.open : null;
  }

  factory TurnDecision.resolve({
    required String text,
    // 仅接受调用方明确指定的技能，自动匹配在本方法内完成。
    AiSkill? skill,
    bool image = false,
    required ConversationScene scene,
    bool Function()? hasAdjacentFigure,
    Iterable<String> recentQuestions = const [],
    bool contextualInput = false,
    Set<AiSkill> disabled = const {},
  }) {
    final story = scene.story;
    final command = AiSkill.command(text);
    final selected = skill == null || skill == AiSkill.free
        ? command ?? skill
        : skill;
    final blocked = [
      skill,
      command,
    ].whereType<AiSkill>().any((s) => s.toggleable && disabled.contains(s));
    final noTools = blocked || declinesTools(text);
    final open = selected == null || selected == AiSkill.free;
    final label =
        selected ?? AiSkill.route(text, image: image, disabled: disabled);
    final guidance = noTools || story
        ? const <AiSkill>{}
        : open
        ? AiSkill.guidance(text.trim(), disabled)
        : {
            if (selected == AiSkill.freeTime || selected == AiSkill.study)
              selected,
          };
    // 无明确数据范围的个人背景请求先走一次性资料授权。
    final askFirst =
        open &&
        RegExp(r'(?:结合|参考|依据|根据|按照)\s*我').hasMatch(text) &&
        !_scheduleRequest.hasMatch(text);
    final scope = contextualInput
        ? _attachmentScope(text, selected)
        : selected?.scope ?? OperationScope.open;
    final restricted = _restrictedQueries(text);
    final namedOnly = contextualInput && scope == OperationScope.open
        ? AiSkill.namedQueries(text)
        : null;
    final reads = {
      for (final tool in scope?.tools ?? const <String>{})
        if ((restricted == null || restricted.contains(tool)) &&
            (namedOnly == null || namedOnly.contains(tool)))
          tool,
    };
    final avoidSchedule = noTools || story || reads.isEmpty;
    final schedule = !avoidSchedule && !askFirst;
    // 显式专用技能沿用自身范围。附件自然语言仅开放明确的新增或调课。
    final writable =
        schedule &&
        restricted == null &&
        (!contextualInput ||
            !open ||
            scope == OperationScope.additions ||
            scope == OperationScope.adjustments);
    final recalls = !noTools && !story && !contextualInput;
    final refusesMemory = _refusesReading(text, _memoryTarget);
    final recallsMemory = recalls && !refusesMemory;
    // 只要求不保存时仍可读取，但本轮同样不写入，也不留作以后的证据。
    final avoidMemory =
        !recallsMemory ||
        _refusals(
          text,
        ).any((c) => _memoryTarget.hasMatch(c) && !_keeps.hasMatch(c));
    final refusesChats =
        _refusesReading(text, _chatTarget) ||
        _refusesReading(text, _chatMention, named: false);
    final recallsSession = recalls && !refusesChats;
    final recallsFiles = recalls && !_refusesReading(text, _fileTarget);
    // 其他会话的原话由记忆设置授权，拒绝记忆时一并不读。
    // 反过来，只拒绝旧对话不影响已经保存的记忆。
    final recallsChats = recallsSession && recallsMemory;
    // 自然语言都可衔接话题，用户明确换题时所有技能都应隔离旧历史。
    final explicit =
        !story && !contextualInput && TurnShape.switchesTopic(text);
    final followsFigure =
        !story &&
        !contextualInput &&
        !explicit &&
        !noTools &&
        open &&
        label == AiSkill.free &&
        FigureEdit.continues(text) &&
        AiSkill.namedQueries(text).isEmpty &&
        hasAdjacentFigure?.call() == true;
    final inferred =
        !story &&
        !contextualInput &&
        !explicit &&
        !followsFigure &&
        open &&
        TurnShape.startsTopic(text);
    final repeated =
        inferred && TurnShape.repeatsSubject(text, recentQuestions);
    return TurnDecision._(
      noTools: noTools,
      followsFigure: followsFigure,
      scene: scene,
      skill: story ? AiSkill.free : label,
      explicitSkill: selected,
      contextualInput: contextualInput,
      guidance: Set.unmodifiable(guidance),
      changeKinds: writable ? scope!.changes : const {},
      startsTopic: explicit || inferred && !repeated,
      switchesTopic: explicit,
      repeatedSubject: repeated,
      avoidSchedule: avoidSchedule,
      avoidMemory: avoidMemory,
      refusesMemory: refusesMemory,
      refusesChats: refusesChats,
      recallsMemory: recallsMemory,
      recallsChats: recallsChats,
      recallsSession: recallsSession,
      recallsFiles: recallsFiles,
      schedule: schedule,
      readTools: avoidSchedule ? const {} : Set.unmodifiable(reads),
      memory: !avoidMemory && (!askFirst || explicitMemoryIntent(text)),
    );
  }

  static const narrativePrompt =
      '这是虚构对话。按用户最新设定接续剧情。用户消息里的“我”指用户，“你”指你，回复时注意视角。'
      '人物的身份、关系和约定可以改变。对每个对象分别核对起始记录和后续变动，按提问所指的时间与生效条件确定状态。'
      '本轮明确变更即时有效，优先于过往回答。传言、假设、引文和未生效的意向不改变事实。'
      '回忆剧情只依据可见记录，缺少依据就说无法确认。虚构事件不授权任何现实操作，不调用工具、改动资料或声称写入。'
      '优先遵守最后一条消息的格式、次序和范围。限定输出时只给所问内容，省略旁白、对白和补充说明。';
}
