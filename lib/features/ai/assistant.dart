import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'decision_diagnostics.dart';
import 'files/composer_attachments.dart';
import 'files/document.dart' show SelectedDocument;
import 'files/library_page.dart';
import 'files/library_store.dart';
import 'files/image_import.dart';
import 'files/photo_drawer.dart';
import 'files/photo_library.dart';
import 'files/picker.dart';
import 'mcp/mcp.dart';
import 'task_settings.dart';
import 'task_recovery.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:timetable/timetable.dart' show timetableWeekdayNames;
import 'package:uuid/uuid.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart'
    show OverflowBoxFit, RenderAbstractViewport, ScrollDirection;

import '../../error_log.dart';
import '../../ai_endpoint.dart';
import '../../ai_import.dart';
import '../../ai_settings.dart';
import '../../exam_sheet.dart';
import '../../glass/scene.dart';
import '../../glass_dock.dart';
import 'glass.dart';
import '../../ios.dart';
import '../../photo_picker.dart';
import '../../today_page.dart' show teachingWeekOf;
import '../workspaces/workspace.dart';
import 'agent_actions.dart';
import 'agent_budget.dart';
import 'ai_theme.dart';
import 'agent_run.dart';
import 'ask_user.dart';
import 'question_card.dart';
import 'chat_turn.dart';
import 'chat_queue.dart';
import 'queue_composer.dart';
import 'companion.dart';
import 'chat_dispatch.dart';
import 'run_progress.dart';
import 'process_step.dart';
import 'answer.dart';
import 'chat_timeline.dart';
import 'conversation_search.dart';
import 'components/availability_binding.dart' show availabilityRequest;
import 'components/card_state.dart';
import 'components/cards.dart';
import 'components/renderer.dart';
import 'figure_images.dart';
import 'generative_ui/replay.dart';
import 'generative_ui/replay_decoder.dart';
import 'generative_ui/lesson.dart';
import 'generative_ui/lesson_view.dart';
import 'generative_ui/lang/lang_view.dart' show FigureThumbnailScope;
import 'generative_ui/lang/render_probe.dart';
import 'generative_ui/lang/reply_blocks.dart' show replyBlocks;
import 'study/pages.dart';
import 'study/shelf.dart';
import 'study/topic.dart';
import 'study/trace_lesson.dart';
import 'study/trace_view.dart';
import 'generative_ui/state.dart';
import 'live2d/scene.dart';
import 'live2d/stage.dart';
import 'live2d/talk.dart';
import 'mascot.dart';
import 'memory/memory_card.dart';
import 'memory/memory_model.dart';
import 'memory/memory_page.dart';
import 'memory/memory_service.dart';
import 'memory/memory_store.dart';
import 'memory/periodic_review.dart';
import 'model_adapter.dart';
import 'model_picker.dart';
import 'plans/plan_confirmation.dart';
import 'plans/study_plan_model.dart';
import 'plans/study_plan_page.dart';
import 'plans/study_plan_preview.dart';
import 'plans/study_plan_store.dart';
import 'security/capabilities.dart';
import 'security/memory_policy.dart';
import 'session.dart';
import 'limit_stop.dart';
import 'web_search.dart';
import 'search_view.dart';
import 'skill_manager.dart';
import 'skills.dart';
import 'user_skills.dart';
import 'theme_page.dart';
import 'tools.dart';
import 'turn_input.dart';
import 'turn_history.dart';
import 'turn_access.dart';
import 'user_message.dart';

part 'library_flow.dart';
part 'panels.dart';
part 'queue_host.dart';
part 'pet_face.dart';
part 'study_host.dart';

enum _ComposerMenu { attachments, effort }

enum _AttachmentSource { camera, photos, files, library }

/// 页面只保留当前轮和一个在其他会话继续的轮次。切换时整体交接。
class _PageTurn {
  _PageTurn(
    this.turn,
    this.consents,
    this.temporary,
    this.finished,
    this.queued,
  );
  final Completer<void> finished;
  // 回答失败仍可重试，保存失败则不能自动发送下一轮。
  bool persisted = false;
  Object? waitingAction;
  final bool queued;
  bool get keepRow =>
      queued ||
      target.hasQueuedMessages ||
      target.questionOf(turn.run.runId) != null;
  final bool temporary;
  final ChatTurn turn;
  final ProviderConsentStore consents;
  TaskRecovery? recovery;
  ChatSession get target => turn.target;

  /// 正在等用户确认的修改。切走再回来时确认卡还在。
  final ask = ValueNotifier<_TurnAsk?>(null);
  _TurnQuestion? question;

  /// 本轮第一次写入前的课表和已写入的内容，整轮可以一次撤销。
  LocalTerm? before;
  int revision = 0;
  final written = <String>[];

  /// 存进别处的结果。回答没能收尾时要告诉用户。
  final saved = <String>[];
}

class _TurnQuestion {
  _TurnQuestion(_PageTurn owner, this.callId, this.request)
    : sessionId = owner.target.id,
      runId = owner.turn.run.runId,
      draft = QuestionDraft(request);
  final String sessionId, runId, callId;
  final AskRequest request;
  final QuestionDraft draft;
  final expires = DateTime.now().add(QuestionCard.lifetime);
  final result = Completer<AskResult>();

  void finish(AskResult value) {
    if (result.isCompleted || !identical(value.request, request)) return;
    result.complete(
      DateTime.now().isBefore(expires) ? value : request.end(AskStatus.expired),
    );
  }

  void expire() => finish(request.end(AskStatus.expired));
}

/// 回答过程中的一次确认，内容由这一轮自己保管，切换对话不会丢。
class _TurnAsk {
  _TurnAsk.changes(
    this.items,
    this.revision,
    this.webInContext,
    this.attachment,
    bool external,
  ) : plan = null,
      chosen = items.where((c) => !external || !c.deleting).toSet();
  _TurnAsk.plan(StudyPlan this.plan, this.attachment)
    : items = const [],
      webInContext = false,
      chosen = const {},
      revision = 0;
  final List<AiChange> items;
  final Set<AiChange> chosen;
  final bool webInContext, attachment;
  final int revision;
  final StudyPlan? plan;
  final _answer = Completer<Object?>();
  void answer(Object? value) {
    if (!_answer.isCompleted) _answer.complete(value);
  }
}

/// 底栏和 AI 输入卡共用一段收展动画，反向时从当前位置继续。
class AiDock extends ChangeNotifier {
  bool typing = false;
  Animation<double> expansion = kAlwaysDismissedAnimation;

  /// 立绘小咕嘎在场：输入框常驻在 AI 页里，底栏只放四个标签。
  final standing = ValueNotifier(false);
  static const gap = GugaDock.height + 8;
  // 在胶囊的原位交接内容，等两份文字不再重叠才开始改变轮廓。
  static const handoff = Interval(0, .16);

  /// 侧栏打开程度（0–1）：整页被推到右边并压暗。
  final push = ValueNotifier(0.0);

  /// 弹层打开程度（0–1）：整页缩到 0.97。
  final sink = ValueNotifier(0.0);

  @override
  void dispose() {
    push.dispose();
    sink.dispose();
    standing.dispose();
    super.dispose();
  }

  Future<void> Function()? _settings;
  Future<void> openSettings() async => _settings?.call();

  Widget Function(BuildContext)? _bar;
  Widget bar(BuildContext context) =>
      _bar?.call(context) ?? const SizedBox.shrink();
  void refresh() => notifyListeners();
}

/// 质感 v2：侧栏把真实页面推开（右移、左侧圆角 40、压暗 12%），
/// 弹层把页面缩到 0.97、圆角 40。数值照 ai-texture-v2 稿。
class AiBackdrop extends StatelessWidget {
  const AiBackdrop({
    super.key,
    this.dock,
    this.push,
    this.sink,
    this.paper,
    required this.child,
  }) : assert(dock != null || (push != null && sink != null));
  final AiDock? dock;
  final ValueNotifier<double>? push, sink;

  /// 侧栏底色；不给时按当前主题取。
  final Color? paper;
  final Widget child;

  static double drawerWidth(BuildContext context) =>
      math.min(320.0, MediaQuery.sizeOf(context).width * .8);

  @override
  Widget build(BuildContext context) {
    final p = push ?? dock!.push, s = sink ?? dock!.sink;
    final ios = IosColors.of(context);
    final paper = this.paper ?? (ios.dark ? ios.page : Colors.white);
    return ListenableBuilder(
      listenable: Listenable.merge([p, s]),
      child: child,
      builder: (context, child) {
        final pv = p.value, sv = s.value;
        final r = BorderRadius.horizontal(
          left: Radius.circular(40 * math.max(pv, sv)),
          right: Radius.circular(40 * sv),
        );
        // 结构始终不变（只改参数），推开、收回时页面状态不会重建。
        return ColoredBox(
          // 侧栏圆角外延续侧栏底色；黑色衬底只用于底部弹层缩页。
          color: sv > 0
              ? Colors.black
              : pv > 0
              ? paper
              : Colors.transparent,
          child: Transform.translate(
            offset: Offset(drawerWidth(context) * pv, 0),
            child: Transform.scale(
              scale: 1 - .03 * sv,
              child: ClipRRect(
                borderRadius: r,
                clipBehavior: pv == 0 && sv == 0 ? Clip.none : Clip.antiAlias,
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    child!,
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: .12 * pv),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class AssistantPage extends StatefulWidget {
  const AssistantPage(
    this.store, {
    super.key,
    this.storage,
    this.userSkillStore,
    this.memoryStore,
    this.cardStateStore,
    this.studyPlanStore,
    this.libraryStore,
    this.photoLibrary,
    this.allowTavily = false,
    this.readPage,
    this.onOpenSchedule,
    this.onOpenExam,
    this.dock,
    this.active = true,
    this.fieldShown = true,
    this.showBack = false,
    this.autofocus = false,
    this.bottomInset = 0,
  });
  final ChatStorage? storage;
  final UserSkillStore? userSkillStore;
  final MemoryStore? memoryStore;
  final CardStateStore? cardStateStore;
  final StudyPlanStore? studyPlanStore;

  /// 选图抽屉读取的相册，测试时换成内存相册。
  final PhotoLibrary? photoLibrary;

  /// 资料库。注入独立会话存储的宿主也要显式给出，避免读到应用默认目录。
  final LibraryStore? libraryStore;

  /// 可选供应商需由宿主显式开放。正式入口仅使用 Responses，旧配置不能启用它。
  final bool allowTavily;
  @visibleForTesting
  final Future<String> Function(SearchSource)? readPage;
  final void Function(DateTime? day)? onOpenSchedule;
  final void Function(LocalExam exam)? onOpenExam;
  final WorkspaceStore store;

  /// 放在课表页 AI 标签里时给出：平时的输入框在底栏里，打字时才由本页画在键盘上方。
  /// 不给时（单独打开）本页底部常驻一张输入卡。
  final AiDock? dock;
  final bool active;
  final bool showBack, autofocus;

  /// 底栏此刻铺的是输入框（而不是收回成标签栏）。小咕嘎坐在输入框上，收回时跟着藏起来。
  final bool fieldShown;

  /// 底栏占去的高度（含安全区），列表和小咕嘎都从它上面开始。
  final double bottomInset;
  @override
  State<AssistantPage> createState() => _AssistantState();
}

class _AssistantState extends State<AssistantPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // 单独打开（没有底栏）时自己管推开和缩小。
  final ownPush = ValueNotifier(0.0), ownSink = ValueNotifier(0.0);
  ValueNotifier<double> get push => widget.dock?.push ?? ownPush;
  ValueNotifier<double> get sink => widget.dock?.sink ?? ownSink;
  AnimationController? _drawer;
  AnimationController get drawerC =>
      _drawer ??= AnimationController(vsync: this)
        ..addListener(() => push.value = _drawer!.value);

  late final storage = widget.storage ?? ChatStorage();
  // 注入独立会话存储的宿主也要显式指定技能来源，避免读入应用默认目录的私人技能。
  UserSkillStore? get _skillStore =>
      widget.userSkillStore ??
      (widget.storage == null ? const UserSkillStore() : null);
  MemoryStore? _memory;
  MemoryStore? get memory => aiBuiltinEnabled
      ? (_memory ??= widget.memoryStore ?? MemoryStore())
      : null;
  MemoryService? _memoryService;
  MemoryService? get memoryService => aiBuiltinEnabled
      ? (_memoryService ??= MemoryService(store: memory!))
      : null;
  LibraryStore? get library => aiBuiltinEnabled
      ? widget.libraryStore ??
            (widget.storage == null ? LibraryStore.shared : null)
      : null;
  bool _saveFiles = false;
  final _summaries = SummaryPrecompute();
  PeriodicMemoryReviewer? _periodicReviewer;
  PeriodicMemoryReviewer? get periodicReviewer => aiBuiltinEnabled
      ? (_periodicReviewer ??= PeriodicMemoryReviewer(store: memory!))
      : null;
  StudyPlanStore? _studyPlans;
  StudyPlanStore? get studyPlans => aiBuiltinEnabled
      ? (_studyPlans ??= (widget.studyPlanStore ?? StudyPlanStore())..load())
      : null;
  CardStateStore? _cardState;
  CardStateStore? _incognitoCardState;
  CardStateStore? _replayCards;
  CardStateStore get replayCards => _replayCards ??= CardStateStore.ephemeral();
  CardStateStore? get cardState {
    if (!aiBuiltinEnabled) return null;
    if (incognito) {
      return _incognitoCardState ??= CardStateStore.ephemeral();
    }
    return _cardState ??= (widget.cardStateStore ?? CardStateStore())..load();
  }

  final GugaUiStateRegistry _uiRegistry = GugaUiStateRegistry();
  final _studyShelf = StudyShelf();
  StudyShelf? _temporaryStudies;
  // 只记录用户点选的入口。可编辑草稿，清空输入框即解除关联。
  StudyIntent? _pendingStudy;
  GugaUiStateRegistry? _incognitoUiRegistry;
  GugaUiStateRegistry get activeUiRegistry => incognito
      ? (_incognitoUiRegistry ??= GugaUiStateRegistry())
      : _uiRegistry;
  final input = TextEditingController();
  final focus = FocusNode();
  final scroll = ScrollController(keepScrollOffset: false);
  final _showLatest = ValueNotifier(false);
  bool _pausedFollow = false;
  bool _preferBottom = false;
  bool _pointerDown = false;
  bool _userDragging = false;
  bool _autoScrolling = false;
  bool _bottomScheduled = false;
  bool _bottomForce = false;
  int _manualScrollDir = 0;
  final _streamFigure = GlobalKey();
  final _finishedFigure = GlobalKey();
  double? _figureOffset;
  final live = ValueNotifier(const AgentRunView());
  static const _attachmentLimit = 10;
  final _items = <ComposerItem>[];

  /// 已就绪的附件，按输入框里的顺序。处理中或失败的不发送。
  List<ChatAttachment> get files => [
    for (final i in _items)
      if (i.ready && !i.leaving) i.data!,
  ];
  List<ComposerItem> get _shown => [
    for (final i in _items)
      if (!i.leaving) i,
  ];
  bool get _attachmentsPending => _shown.any((i) => !i.ready);
  int get _remainingAttachments => _attachmentLimit - _shown.length;

  // 选图抽屉：占键盘的位置，上滑全屏。
  late final PhotoLibrary _photoLibrary =
      widget.photoLibrary ?? SystemPhotoLibrary();
  late final _thumbs = PhotoThumbs(_photoLibrary);
  final _sheet = DraggableScrollableController();
  final _drawerKey = GlobalKey<PhotoDrawerState>();
  bool _photosOpen = false, _photosInstant = false, _photosYield = false;
  bool _originalImages = false;
  double _keyboardMemory = 0;
  // 上一次收到的键盘高度，用来认出一帧跳到位的输入法。
  double _lastKeyboard = 0;
  // 这次输入用紧凑版还是常规版输入卡，收回底栏后清掉。
  bool? _compactLocked;
  // 上一帧显示的会话：换会话时欢迎区和对话直接切换，不做淡入淡出。
  String? _pageSession;
  double _sheetSpace = 1;
  final _sheetPx = ValueNotifier(0.0);
  // 已发图片：本机加密保存，临时对话只放内存。
  final _imageCache = <String, Future<Uint8List?>>{};
  final _volatileImages = <String, Uint8List>{};
  WorkspaceStore get store => widget.store;
  LocalTerm get term => store.book.active;
  late final termId = term.id;
  late ChatSession session = ChatSession(termId);
  AiProfiles profiles = AiProfiles([]);
  AiEndpoint? get endpoint => aiBuiltinEnabled ? profiles.endpoint : null;

  // 商店版只展示本地窗口，不读取按模型地址保存的缩窗反馈。
  int get _contextWindow => aiBuiltinEnabled
      ? profiles.effectiveWindow
      : AiProfiles.windowFor(profiles.limit, profiles.taskLimits.window);
  _PageTurn? _foreground, _background;
  QueuedMessage? _editingQueue;
  bool _addingQueue = false;
  int _resolvingMemory = 0;
  ChatTurn? get _turn => _foreground?.turn;
  StoppedTurn? _stopped;
  Data? _restoredQuestion;

  bool _replacesStopped(StoppedTurn stopped) {
    final last = session.messages.lastOrNull;
    return session.messages.length >= session.historyFrom + 2 &&
        last?['interrupted'] == true &&
        last?['runId'] == stopped.runId;
  }

  MessageEdit _stoppedEdit(StoppedTurn stopped) {
    if (!_replacesStopped(stopped)) return stopped.edit;
    final index = session.messages.length - 2;
    return MessageEdit.fromMessage(
      session.forkBefore(index, inPlace: true),
      session.messages[index],
    );
  }

  bool saving = false;
  bool get busy => _turn != null || saving;

  /// 身前的对话框里有要确认的内容。
  bool get _asking =>
      _foreground?.ask.value != null || _foreground?.question != null;
  bool autoCompact = true;
  int autoCompactThreshold = 75;
  bool get external => endpoint == null;
  int? usage;
  int get tokens =>
      usage ?? session.historyTokens(visualization: visualization);
  final pending = <Data, List<AiChange>>{};
  final checked = <Data, Set<AiChange>>{};
  final stamps = <Data, int>{};
  final opened = <Data>{};
  final _processOpen = Expando<bool>();
  bool? _runOpen;
  final _answers = <Data, int>{};
  final savedMemories = <Data, List<SavedMemoryNotice>>{};
  ({Data message, LocalTerm before, int revision})? undo;

  /// 正在打字：输入卡贴在键盘上方，底栏让位。
  bool typing = false;
  bool sawKeyboard = false;
  late final AnimationController _composerMotion;
  late final _shape = _composerMotion.drive(
    CurveTween(curve: Interval(AiDock.handoff.end, 1)),
  );
  Animation<double> get _expansion =>
      docked ? _shape : kAlwaysCompleteAnimation;
  late final _toolsOpacity = _shape.drive(
    CurveTween(curve: const Interval(.79, 1)),
  );
  Timer? _awaitKeyboard;

  _ComposerMenu? _menu;
  bool get menuOpen => _menu != null;
  final _menuRegion = Object();

  /// 陪伴形象：guga 像素小咕嘎，live 立绘小咕嘎，off 不显示。
  String pet = 'guga';

  /// 立绘小咕嘎是测试功能，要先打开开发者模式；没打开、不支持或加载失败时用像素版。
  LivePetController? livePet;
  bool _livePetFailed = false;
  bool get livePetAllowed =>
      store.book.developer && LivePetController.supported;

  /// 她说完收起的那条、正在倒计时的那条。
  Data? _petHidden, _petShown;
  Timer? _petHush, _petCalm;
  bool _petSeek = false, _petStanding = false;
  final _petAnswer = GlobalKey();

  void _hideWords(Data message) => setState(() => _petHidden = message);
  void _showWords(Data message) => setState(() => _petHidden = null);

  /// 她嘴上的话已经出到第几个字，变多时立绘小咕嘎跟着动嘴。
  int _spoken = 0;

  /// 对话展开成抽屉。平时只看她正在说的这一句。
  final _petOpen = ValueNotifier(false);

  /// 小咕嘎沿对话框上沿的归一化位置（0 最左 ～ 1 最右），默认靠右坐。
  double petPos = .84;
  final petController = PetController();
  PetSpeech? petSpeech;
  Timer? petSpeechTimer;
  int petTapCount = 0;

  Set<AiSkill> disabledSkills = const {};
  AiSkill? _draftSkill;
  String _suggestion = '';
  void _selectSuggestion(AiSkill skill) {
    _suggestion = input.text;
    _draftSkill = skill;
  }

  bool memoryEnabled = true;
  bool autoMemory = false;
  bool visualization = true;
  bool referenceChats = false;
  final _chatTitles = <String, String>{};
  bool memoryGuideSeen = false;
  // 旧版只展示过开关状态。后台整理和跨聊的授权范围需要另行说明。
  bool memoryReviewSeen = false;
  Data? _guidePrefs;
  bool _guideVisible = false;

  void _dismissMemoryGuide() {
    if (_guideVisible) ScaffoldMessenger.of(context).removeCurrentSnackBar();
    _guideVisible = false;
  }

  void _showMemoryGuide() {
    if (!mounted || !widget.active || _guidePrefs == null || memoryGuideSeen) {
      return;
    }
    memoryGuideSeen = true;
    notice(
      !memoryEnabled
          ? '记忆已关闭。可在「管理记忆」中了解和调整。'
          : autoMemory
          ? '自动记忆已开启，可在消息下撤销。发送记忆前会先征得接口授权。'
          : '自动记忆已关闭。可在「管理记忆」中了解和调整。',
    );
    _guideVisible = true;
    // 总开关关闭时，旧会话回放保持只读，离开页面时才保存引导标记。
    if (memoryEnabled) unawaited(_saveGuide());
  }

  Future<void> _saveGuide() async {
    final original = _guidePrefs;
    if (original == null || !memoryGuideSeen) return;
    _guidePrefs = null;
    try {
      await storage.savePrefs({...original, 'memory_guide_seen': true});
    } catch (_) {
      if (mounted) notice('未能保存引导状态');
    }
  }

  int periodicReviewTurns = 0;
  AiCapabilityPolicy capabilityPolicy = AiCapabilityPolicy(
    disabled: AiCapability.values.toSet(),
  );
  ProviderConsentStore providerConsents = ProviderConsentStore();
  final Map<String, MemoryItem> _memoryById = {};
  int _memoryEpoch = 0;
  AgentBudget? _activeBudget;
  bool get _preparing => _activeBudget != null;
  // 只有前台回答收尾时可以等待上一轮，准备请求时不能等自己。
  _PageTurn? _savingTurn;
  bool get _requestBlocked =>
      _preparing && (_savingTurn == null || _savingTurn!.waitingAction != null);
  bool _previewing = false;
  final _confirmations = <Data, List<PendingMemoryConfirmation>>{};
  final _approvalRows = Expando<int>();
  final _expiry = <PendingMemoryConfirmation, Timer>{};
  final _unresolved = <Data, int>{};
  void _abortTurn({
    bool cancelBudget = true,
    bool rebuild = false,
    bool deleting = false,
    bool preserveSummary = false,
    bool userStop = false,
  }) {
    if (!preserveSummary) _summaries.cancel();
    if (cancelBudget) {
      _activeBudget?.cancel();
      _activeBudget = null;
      _savingTurn?.waitingAction = null;
      _savingTurn = null;
    }
    final running = _foreground;
    if (running == null) return;
    _foreground = null;
    _cancel(running, deleting: deleting, userStop: userStop);
    if (rebuild && mounted) setState(() {});
  }

  void _cancel(
    _PageTurn running, {
    bool deleting = false,
    bool userStop = false,
  }) {
    final turn = running.turn;
    final question = running.question;
    if (question != null && !question.result.isCompleted) {
      final closed = question.request.end(AskStatus.dismissed);
      running.target.recordQuestion(question.runId, closed);
      question.finish(closed);
    }
    final recovery = running.recovery;
    // 回滚暂存消息之前先截取安全片段。队列已转为用户消息，不能随回滚消失。
    final keep = !deleting && (userStop || running.keepRow) && turn.sent
        ? turn.interruptedCopy(reason: '已停止')
        : null;
    if (keep != null) {
      turn.keepInterrupted = true;
    } else if (!deleting && turn.keepInterrupted) {
      unawaited(_saveInterrupted(running, stopped: true));
    } else if (!deleting && recovery != null) {
      unawaited(
        recovery.discard().catchError((Object _) {
          if (mounted) notice('未能清除本次恢复点');
        }),
      );
    }
    turn.finish(success: false);
    if (keep != null) {
      running.target
        ..messages = keep.messages
        ..provider = keep.provider
        ..title = keep.title
        ..pendingTask = null;
      if (!running.temporary) unawaited(_persistSession(running.target));
    }
  }

  void _abortBackground({bool deleting = false}) {
    final running = _background;
    _background = null;
    if (running != null) _cancel(running, deleting: deleting);
  }

  void _invalidateMemory({
    bool cancelBudget = true,
    bool rebuild = false,
    bool includeBackground = true,
    bool keepReviews = false,
    bool preserveSummary = false,
  }) {
    if (!keepReviews) {
      _periodicReviewer?.cancel();
    }
    _memoryEpoch++;
    _queue.pause();
    _abortTurn(
      cancelBudget: cancelBudget,
      rebuild: rebuild,
      preserveSummary: preserveSummary,
    );
    if (includeBackground) _abortBackground();
    providerConsents.clearOnce();
    _rejectConfirmations();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      for (final owner in [_foreground, _background]) {
        final q = owner?.question;
        if (q != null && !DateTime.now().isBefore(q.expires)) q.expire();
      }
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _savingTurn?.waitingAction = null;
      _pauseQueue();
    } else if (state == AppLifecycleState.resumed && _turn == null) {
      unawaited(_sendNext());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _summaries.stopWriting();
    }
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _periodicReviewer?.flush();
    }
    if (state == AppLifecycleState.paused) unawaited(_saveGuide());
    if (state == AppLifecycleState.paused &&
        (_turn != null || _background != null)) {
      // 已发出的一轮在后台继续，回到前台照常显示。只撤销待确认的记忆写入，
      // 并先把问题落盘，系统在后台回收进程时不会连问题带会话一起丢掉。
      _rejectConfirmations();
      if (_foreground case final running?) {
        unawaited(_saveInterrupted(running));
      } else {
        _invalidateMemory(
          includeBackground: false,
          preserveSummary: true,
          keepReviews: true,
        );
      }
      if (_background case final running?) {
        unawaited(_saveInterrupted(running));
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      final kept = _captureRunning();
      _invalidateMemory(
        rebuild: true,
        preserveSummary: state == AppLifecycleState.paused,
        keepReviews: state == AppLifecycleState.paused,
      );
      if (kept != null && mounted) setState(() => _stopped = kept);
    }
  }

  void _rejectConfirmations() {
    for (final message in _confirmations.keys) {
      _cancelWaitingRows(message);
    }
    for (final entry in _expiry.entries) {
      entry.key.reject();
      entry.value.cancel();
    }
    _expiry.clear();
    _confirmations.clear();
    _unresolved.clear();
  }

  void _cancelWaitingRows(Data message) {
    final rows = ProcessStep.read(message);
    if (!rows.any((s) => s.waitingMemory)) return;
    message['processSteps'] = [
      for (final s in rows) (s.waitingMemory ? s.cancelled : s).toJson(),
    ];
  }

  Future<void> _saveInterrupted(
    _PageTurn running, {
    bool stopped = false,
  }) async {
    if (running.temporary || !running.turn.sent) return;
    final copy = running.turn.interruptedCopy(reason: stopped ? '已停止' : null);
    if (copy == null) return;
    running.turn.keepInterrupted = true;
    if (!stopped) copy.pendingTask = running.recovery?.pending;
    await _persistSession(copy);
  }

  /// 本轮被打断时保留问题，和手动停止一样可以重发或修改。
  StoppedTurn? _captureRunning() {
    final running = _turn;
    if (_foreground?.keepRow == true && running?.sent == true) return null;
    if (running == null || !identical(running.target, session)) return null;
    final stopped = running.captureStopped();
    if (stopped?.process case final record?) _processOpen[record] = _runOpen;
    return stopped;
  }

  void _workspaceChanged() {
    if ((livePet != null) != _wantsLivePet) setState(_syncLivePet);
    if (term.id != termId) _invalidateMemory(rebuild: true);
  }

  void _queueConfirmation(Data message, PendingMemoryConfirmation action) {
    final rows = ProcessStep.read(message);
    final pending = [
      for (final (i, s) in rows.indexed)
        if (s.waitingMemory) i,
    ];
    _approvalRows[action] = pending.elementAtOrNull(
      _confirmations[message]?.length ?? 0,
    );
    (_confirmations[message] ??= []).add(action);
    _unresolved[message] = (_unresolved[message] ?? 0) + 1;
    _expiry[action] = Timer(action.expires.difference(DateTime.now()), () {
      if (mounted) _resolveMemory(message, action, null);
    });
  }

  Future<void> _resolveMemory(
    Data message,
    PendingMemoryConfirmation action,
    bool? accept,
  ) async {
    if (_confirmations[message]?.remove(action) != true) return;
    _expiry.remove(action)?.cancel();
    _resolvingMemory++;
    setState(() {});

    // 超时、离开会话或写入失败只关闭操作入口，仍然只允许回查用户的问题。
    void settled({required bool resolved, String? failure}) {
      final remaining = _unresolved[message];
      if (remaining == null || !mounted) return;
      var changed = false;
      if (resolved) {
        if (remaining > 1) {
          _unresolved[message] = remaining - 1;
        } else {
          _unresolved.remove(message);
          changed = message.remove('pendingMemory') == true;
        }
      }
      if (!session.messages.contains(message)) return;
      if (failure != null &&
          (message['toolNames'] as List? ?? const []).any(
            (e) => e == 'update_memory' || e == 'forget_memory',
          )) {
        message['applicationNote'] = ActionReceipts.withMemoryFailure(
          message['applicationNote'] as String?,
        );
        changed = true;
      }
      final i = _approvalRows[action];
      final steps = ProcessStep.read(message);
      if (i != null && i < steps.length && steps[i].waitingMemory) {
        steps[i] = steps[i].withResult(
          status: failure == null ? StepStatus.done : StepStatus.failed,
          reason: failure ?? '',
        );
        setState(() {
          message['processSteps'] = [for (final step in steps) step.toJson()];
        });
        changed = true;
      }
      if (changed && !busy) unawaited(persist());
    }

    try {
      if (accept != true) {
        action.reject();
        settled(
          resolved: accept == false,
          failure: accept == false ? '已拒绝' : '已过期',
        );
        return;
      }
      final epoch = _memoryEpoch;
      try {
        final outcome = await memoryService!.confirm(
          action,
          policy: _buildMemoryPolicy(),
          stillActive: () =>
              mounted &&
              widget.active &&
              term.id == termId &&
              epoch == _memoryEpoch,
        );
        if (!mounted) return;
        notice(outcome.message);
        settled(resolved: outcome.ok, failure: outcome.ok ? null : '更新失败');
        if (outcome.ok) await _refreshMemoryCache();
      } catch (_) {
        settled(resolved: false, failure: '更新失败');
        if (mounted) notice('记忆更新失败');
      }
    } finally {
      _resolvingMemory--;
      if (mounted) {
        setState(() {});
        unawaited(_sendNext());
      }
    }
  }

  bool incognito = false;
  bool cheering = false;
  Timer? cheer;

  bool get docked => widget.dock != null;
  double get _dockOverlap => docked && !typing ? widget.bottomInset : 0;
  late final Future<void> _preferencesReady;
  late final Future<void> _profilesReady;

  Future<void> _openSettings() async {
    if (!aiBuiltinEnabled) return;
    await Future.wait([_preferencesReady, _profilesReady]);
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    if (busy || _preparing) return notice('回复进行中，请稍后再调整设置');
    await configPage();
  }

  @override
  void initState() {
    super.initState();
    _composerMotion = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      reverseDuration: const Duration(milliseconds: 260),
    );
    WidgetsBinding.instance.addObserver(this);
    store.addListener(_workspaceChanged);
    widget.dock?.expansion = _composerMotion;
    widget.dock?._bar = compactBar;
    if (aiBuiltinEnabled) widget.dock?._settings = _openSettings;
    focus.addListener(() {
      if (!focus.hasFocus && typing && docked && !menuOpen && !_photosOpen) {
        sawKeyboard = false;
        setState(() => typing = false);
      } else if (focus.hasFocus && _petStanding && docked && !typing) {
        beginTyping();
      } else if (mounted) {
        setState(() {});
      }
    });
    input.addListener(() {
      if (input.text.isEmpty) _pendingStudy = null;
      if (!input.text.startsWith(_suggestion)) _draftSkill = null;
      if (input.text.isEmpty) _restoredQuestion = null;
      widget.dock?.refresh();
      livePet?.sync(mood, typed: input.text.characters.length);
    });
    live.addListener(_speakAlong);
    _petOpen.addListener(_petOpened);
    _sheet.addListener(_onSheet);
    if (aiBuiltinEnabled) {
      ImageImport.shared.addListener(_takeShared);
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeShared());
    }
    _profilesReady = aiBuiltinEnabled
        ? loadSettings(initial: true)
        : Future.value();
    _preferencesReady = _loadPreferences();
    if (aiBuiltinEnabled) unawaited(_recoverReviews());
    library?.load();
    // 异步迁移旧版明文会话文件（剥离历史记忆协议与引用正文并加密落盘）
    storage.migrateLegacySessions(
      stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
    );
  }

  Future<void> _loadPreferences() async {
    try {
      final p = await storage.prefs();
      if (!mounted) return;
      final disabled = p['disabled_capabilities'];
      if (disabled != null &&
              (disabled is! List || disabled.any((c) => c is! String)) ||
          p['memory_enabled'] != null && p['memory_enabled'] is! bool ||
          p['auto_memory'] != null && p['auto_memory'] is! bool ||
          p['reference_chats'] != null && p['reference_chats'] is! bool ||
          p['periodic_review_turns'] != null &&
              p['periodic_review_turns'] is! num) {
        throw const FormatException('偏好数据无效');
      }
      setState(() {
        capabilityPolicy = AiCapabilityPolicy(
          disabled: AiCapability.parseDisabled(p['disabled_capabilities']),
        );
        // 缺少设置时使用新默认值。损坏的开关不应触发额外付费请求。
        autoCompact =
            !p.containsKey('auto_compact') || p['auto_compact'] == true;
        final threshold = p['auto_compact_threshold'];
        if (threshold is int &&
            threshold >= 25 &&
            threshold <= 95 &&
            threshold % 5 == 0) {
          autoCompactThreshold = threshold;
        }
        if (p['pet'] is String) pet = p['pet'];
        _syncLivePet();
        if (aiBuiltinEnabled) {
          disabledSkills = AiSkill.parseDisabled(p['disabled_skills']);
          memoryEnabled = p['memory_enabled'] != false;
          visualization = p['visualization'] != false;
          autoMemory = p['auto_memory'] == true;
          referenceChats = p['reference_chats'] == true;
          memoryGuideSeen = p['memory_guide_seen'] == true;
          memoryReviewSeen = p['memory_review_seen'] == true;
          if (!memoryGuideSeen) _guidePrefs = p;
          periodicReviewTurns =
              (p['periodic_review_turns'] as num?)?.toInt() ?? 0;
          providerConsents = ProviderConsentStore.fromJson(
            p['provider_consents'],
          );
        }
      });
      _showMemoryGuide();
      if (aiBuiltinEnabled &&
          memoryEnabled &&
          capabilityPolicy.allows(AiCapability.readMemory)) {
        unawaited(_refreshMemoryCache());
      }
    } catch (_) {
      if (!mounted || !aiBuiltinEnabled) return;
      setState(() {
        autoCompact = false;
        memoryEnabled = false;
        autoMemory = false;
        periodicReviewTurns = 0;
        providerConsents = ProviderConsentStore();
        capabilityPolicy = AiCapabilityPolicy(
          disabled: AiCapability.values.toSet(),
        );
        _memoryById.clear();
      });
      notice('权限设置未能读取，本机数据访问已关闭。请在设置中重新检查权限。');
    }
  }

  Future<void> _refreshMemoryCache() async {
    bool allowed() =>
        mounted &&
        aiBuiltinEnabled &&
        !incognito &&
        memoryEnabled &&
        capabilityPolicy.allows(AiCapability.readMemory);
    if (!allowed()) return;
    final epoch = _memoryEpoch;
    try {
      final list = await memory!.load();
      if (epoch != _memoryEpoch || !allowed()) return;
      setState(() {
        _memoryById
          ..clear()
          ..addAll({for (final m in list) m.id: m});
        _restoreNotices();
        for (final changes in savedMemories.values) {
          changes.removeWhere(
            (n) => !n.undone && !_memoryById.containsKey(n.item.id),
          );
        }
      });
    } catch (_) {}
  }

  bool get _reviewIdle =>
      _foreground == null && !_preparing && _background == null;
  Completer<void>? _reviewWait;

  void _wakeReview() {
    if (!_reviewIdle) return;
    _reviewWait?.complete();
    _reviewWait = null;
  }

  Future<void> _awaitDelivery() async {
    if (!mounted || _reviewIdle) return;
    await (_reviewWait ??= Completer<void>()).future;
  }

  Future<void> _recoverReviews() async {
    try {
      await Future.wait([_preferencesReady, _profilesReady]);
      if (!mounted ||
          !memoryReviewSeen ||
          !_buildMemoryPolicy()
              .evaluate(MemoryOperation.periodicReview)
              .isAllowed) {
        return;
      }
      await for (final record in storage.newestEncrypted()) {
        if (!mounted || incognito) return;
        if (record.term != termId ||
            record.reviewJob == null ||
            record.id == session.id) {
          continue;
        }
        _queueReview(record);
      }
    } catch (_) {
      // 解不开的会话没有整理资格，不能为此读取旧明文存档。
    }
  }

  void _queueReview(
    ChatSession target, {
    ModelAdapter? adapter,
    Future<void>? afterSummary,
  }) {
    final reviewer = periodicReviewer;
    final e = endpoint;
    final job = target.reviewJob;
    if (!memoryReviewSeen ||
        reviewer == null ||
        e == null ||
        job == null ||
        job['route'] != ModelAdapter.identity(e)) {
      return;
    }
    final version = storage.versionOf(target.id);
    MemoryPolicy? current() {
      if (!mounted ||
          incognito ||
          endpoint != e ||
          term.id != target.term ||
          (!identical(session, target) &&
              (session.id == target.id ||
                  storage.versionOf(target.id) != version))) {
        return null;
      }
      final policy = _buildMemoryPolicy(reviewSession: target.id);
      return policy.evaluate(MemoryOperation.periodicReview).isAllowed
          ? policy
          : null;
    }

    reviewer.schedule(target.id, () async {
      // 到达闲置线或切走时可能仍在写摘要。等同轮预写结算后，再核对授权和费用。
      if (afterSummary != null) await afterSummary;
      await _awaitDelivery();
      final policy = current();
      if (policy == null ||
          !identical(job, target.reviewJob) ||
          !reviewer.shouldTrigger(target, policy) ||
          (job['after'] as int? ?? 0) > DateTime.now().millisecondsSinceEpoch) {
        return;
      }
      final index = job['answer'];
      if (index is! int ||
          index < target.historyFrom ||
          index >= target.messages.length) {
        return;
      }
      final answer = target.messages[index];
      final metrics = answer['runMetrics'];
      final remaining = PeriodicMemoryReviewer.smallBudget(
        profiles.taskLimits,
        spentMicros: metrics is Map
            ? (metrics['estimatedMicros'] as int? ?? 0)
            : 0,
      );
      if (remaining == null) return;
      try {
        final result = await reviewer.runIfDue(
          session: target,
          endpoint: e,
          policy: policy,
          currentPolicy: current,
          // 重启补审或接着处理下一批时没有前台运行对象，仍沿用同一接口的已确认协议。
          adapter: adapter ?? profiles.adapterFor(e),
          budget: remaining,
          canCommit: () => _reviewIdle,
          waitForIdle: _awaitDelivery,
        );
        await _awaitDelivery();
        if (current() == null ||
            !identical(target.messages.elementAtOrNull(index), answer)) {
          return;
        }
        final delta = result.usage;
        if (metrics is Map && delta.isNotEmpty) {
          for (final entry in delta.entries) {
            metrics[entry.key] = (metrics[entry.key] ?? 0) + entry.value;
          }
          for (final (key, label) in const [
            ('modelRequests', 'reviewRequests'),
            ('inputTokens', 'reviewInputTokens'),
            ('outputTokens', 'reviewOutputTokens'),
            ('reportedTokens', 'reviewTokens'),
          ]) {
            if (delta[key] != null) {
              metrics[label] = (metrics[label] ?? 0) + delta[key]!;
            }
          }
          if (result.unknownRequests > 0) {
            metrics['reviewUnknownRequests'] =
                (metrics['reviewUnknownRequests'] ?? 0) +
                result.unknownRequests;
          }
        }
        DecisionDiagnostics.logMemoryReview(
          requests: delta['modelRequests'] ?? 0,
          totalTokens: result.reportedTokens,
          inputTokens: delta['inputTokens'],
          outputTokens: delta['outputTokens'],
          unknownRequests: result.unknownRequests,
        );
        if (identical(target.reviewJob, job)) {
          if (result.executed && !reviewer.shouldTrigger(target, policy)) {
            target.reviewJob = null;
          } else {
            job.remove('budget');
            if (!result.executed) {
              final failures = ((job['failures'] as int? ?? 0) + 1).clamp(1, 6);
              job['failures'] = failures;
              job['after'] = DateTime.now()
                  .add(Duration(minutes: 5 << (failures - 1)))
                  .millisecondsSinceEpoch;
            }
          }
        }
        if (result.changes.isNotEmpty) {
          setState(() {
            for (final change in result.changes) {
              for (final old in change.merged) {
                _memoryById.remove(old.id);
              }
              _memoryById[change.item.id] = change.item;
            }
            if (identical(session, target)) _restoreNotices();
          });
        }
        // 只写原会话。切走后不在新页面发消息，也不保存尚未提交的新提问。
        await storage.save(target);
        if (result.executed && identical(target.reviewJob, job)) {
          _queueReview(target);
        }
      } finally {
        remaining.cancel();
      }
    });
  }

  void _restoreNotices() {
    if (incognito || !memoryEnabled) return;
    final rows = session.messages;
    for (final item in _memoryById.values) {
      final ev = item.evidence;
      if (item.source != MemorySource.periodic &&
              item.source != MemorySource.explicit ||
          ev == null ||
          ev.sessionId != session.id ||
          !_buildMemoryPolicy().canAccessScope(
            scope: item.scope.name,
            itemWorkspaceId: item.workspaceId,
            itemSessionId: item.sessionId,
          )) {
        continue;
      }
      final id = ev.messageId;
      final i = id != null && id.startsWith('m')
          ? int.tryParse(id.substring(1))
          : null;
      if (i == null ||
          i < session.accessFrom ||
          i + 1 >= rows.length ||
          rows[i]['sentAt'] != ev.timestamp ||
          rows[i].containsKey('continues') ||
          rows[i]['role'] != 'user' ||
          rows[i + 1]['role'] != 'assistant' ||
          ev.quote == null ||
          !(rows[i]['content'] as String).contains(ev.quote!)) {
        continue;
      }
      if (item.revision > 1 && item.undoItems.isEmpty) continue;
      final list = savedMemories[rows[i + 1]] ??= [];
      if (list.any((n) => n.item.id == item.id)) continue;
      list.add(
        SavedMemoryNotice(
          item: item,
          previous: item.undoItems.firstOrNull,
          merged: item.undoItems.skip(1).toList(),
          updatedExisting: item.undoItems.isNotEmpty,
        ),
      );
    }
  }

  MemoryPolicy _buildMemoryPolicy({
    String? providerUrl,
    _PageTurn? owner,
    String? reviewSession,
  }) => MemoryPolicy(
    builtinEnabled: aiBuiltinEnabled,
    incognito: owner?.temporary ?? incognito,
    temporaryPersonalization:
        (owner?.target ?? session).temporaryPersonalization,
    memoryEnabled: memoryEnabled && memoryReviewSeen,
    autoMemory: autoMemory && memoryReviewSeen,
    referenceChats: referenceChats && memoryReviewSeen,
    credentials: profiles.reservedTokens,
    periodicReviewTurns: periodicReviewTurns,
    providerUrl: providerUrl ?? endpoint?.url,
    consents: owner?.consents ?? providerConsents,
    capabilities: capabilityPolicy,
    activeWorkspaceId: owner?.target.term ?? termId,
    activeSessionId: reviewSession ?? owner?.target.id ?? session.id,
    storeReadOnlyProtected: memory?.readOnlyProtected ?? false,
  );

  @override
  void setState(VoidCallback fn) {
    final wasTyping = typing;
    super.setState(fn);
    final dock = widget.dock;
    if (dock != null) {
      if (typing != wasTyping) _moveComposer();
      dock.typing = typing && widget.active;
      dock.refresh();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final glass = LiquidGlassScene.maybeOf(context);
    if (glass == _dockGlass) return;
    _releaseDockGlass();
    _dockGlass = glass?..calm = _onlyPetMoves;
  }

  @override
  void didUpdateWidget(AssistantPage old) {
    super.didUpdateWidget(old);
    if (!old.active && widget.active && aiBuiltinEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _showMemoryGuide();
        _takeShared();
      });
    }
    if (old.dock != widget.dock) {
      old.dock?.expansion = kAlwaysDismissedAnimation;
      old.dock?._bar = null;
      old.dock?._settings = null;
      widget.dock?.expansion = _composerMotion;
      widget.dock?._bar = compactBar;
      if (aiBuiltinEnabled) widget.dock?._settings = _openSettings;
    }
    if (old.store != store) {
      old.store.removeListener(_workspaceChanged);
      store.addListener(_workspaceChanged);
      _invalidateMemory();
    }
    if (old.active && !widget.active) {
      _queue.pause();
      unawaited(_saveGuide());
      _awaitKeyboard?.cancel();
      // 底栏也在监听该动画，切标签构建期间不能通知同级组件重建。
      _composerMotion.stop();
      if (_composerMotion.value > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.active) _composerMotion.reset();
        });
      }
      final kept = _captureRunning();
      _invalidateMemory(preserveSummary: true, keepReviews: true);
      _periodicReviewer?.flush();
      if (kept != null) _stopped = kept;
      focus.unfocus();
      typing = false;
      _menu = null;
      petSpeechTimer?.cancel();
      petSpeech = null;
      widget.dock?.typing = false;
    }
  }

  Future<void> loadSettings({bool initial = false}) async {
    try {
      final p = await AiProfiles.load();
      if (mounted) {
        setState(() {
          if (!initial &&
              (endpoint != p.endpoint ||
                  profiles.webMode != p.webMode ||
                  profiles.useTavily != p.useTavily ||
                  profiles.tavilyKey != p.tavilyKey)) {
            _invalidateMemory();
            usage = null;
          }
          if (profiles.effectiveWindow != p.effectiveWindow) {
            _summaries.cancel();
            usage = null;
          }
          profiles = p;
        });
      }
    } catch (_) {
      notice('无法打开系统密钥存储');
    }
  }

  @override
  void dispose() {
    unawaited(_saveGuide());
    _releaseDockGlass();
    WidgetsBinding.instance.removeObserver(this);
    _awaitKeyboard?.cancel();
    _reviewWait?.complete();
    _reviewWait = null;
    _composerMotion.dispose();
    store.removeListener(_workspaceChanged);
    _invalidateMemory();
    if (widget.dock?._bar == compactBar) {
      widget.dock?.expansion = kAlwaysDismissedAnimation;
      widget.dock?._bar = null;
      widget.dock?._settings = null;
    }
    _drawer?.dispose();
    widget.dock?.push.value = 0;
    widget.dock?.sink.value = 0;
    ownPush.dispose();
    ownSink.dispose();
    cheer?.cancel();
    petSpeechTimer?.cancel();
    _petHush?.cancel();
    _petCalm?.cancel();
    _replayCards?.dispose();
    if (widget.cardStateStore == null) _cardState?.dispose();
    _incognitoCardState?.clearEphemeral();
    _incognitoCardState?.dispose();
    if (widget.studyPlanStore == null) _studyPlans?.dispose();
    _uiRegistry.disposeAll();
    _incognitoUiRegistry?.disposeAll();
    live.dispose();
    ImageImport.shared.removeListener(_takeShared);
    _sheet.dispose();
    _sheetPx.dispose();
    input.dispose();
    focus.dispose();
    livePet?.dispose();
    _petOpen.dispose();
    _showLatest.dispose();
    scroll.dispose();
    super.dispose();
  }

  void notice(String message) {
    _guideVisible = false;
    if (!mounted) return;
    showDockToast(
      context,
      message,
      above: livePet == null ? 0 : LivePetScene.composerHeight + 8,
    );
  }

  void _jumpTo(double target) {
    if (!mounted || !scroll.hasClients) return;
    final clamped = target.clamp(
      scroll.position.minScrollExtent,
      scroll.position.maxScrollExtent,
    );
    if ((clamped - scroll.position.pixels).abs() <= 0.5) return;
    _autoScrolling = true;
    try {
      scroll.jumpTo(clamped);
    } finally {
      _autoScrolling = false;
    }
  }

  void _releasePointer() {
    if (!_pointerDown) return;
    _pointerDown = false;
    if (_manualScrollDir > 0 &&
        scroll.hasClients &&
        scroll.position.extentAfter <= 32) {
      _userDragging = false;
      _pausedFollow = false;
      _preferBottom = true;
    }
    if (!_pausedFollow &&
        !_userDragging &&
        _turn != null &&
        scroll.hasClients &&
        scroll.position.extentAfter > 1) {
      if (_turn!.reply.hasFigureAnchor && !_preferBottom) {
        _followFigure();
      } else {
        bottom();
      }
    }
  }

  bool _onScrollMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    _edgesSoon();
    if (livePet != null &&
        composing &&
        _petOpen.value &&
        _typingAtEnd &&
        !_pointerDown &&
        !_userDragging &&
        metrics.extentAfter > 1) {
      bottom(force: true);
    }
    if (_turn != null &&
        !_pausedFollow &&
        !_pointerDown &&
        !_userDragging &&
        metrics.extentAfter > 1) {
      if (_turn!.reply.hasFigureAnchor && !_preferBottom) {
        _followFigure();
      } else {
        bottom();
      }
    }
    return false;
  }

  bool _onScrollNotification(ScrollNotification event) {
    if (event.metrics.axis != Axis.vertical) return false;
    if (event is UserScrollNotification) {
      if (event.direction == ScrollDirection.forward) {
        _pausedFollow = true;
        _typingAtEnd = false;
        _manualScrollDir = -1;
      } else if (event.direction == ScrollDirection.reverse) {
        _manualScrollDir = 1;
      }
    } else if (event is ScrollStartNotification) {
      if (event.dragDetails != null) _userDragging = true;
    } else if (event is ScrollUpdateNotification) {
      final delta = event.scrollDelta;
      if (!_autoScrolling && delta != null) {
        // 触底回弹和思考区自动收起都会产生负位移，只有用户回看才暂停。
        if (delta < -0.5 &&
            (event.dragDetails != null || _manualScrollDir < 0)) {
          _pausedFollow = true;
          _manualScrollDir = -1;
        } else if (delta > 0.5 &&
            (event.dragDetails != null ||
                _userDragging ||
                _manualScrollDir > 0)) {
          _manualScrollDir = 1;
          if (event.metrics.extentAfter <= 32) {
            _pausedFollow = false;
            _preferBottom = true;
          }
        }
      }
    } else if (event is OverscrollNotification) {
      if (!_autoScrolling &&
          event.overscroll > 0 &&
          event.metrics.extentAfter <= 32) {
        _manualScrollDir = 1;
        _pausedFollow = false;
        _preferBottom = true;
      }
    } else if (event is ScrollEndNotification) {
      _userDragging = false;
      if (_manualScrollDir > 0 && event.metrics.extentAfter <= 32) {
        _pausedFollow = false;
        _preferBottom = true;
      }
      _manualScrollDir = 0;
      if (!_pausedFollow &&
          !_pointerDown &&
          _turn != null &&
          event.metrics.extentAfter > 1) {
        if (_turn!.reply.hasFigureAnchor && !_preferBottom) {
          _followFigure();
        } else {
          bottom();
        }
      }
    }
    _edgesSoon();
    return false;
  }

  // 流式和终态用不同的锚点，避免交接帧挂载两个相同的 GlobalKey。
  // 只显示到第一张图的操作区，保留引入段。用户滚动后不再自动定位。
  void _followFigure() {
    if (_pausedFollow || _pointerDown || _userDragging || !scroll.hasClients) {
      return;
    }
    final start = _figureOffset ??= scroll.offset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _pausedFollow ||
          _pointerDown ||
          _userDragging ||
          !scroll.hasClients ||
          start != _figureOffset) {
        return;
      }
      final position = scroll.position;
      if (position.isScrollingNotifier.value) return;
      final key = _turn == null ? _finishedFigure : _streamFigure;
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final top = viewport.getOffsetToReveal(box, 0).offset;
      final end = viewport.getOffsetToReveal(box, 1).offset;
      final target = math.min(
        position.maxScrollExtent,
        math.min(top - 12, end + _dockOverlap + 28),
      );
      if (target > position.pixels + 1) _jumpTo(target);
    });
  }

  void bottom({bool force = false}) {
    if (!force && (_pausedFollow || _pointerDown || _userDragging)) {
      return;
    }
    if (!force &&
        _turn == null &&
        scroll.hasClients &&
        scroll.position.extentAfter > 120) {
      return;
    }
    if (force) _bottomForce = true;
    if (_bottomScheduled) return;
    _bottomScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final forced = _bottomForce;
      _bottomScheduled = false;
      _bottomForce = false;
      if (!mounted || !scroll.hasClients) return;
      if (!forced && (_pausedFollow || _pointerDown || _userDragging)) return;
      _jumpTo(scroll.position.maxScrollExtent);
      _updateEdges();
    });
  }

  Future<void> persist() async {
    if (incognito) return;
    await _persistSession(session);
  }

  Future<bool> _persistSession(ChatSession target) async {
    try {
      target.sanitize(
        stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
      );
      await storage.save(target);
      return true;
    } catch (_) {
      notice('会话保存失败，请检查可用空间');
      return false;
    }
  }

  void resetContext() {
    _invalidateMemory(includeBackground: false);
    setState(() {
      session.reset();
      _stopped = null;
      usage = null;
      pending.clear();
      checked.clear();
      stamps.clear();
    });
  }

  void switchSession(
    ChatSession next, {
    bool temporary = false,
    bool keepDraft = false,
    bool keepBudget = false,
  }) {
    if (saving) return;
    _petOpen.value = false;
    _petHidden = null;
    livePet?.face = PetFace.calm;
    final normal = !incognito && !temporary;
    final returning = !temporary && _background?.target.id == next.id
        ? _background
        : null;
    final leaving = normal && _turn?.sent == true ? _foreground : null;
    if (leaving != null && _background != null && returning == null) {
      return notice('两个对话都在回复中，请等待其中一个完成或先停止回复');
    }
    _queue.pause();
    // 切走时尚未触发 onSent 的领取还没有成为用户消息，原位归还并暂停。
    for (final item in _queue.items) {
      if (item.state == QueueState.sending && _queue.returnUnsent(item)) {
        unawaited(_saveQueued());
      }
    }
    _editingQueue = null;
    final leavingIncognito = incognito && !(aiBuiltinEnabled && temporary);
    if (leavingIncognito) {
      for (final id in _volatileImages.keys) {
        _imageCache.remove(id);
      }
      _volatileImages.clear();
      _incognitoCardState?.clearEphemeral();
      _incognitoCardState?.dispose();
      _incognitoCardState = null;
      _incognitoUiRegistry?.disposeAll();
      _incognitoUiRegistry = null;
      _temporaryStudies = null;
    }
    if (leaving != null) {
      unawaited(_saveInterrupted(leaving));
      leaving.consents.clearOnce();
      _foreground = null;
      _activeBudget = null;
    }
    _invalidateMemory(
      cancelBudget: !keepBudget,
      // 已分离的普通会话有自己的授权快照，不继承当前页的临时状态。
      includeBackground: false,
      keepReviews: normal,
    );
    if (returning != null) _background = null;
    if (leaving != null) _background = leaving;
    setState(() {
      _foreground = returning;
      if (returning != null) _activeBudget = returning.turn.run.budget;
      session = returning?.target ?? next;
      live.value = returning?.turn.run.view ?? const AgentRunView();
      _runOpen = null;
      _stopped = null;
      _pausedFollow = false;
      _preferBottom = false;
      _figureOffset = null;
      _pointerDown = false;
      _userDragging = false;
      _manualScrollDir = 0;
      incognito = aiBuiltinEnabled && temporary;
      if (incognito) _saveFiles = false;
      usage = null;
      if (!keepDraft) {
        input.clear();
        _items.clear();
        _saveFiles = false;
        _photosOpen = false;
      }
      undo = null;
      pending.clear();
      checked.clear();
      stamps.clear();
      opened.clear();
      _answers.clear();
      savedMemories.clear();
      _chatTitles.clear();
      _restoreNotices();
    });
    if (normal) {
      if (next.reviewJob != null) _queueReview(next);
      _periodicReviewer?.flush();
    }
    bottom(force: true);
  }

  /// 键盘打开程度：0 在底栏下沿或更低，1 到达记住的键盘高度。
  double _keyboardProgress(double keyboard) {
    final from = math.max(0.0, widget.bottomInset - GugaDock.height);
    final to = _keyboardMemory;
    if (to <= from + 1) return keyboard > from ? 1 : 0;
    return ((keyboard - from) / (to - from)).clamp(0.0, 1.0);
  }

  /// 键盘逐帧变化时，输入卡轮廓跟着键盘走，不再与固定时长的动画错位。
  /// 底栏也在监听 dock.expansion，所以在这里而不是 build 里改控制器。
  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || !docked || !widget.active) return;
    final view = View.of(context);
    final keyboard = view.viewInsets.bottom / view.devicePixelRatio;
    final jump = (keyboard - _lastKeyboard).abs();
    _lastKeyboard = keyboard;
    // 还没量到键盘、抽屉或菜单开着、减弱动态、一帧跳了大半段（不逐帧上报的输入法）：
    // 交给固定时长的动画。
    if (_keyboardMemory <= 120 ||
        jump > _keyboardMemory * .6 ||
        _photosOpen ||
        menuOpen ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    final p = _keyboardProgress(keyboard);
    if (typing) {
      // 键盘一动就接管，只进不退，输入法回弹不会让卡片来回抖。
      _composerMotion.stop();
      _composerMotion.value = math.max(_composerMotion.value, p);
    } else if (_awaitKeyboard?.isActive == true) {
      // 收回时随键盘一起收窄，落到底栏下沿就收拢。
      _composerMotion.stop();
      _composerMotion.value = math.min(_composerMotion.value, p);
      if (p == 0) _foldComposer();
    }
  }

  void _moveComposer() {
    _awaitKeyboard?.cancel();
    if (!widget.active || MediaQuery.disableAnimationsOf(context)) {
      _composerMotion.value = typing && widget.active ? 1 : 0;
    } else if (typing) {
      // 键盘开始逐帧上报后由 didChangeMetrics 接管；外接键盘时这段动画照常跑完。
      _composerMotion.animateTo(1, curve: Curves.easeInOut);
    } else {
      final view = View.of(context);
      if (view.viewInsets.bottom / view.devicePixelRatio > widget.bottomInset) {
        // 点空白处会先失焦。输入卡随键盘下降逐帧收窄（didChangeMetrics），
        // 这里的计时只兜底：切到其他输入框时键盘可能一直显示，仍要结束这次过渡。
        _awaitKeyboard = Timer(
          const Duration(milliseconds: 600),
          _foldComposer,
        );
      } else {
        _foldComposer();
      }
    }
  }

  Future<void> _foldComposer() async {
    _awaitKeyboard?.cancel();
    _awaitKeyboard = null;
    if (!mounted || typing || !docked) return;
    await _composerMotion.animateBack(0, curve: const Cubic(.25, .08, .38, 1));
    if (mounted && !typing) setState(() => _compactLocked = null);
  }

  void beginTyping() {
    if (docked && !widget.active) return;
    dismissPetSpeech();
    _typingAtEnd = !scroll.hasClients || scroll.position.extentAfter <= 30;
    sawKeyboard = false;
    livePet?.face = PetFace.calm;
    setState(() {
      typing = true;
      if (_turn == null) _petHidden = _petLast;
    });
    // 输入框尚未挂载时，FocusNode 会在挂载时兑现这次请求。
    focus.requestFocus();
  }

  void endTyping() {
    sawKeyboard = false;
    if (focus.hasFocus) focus.unfocus();
    if (typing && docked && !menuOpen && !_photosOpen) {
      setState(() => typing = false);
    }
  }

  void toggleMenu(_ComposerMenu menu) {
    if (busy) return;
    ContextMenuController.removeAny();
    if (_menu == menu) return closeMenu();
    dismissPetSpeech();
    setState(() => _menu = menu);
  }

  void closeMenu() {
    if (!menuOpen) return;
    setState(() {
      _menu = null;
      if (docked && !focus.hasFocus) {
        sawKeyboard = false;
        typing = false;
      }
    });
  }

  void parse(
    Data m,
    int revision,
    TurnAccess decision, {
    bool expired = false,
    List<AiChange>? verified,
  }) {
    if (m['externalTool'] == true ||
        m['webSources'] != null ||
        m['story'] == true) {
      return;
    }
    final raw = changePayload(m['content']);
    if (raw == null) {
      if (RegExp(r'```json\s*\{\s*"(courses|exams)"').hasMatch(m['content'])) {
        m['error'] = '变更代码不完整，请重新生成';
      }
      return;
    }
    try {
      // 仅外部粘贴在此解析，内置回答复用交付前校验过的对象。
      final items = verified ?? parseAiReply(raw, term);
      if (items.isEmpty ||
          !items.every(
            (c) => capabilityPolicy.allowsChange(c, decision.changeKinds),
          )) {
        m['error'] = '变更超出本轮权限范围，未生成课表变更。';
        return;
      }
      m['status'] = pendingOperationStatus;
      if (expired) return;
      pending[m] = items;
      final external =
          verified == null ||
          m['webInContext'] == true ||
          m['externalContent'] == true;
      checked[m] = items.where((c) => !external || !c.deleting).toSet();
      stamps[m] = revision;
    } on FormatException catch (e) {
      m['error'] = e.message;
    }
  }

  Future<void> apply(Data m) async {
    final items = checked[m];
    if (!mounted ||
        !widget.active ||
        busy ||
        incognito ||
        !pending.containsKey(m) ||
        items == null ||
        items.isEmpty ||
        stamps[m] != store.revision ||
        term.id != termId) {
      return;
    }
    if (!items.every(
      (c) =>
          pending[m]!.contains(c) &&
          capabilityPolicy.allowsKind(ChangeKind.of(c)),
    )) {
      return notice('课表变更权限已变化，请重新提出请求');
    }
    final before = term;
    setState(() => saving = true);
    try {
      await store.change(
        (b) {
          for (final c in items) {
            c.applyTo(b.active);
          }
        },
        expected: stamps[m],
        canCommit: () =>
            mounted &&
            widget.active &&
            !incognito &&
            term.id == termId &&
            pending.containsKey(m) &&
            items.every((c) => capabilityPolicy.allowsKind(ChangeKind.of(c))),
      );
      undo = (message: m, before: before, revision: store.revision);
      m['status'] = '已应用 ${items.length} 项';
      m['applied'] = [
        for (final (title, detail, tag) in items.map(
          (c) => describeChange(c, before),
        ))
          '${tag ?? '新增'} · $title  $detail',
      ];
      pending.remove(m);
      if (!incognito && !await _persistSession(session)) _pauseQueue();
    } catch (_) {
      notice('未保存，课表可能已变化或调整有冲突');
    } finally {
      if (mounted) {
        setState(() => saving = false);
        unawaited(_sendNext());
      }
    }
  }

  static const _askLifetime = Duration(minutes: 5);

  bool _canAnswer(_PageTurn owner, _TurnQuestion q) =>
      mounted &&
      widget.active &&
      identical(owner, _foreground) &&
      identical(session, owner.target) &&
      session.id == q.sessionId &&
      owner.turn.run.runId == q.runId &&
      owner.question?.callId == q.callId &&
      identical(owner.question, q) &&
      !q.result.isCompleted &&
      owner.turn.active() &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<AskResult> _askUser(
    _PageTurn owner,
    String id,
    AskRequest request,
  ) async {
    final turn = owner.turn;
    final q = _TurnQuestion(owner, id, request);
    owner.question = q;
    // 卡片属于本轮，切走不影响等待。仅提交动作需要原会话在前台。
    if (!turn.active()) {
      owner.question = null;
      return request.end(AskStatus.unavailable);
    }
    // 没有现场调用就不能再提交，进程重启只显示只读卡。
    owner.target.recordQuestion(q.runId, request.end(AskStatus.expired));
    unawaited(_saveInterrupted(owner));
    turn.reply.stage('等你回答');
    if (identical(owner, _foreground)) {
      setState(() => _pausedFollow = false);
      bottom(force: true);
    }
    final timer = Timer(QuestionCard.lifetime, q.expire);
    unawaited(turn.run.budget.whenCancelled.then((_) => q.expire()));
    try {
      final result = await q.result.future;
      if (turn.active() && identical(owner.question, q)) {
        owner.target.recordQuestion(q.runId, result);
        unawaited(_saveInterrupted(owner));
      }
      return result;
    } finally {
      timer.cancel();
      if (identical(owner.question, q)) owner.question = null;
      if (mounted && identical(owner, _foreground)) setState(() {});
    }
  }

  /// 在回答中等用户点头。没回应、已停止都返回 null，不算同意。
  Future<Object?> _askInTurn(_PageTurn owner, _TurnAsk ask) async {
    final run = owner.turn.run;
    owner.ask.value = ask;
    if (mounted) setState(() {});
    run.requestApproval('action');
    owner.turn.reply.stage('等你确认');
    if (identical(owner, _foreground)) {
      HapticFeedback.mediumImpact();
      _pausedFollow = false;
      bottom(force: true);
    }
    final timer = Timer(_askLifetime, () => ask.answer(null));
    unawaited(run.budget.whenCancelled.then((_) => ask.answer(null)));
    try {
      final value = await run.budget.hold(() => ask._answer.future);
      run.resolveApproval('action', value != null && value != false);
      return owner.turn.active() ? value : null;
    } finally {
      timer.cancel();
      owner.ask.value = null;
      if (mounted) setState(() {});
    }
  }

  AgentActions _actionsFor(
    _PageTurn owner,
    LocalTerm Function() read,
    bool Function() external,
    bool attachment,
  ) {
    final initial = read();
    bool eligible() =>
        !owner.temporary && owner.turn.active() && term.id == initial.id;
    bool current() =>
        eligible() &&
        !incognito &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        identical(owner, _foreground);
    return AgentActions(
      read: read,
      confirmChanges: (items) async {
        ChangeReceipt none(ActionReply reply) =>
            (reply: reply, applied: const [], term: read());
        if (!eligible() ||
            !items.every(
              (c) => capabilityPolicy.allowsKind(ChangeKind.of(c)),
            )) {
          return none(ActionReply.unanswered);
        }
        final ask = _TurnAsk.changes(
          items,
          store.revision,
          owner.turn.sources.hasWeb,
          attachment,
          owner.turn.sources.hasWeb || external(),
        );
        try {
          final answer = await _askInTurn(owner, ask);
          if (answer == false) return none(ActionReply.declined);
          if (answer != true) return none(ActionReply.unanswered);
          final applied = [
            for (final item in items)
              if (ask.chosen.contains(item) &&
                  capabilityPolicy.allowsKind(ChangeKind.of(item)))
                item,
          ];
          if (applied.isEmpty) return none(ActionReply.declined);
          if (!current()) return none(ActionReply.failed);
          final before = read();
          await store.change(
            (b) {
              for (final item in applied) {
                item.applyTo(b.active);
              }
            },
            expected: ask.revision,
            canCommit: () =>
                current() &&
                applied.every(
                  (c) => capabilityPolicy.allowsKind(ChangeKind.of(c)),
                ),
          );
          owner
            ..before ??= before
            ..revision = store.revision
            ..written.addAll([
              for (final (title, detail, tag) in applied.map(
                (c) => describeChange(c, before),
              ))
                '${tag ?? '新增'} · $title  $detail',
            ]);
          owner.turn.committedChanges = owner.written.length;
          owner.turn.committedDetails
            ..clear()
            ..addAll(owner.written)
            ..addAll(owner.saved);
          return (reply: ActionReply.applied, applied: applied, term: read());
        } catch (error, stack) {
          ErrorLog.instance.report(
            ErrorKind.ai,
            error,
            stack,
            title: '改课表没成功',
            message: '确认后没能写入课表',
          );
          return none(ActionReply.failed);
        }
      },
      plans: studyPlans == null ? null : () => studyPlans!.plansFor(initial.id),
      confirmPlan: studyPlans == null
          ? null
          : (plan) async {
              bool authorized() =>
                  current() && capabilityPolicy.allowsTool('find_free_time');
              if (!eligible() ||
                  !capabilityPolicy.allowsTool('find_free_time')) {
                return (reply: ActionReply.failed, plan: null);
              }
              final old = studyPlans!.byId(plan.id);
              final confirmation = PlanConfirmation(
                workspace: store,
                initial: plan,
                allowSave: true,
                current: authorized,
              );
              final answer = await _askInTurn(
                owner,
                _TurnAsk.plan(plan, attachment),
              );
              if (answer == false) {
                return (reply: ActionReply.declined, plan: null);
              }
              if (answer is! StudyPlan) {
                return (reply: ActionReply.unanswered, plan: null);
              }
              try {
                if (old != null) {
                  // 改已有的计划。等待期间在侧栏改过就作废，不覆盖用户刚做的事。
                  final latest = studyPlans!.byId(plan.id);
                  if (!current() ||
                      latest == null ||
                      latest.updatedAt != old.updatedAt) {
                    return (reply: ActionReply.failed, plan: null);
                  }
                  final next = answer.copyWith(revisionSummary: '和咕嘎对话时调整');
                  await studyPlans!.replaceConfirmed(
                    old,
                    next,
                    canCommit: () =>
                        confirmation.active &&
                        detectStudyPlanConflicts(next, read()).isEmpty,
                  );
                  owner.saved.add('复习计划「${next.title}」已改好，在侧栏可以查看。');
                  owner.turn.committedDetails.add(owner.saved.last);
                  owner.turn.committedPlans = owner.saved.length;
                  return (reply: ActionReply.applied, plan: next);
                }
                await confirmation.confirm(answer, studyPlans!);
                owner.saved.add('复习计划「${plan.title}」已保存，在侧栏可以查看。');
                owner.turn.committedDetails.add(owner.saved.last);
                owner.turn.committedPlans = owner.saved.length;
                return (
                  reply: ActionReply.applied,
                  plan: studyPlans!.byId(plan.id) ?? answer,
                );
              } catch (error, stack) {
                ErrorLog.instance.report(
                  ErrorKind.ai,
                  error,
                  stack,
                  title: '排计划没成功',
                  message: '确认后没能保存复习计划',
                );
                return (reply: ActionReply.failed, plan: null);
              }
            },
    );
  }

  /// 把本轮已经写入的修改记到这条回答上，可以一次撤销。
  void _recordWrites(_PageTurn owner, Data? message) {
    final before = owner.before;
    if (before == null || message == null) return;
    owner.before = null;
    if (pending.containsKey(message)) return;
    message
      ..['status'] = '已应用 ${owner.written.length} 项'
      ..['applied'] = [...owner.written];
    if (store.revision == owner.revision && term.id == before.id) {
      undo = (message: message, before: before, revision: owner.revision);
    }
  }

  Future<void> ignore(Data m) async {
    setState(() {
      pending.remove(m);
      m['status'] = '已忽略';
    });
    if (incognito || await _persistSession(session)) {
      unawaited(_sendNext());
    } else if (mounted) {
      _pauseQueue();
    }
  }

  Future<void> revert() async {
    final last = undo;
    if (last == null || busy || term.id != termId) return;
    setState(() => saving = true);
    try {
      await store.change((b) {
        b.tables[b.tables.indexOf(b.active)] = last.before;
      }, expected: last.revision);
      last.message['status'] = '已撤销';
      undo = null;
      await persist();
    } catch (_) {
      notice('课表已变化，无法撤销');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  bool _canAddAttachment() {
    if (!mounted || busy) return false;
    if (_remainingAttachments > 0) return true;
    notice('最多添加 $_attachmentLimit 个附件，请先移除一个');
    return false;
  }

  void attach() {
    if (_photosOpen) {
      final drawer = _drawerKey.currentState;
      drawer == null ? _closePhotos() : drawer.close();
      return;
    }
    if (_canAddAttachment()) toggleMenu(_ComposerMenu.attachments);
  }

  Widget attachmentMenu() => AiMenuPanel<_AttachmentSource>(
    key: const ValueKey('guga-attachment-menu'),
    title: !external && _shown.isEmpty
        ? '工具与附件'
        : _shown.isEmpty
        ? '最多 $_attachmentLimit 个附件'
        : '还可添加 $_remainingAttachments 个附件',
    onSelected: pickAttachment,
    entries: [
      if (!external) ...[
        const AiMenuEntry(
          _AttachmentSource.camera,
          '相机',
          Icons.photo_camera_outlined,
        ),
        const AiMenuEntry(
          _AttachmentSource.photos,
          '照片',
          Icons.photo_outlined,
          trailing: '单图限 4 MB',
        ),
        null,
      ],
      AiMenuEntry(
        _AttachmentSource.files,
        '文件',
        Icons.insert_drive_file_outlined,
        trailing: external ? '仅限文本' : '文档 8 MB · 图片 4 MB',
      ),
      if (!external && library != null)
        const AiMenuEntry(
          _AttachmentSource.library,
          '资料库',
          Icons.folder_open_rounded,
        ),
    ],
  );

  Future<void> pickAttachment(_AttachmentSource source) async {
    closeMenu();
    if (!_canAddAttachment()) return;
    try {
      if (source == _AttachmentSource.files) return await attachFiles();
      if (source == _AttachmentSource.library) return await pickFromLibrary();
      if (source == _AttachmentSource.photos && aiBuiltinEnabled) {
        return _openPhotos();
      }
      await _pickSystemImages(source == _AttachmentSource.camera);
    } catch (_) {
      notice('无法读取图片');
    }
  }

  /// 系统相机或系统选图器。抽屉里的「拍照」和无相册权限时走这里。
  Future<void> _pickSystemImages(bool camera) async {
    try {
      final picker = photoPicker();
      final shots = camera
          ? [
              ?await picker.pickImage(
                source: ImageSource.camera,
                maxWidth: 2048,
                maxHeight: 2048,
                imageQuality: 85,
              ),
            ]
          : await picker.pickMultiImage(
              maxWidth: 2048,
              maxHeight: 2048,
              imageQuality: 85,
              limit: _remainingAttachments,
            );
      for (final x in shots) {
        if (!_canAddAttachment()) return;
        final bytes = await x.readAsBytes();
        if (!_canAddAttachment()) return;
        final ext = x.name.split('.').last.toLowerCase();
        final mime = switch (ext) {
          'png' => 'png',
          'webp' => 'webp',
          _ => 'jpeg',
        };
        if (bytes.length > 4 * 1024 * 1024) {
          notice('单张图片不能超过 4 MB');
          break;
        }
        await _addReady((
          name: x.name,
          image: bytes,
          mime: mime,
          content: null,
          view: null,
        ));
      }
    } on PlatformException catch (e) {
      notice(
        e.code.contains('access_denied')
            ? '没有${camera ? '相机' : '照片'}权限，请到系统设置里允许'
            : '无法读取图片',
      );
    } catch (_) {
      notice('无法读取图片');
    }
  }

  /// 粘贴或分享进来的图：先占位转圈，原生端压缩好再就绪。
  void _importImages({List<String> tokens = const [], Uint8List? raw}) {
    if (!mounted) return;
    if (external || endpoint == null) {
      notice('内置 AI 可用时才能发送图片');
      return;
    }
    final count = raw != null ? 1 : tokens.length;
    final room = _remainingAttachments;
    if (room <= 0) {
      notice('最多添加 $_attachmentLimit 个附件，请先移除一个');
      return;
    }
    if (count > room) notice('最多添加 $_attachmentLimit 个附件，只加入前 $room 张');
    final added = [
      if (raw != null)
        ComposerItem(
          key: const Uuid().v4(),
          raw: raw,
          state: AttachmentState.working,
        )
      else
        for (final t in tokens.take(room))
          ComposerItem(
            key: const Uuid().v4(),
            source: t,
            state: AttachmentState.working,
          ),
    ];
    if (added.isEmpty) return;
    setState(() {
      _items.addAll(added);
      typing = true;
    });
    for (final item in added) {
      _process(item);
    }
  }

  Future<void> _pasteImage() async {
    if (!_canAddAttachment()) return;
    final token = await ImageImport.clipboardImage();
    if (!mounted) return;
    if (token == null) {
      notice('剪贴板里没有图片');
      return;
    }
    _importImages(tokens: [token]);
  }

  Future<void> _takeShared() async {
    if (!mounted || !widget.active || !aiBuiltinEnabled) return;
    // 收图只需知道是否有可用接口。会话偏好在发送时再等，避免阻塞冷启动预览。
    await _profilesReady;
    if (!mounted || !widget.active) return;
    final tokens = ImageImport.take();
    if (tokens.isEmpty) return;
    if (_turn != null || saving) {
      notice('等这轮回复结束后再发送分享的图片');
    }
    _importImages(tokens: tokens);
  }

  /// 读出图片尺寸并分配本机编号，发送后按编号加密保存。
  Future<void> _addReady(ChatAttachment file) async {
    var value = file;
    if (file.image case final bytes?) {
      var w = 0, h = 0;
      try {
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        final d = await ui.ImageDescriptor.encoded(buffer);
        w = d.width;
        h = d.height;
        d.dispose();
        buffer.dispose();
      } catch (_) {}
      value = (
        name: file.name,
        image: bytes,
        mime: file.mime,
        content: file.content,
        view: w > 0 && h > 0
            ? (id: const Uuid().v4(), width: w, height: h)
            : null,
      );
    }
    if (!mounted || _remainingAttachments <= 0) return;
    setState(
      () => _items.add(ComposerItem.ready(value, key: const Uuid().v4())),
    );
  }

  // ───────────────────────── 选图抽屉 ─────────────────────────

  double _drawerHeight(double height, double safeBottom) {
    final fallback = 280 + safeBottom;
    final h = _keyboardMemory > 120 ? _keyboardMemory : fallback;
    return h.clamp(240.0, math.max(240.0, height * .55));
  }

  void _openPhotos() {
    if (_photosOpen || !mounted) return;
    final view = View.of(context);
    final keyboard = view.viewInsets.bottom / view.devicePixelRatio;
    dismissPetSpeech();
    sawKeyboard = false;
    setState(() {
      _photosOpen = true;
      _photosYield = false;
      _photosInstant = keyboard > 120;
      typing = true;
      _menu = null;
    });
    if (focus.hasFocus) focus.unfocus();
    // 有键盘时抽屉直接挂载到半屏位置，不经过动画，控制器不会发出首个高度通知。
    if (_photosInstant) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _photosOpen) _onSheet();
      });
    }
  }

  void _closePhotos() {
    if (!_photosOpen || !mounted) return;
    final yielded = _photosYield;
    setState(() {
      _photosOpen = false;
      _photosYield = false;
      // 换成键盘时留在输入状态；直接关掉抽屉则回到底栏。
      if (docked &&
          !yielded &&
          !focus.hasFocus &&
          (_petStanding || input.text.isEmpty)) {
        typing = _items.isNotEmpty && !_petStanding;
      }
    });
    _sheetPx.value = 0;
  }

  /// 点输入框换成键盘：抽屉先留着垫底，键盘升到同样高度再撤，输入框不跳。
  void _yieldPhotos() {
    if (!_photosOpen || _photosYield) return;
    setState(() => _photosYield = true);
    Timer(const Duration(milliseconds: 700), () {
      if (mounted && _photosYield) _closePhotos();
    });
  }

  void _onSheet() {
    if (!_sheet.isAttached) return;
    _sheetPx.value = _sheet.size * _sheetSpace;
  }

  bool _togglePhoto(PhotoItem photo, Uint8List? thumb, Rect? from) {
    final existing = _items
        .where((i) => !i.leaving && i.photo?.id == photo.id)
        .firstOrNull;
    if (existing != null) {
      _removeItem(existing);
      return true;
    }
    if (_remainingAttachments <= 0) return false;
    final item = ComposerItem(
      key: const Uuid().v4(),
      photo: photo,
      thumb: thumb,
      state: AttachmentState.working,
    );
    setState(() => _items.add(item));
    if (from != null) _fly(item, from);
    _process(item);
    return true;
  }

  Future<void> _process(ComposerItem item) async {
    if (!item.encoded) return;
    final photo = item.photo;
    final generation = ++item.generation;
    final original = _originalImages;
    if (item.state != AttachmentState.working) {
      setState(() => item.state = AttachmentState.working);
    }
    if (photo != null) item.thumb ??= await _thumbs.of(photo);
    ({Uint8List bytes, int width, int height})? out;
    try {
      out = photo != null
          ? await exportPhoto(_photoLibrary, photo, original: original)
          : await ImageImport.read(
              token: item.source,
              bytes: item.raw,
              original: original,
            );
    } catch (_) {
      out = null;
    }
    if (!mounted ||
        generation != item.generation ||
        item.leaving ||
        !_items.contains(item)) {
      return;
    }
    setState(() {
      if (out == null) {
        item.state = AttachmentState.failed;
        return;
      }
      item.thumb ??= out.bytes;
      item.data = (
        name: 'IMG_${item.key.substring(0, 8)}.jpg',
        image: out.bytes,
        mime: 'jpeg',
        content: null,
        view: (id: const Uuid().v4(), width: out.width, height: out.height),
      );
      item.state = AttachmentState.ready;
    });
  }

  void _setOriginal(bool value) {
    setState(() => _originalImages = value);
    for (final item in _shown) {
      if (item.encoded) {
        item.data = null;
        item.state = AttachmentState.working;
        _process(item);
      }
    }
    notice(value ? '原图：长边最大 4096，体积更大' : '已改回压缩发送');
  }

  void _removeItem(ComposerItem item) {
    if (item.leaving) return;
    HapticFeedback.selectionClick();
    setState(() => item.leaving = true);
    final calm = MediaQuery.disableAnimationsOf(context);
    Timer(Duration(milliseconds: calm ? 0 : 170), () {
      if (mounted) setState(() => _items.remove(item));
    });
  }

  void _reorderItems(int from, int to) {
    final shown = _shown;
    if (from < 0 || from >= shown.length || to < 0 || to >= shown.length) {
      return;
    }
    setState(() {
      final moved = shown.removeAt(from);
      shown.insert(to, moved);
      _items
        ..removeWhere((i) => !i.leaving)
        ..addAll(shown);
    });
  }

  void _openItem(ComposerItem item) {
    final images = [
      for (final i in _shown)
        if (i.image) i,
    ];
    final start = images.indexOf(item);
    if (start < 0) return;
    ImageViewer.show(
      context,
      images: [for (final i in images) Future.value(i.data?.image ?? i.thumb)],
      start: start,
      onRemove: (index) {
        if (index < images.length) _removeItem(images[index]);
      },
    );
  }

  /// 选中的图从格子飞进输入框，落地前目标位置先隐藏。
  void _fly(ComposerItem item, Rect from) {
    final thumb = item.thumb;
    final overlay = Overlay.maybeOf(context);
    if (thumb == null || overlay == null) return;
    setState(() => item.flying = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = item.anchor.currentContext?.findRenderObject() as RenderBox?;
      if (!mounted || box == null || !box.attached) {
        if (mounted) setState(() => item.flying = false);
        return;
      }
      final to = box.localToGlobal(Offset.zero) & box.size;
      final c = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 300),
      );
      final curve = CurvedAnimation(
        parent: c,
        curve: const Cubic(.3, .8, .3, 1),
      );
      late final OverlayEntry entry;
      entry = OverlayEntry(
        builder: (_) => AnimatedBuilder(
          animation: curve,
          builder: (_, _) {
            final r = Rect.lerp(from, to, curve.value)!;
            return Positioned.fromRect(
              rect: r,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4 + 11 * curve.value),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x40000000),
                        blurRadius: 22,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4 + 11 * curve.value),
                    child: Image.memory(thumb, fit: BoxFit.cover),
                  ),
                ),
              ),
            );
          },
        ),
      );
      overlay.insert(entry);
      c.forward().whenComplete(() {
        entry.remove();
        c.dispose();
        if (mounted) setState(() => item.flying = false);
      });
    });
  }

  /// 发出时把图片按编号存下，气泡和查看器随后按编号读取。
  void _keepImages(List<ChatAttachment> sent) {
    for (final f in sent) {
      final view = f.view, bytes = f.image;
      if (view == null || bytes == null) continue;
      // 重发沿用原编号，本机已有就不再写一遍。
      if (_imageCache.containsKey(view.id)) continue;
      _imageCache[view.id] = Future.value(bytes);
      if (incognito) {
        _volatileImages[view.id] = bytes;
      } else {
        unawaited(
          storage.saveImage(view.id, bytes).catchError((Object _) {
            if (mounted) notice('图片未能保存到本机');
          }),
        );
      }
    }
  }

  /// 编辑或重发时读回原图，沿用原编号，不重复保存。读不到的跳过。
  Future<List<ChatAttachment>> _restoreImages(List<ChatImageRef> refs) async {
    final out = <ChatAttachment>[];
    final temporary = incognito;
    for (final ref in refs) {
      // 气泡的显示缓存可能比本机文件活得更久，重发前重新核对。
      final bytes = temporary
          ? _volatileImages[ref.id]
          : await storage.readImage(ref.id);
      if (bytes == null || bytes.isEmpty) continue;
      out.add((
        name: 'IMG_${out.length + 1}.jpg',
        image: bytes,
        mime: _sniffMime(bytes),
        content: null,
        view: ref,
      ));
    }
    return out;
  }

  static String _sniffMime(Uint8List b) {
    if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50) return 'png';
    if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42) {
      return 'webp';
    }
    return 'jpeg';
  }

  Future<Uint8List?> _image(String id) => _imageCache.putIfAbsent(
    id,
    () => _volatileImages.containsKey(id)
        ? Future.value(_volatileImages[id])
        : storage.readImage(id),
  );

  Future<void> attachFiles() async {
    final before = session;
    final provider = endpoint;
    try {
      await pickChatFiles(
        external: external,
        remaining: _remainingAttachments,
        active: () =>
            _canAddAttachment() &&
            identical(session, before) &&
            widget.active &&
            endpoint == provider,
        onFile: (file) => unawaited(_addReady(file)),
        notice: notice,
      );
    } catch (_) {
      if (mounted && identical(session, before)) notice('无法读取附件，请检查文件和权限');
    }
  }

  Future<void> _restoreInput(Data source) async {
    if (source.containsKey('continues')) return;
    if (source['role'] != 'user' || busy || _requestBlocked) return;
    if (input.text.isNotEmpty || _items.isNotEmpty) {
      return notice('请先处理输入框里的草稿');
    }
    final owner = _memoryEpoch;
    final refs = messageImages(source);
    final images = await _restoreImages(refs.take(_attachmentLimit).toList());
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        busy ||
        _requestBlocked ||
        input.text.isNotEmpty ||
        _items.isNotEmpty) {
      return;
    }
    final text = originalInput(source);
    if (source['hasImages'] == true && images.isEmpty) {
      notice('原图已不在本机，请重新添加图片');
    } else if (images.length < refs.length) {
      notice('部分原图无法恢复，已添加 ${images.length} 张图片');
    }
    input.text = text;
    _restoredQuestion = source;
    _items.addAll(
      images.map((f) => ComposerItem.ready(f, key: const Uuid().v4())),
    );
    beginTyping();
  }

  Future<void> editMessage(int index) => _rewriteMessage(index, ask: true);

  /// 原样重发这条消息（连同本机还在的原图），替换它之后的对话。
  Future<void> resendMessage(int index) => _rewriteMessage(index, ask: false);

  Future<void> _rewriteMessage(int index, {required bool ask}) async {
    final owner = _memoryEpoch;
    // 读图也会等写队列。先核对本次保存，再读取原图和复制最新的待发队列。
    if (_savingTurn case final save?) {
      if (!await _waitForTurnSave(save)) return;
    }
    await Future.wait([_preferencesReady, _profilesReady]);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        saving ||
        (_requestBlocked && _turn == null) ||
        external ||
        index < 0 ||
        index >= session.messages.length) {
      return;
    }
    closeMenu();
    endTyping();
    final before = session;
    final source = before.messages[index];
    if (source.containsKey('continues')) return;
    final current = endpoint;
    final refs = messageImages(source);
    final images = await _restoreImages(refs);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        session != before) {
      return;
    }
    final original = originalInput(source);
    final String? text;
    if (ask) {
      text = await editMessageDialog(
        context,
        original: original,
        temporary: incognito,
        hasImages: source['hasImages'] == true,
        images: images.length,
        missingImages: refs.length - images.length,
      );
    } else {
      if (source['hasImages'] == true && images.isEmpty) {
        if (mergedAttachments(source) || original.trim().isEmpty) {
          return notice('原图已不在本机，请重新添加图片');
        }
        notice('原图已不在本机，仅重发文字');
      } else if (images.length < refs.length) {
        notice('部分原图已不在本机，将重发剩余 ${images.length} 张图片');
      }
      text = original;
    }
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        text == null ||
        saving ||
        (_requestBlocked && _turn == null) ||
        session != before ||
        current != endpoint ||
        session.messages.elementAtOrNull(index) != source) {
      return;
    }
    final target = session.forkBefore(index, inPlace: true);
    final reply = session.messages.elementAtOrNull(index + 1);
    final edit = MessageEdit.fromMessage(
      target,
      source,
      text: text,
      // 旧版单次搜索没有独立标记。
      storedSearch:
          source['webQuery'] == true &&
          reply?['agentSearch'] != true &&
          reply?['webQuery'] != true &&
          reply?['webSources'] is List,
    ).withImages(images);
    if (_turn != null) _abortTurn(rebuild: true);
    await request(edit: edit);
  }

  void stop() {
    _queue.pause();
    final captured = _captureRunning();
    _abortTurn(userStop: true);
    if (mounted) setState(() => _stopped = captured);
  }

  Future<void> _resendStopped(StoppedTurn stopped) async {
    if (!mounted ||
        !widget.active ||
        saving ||
        _preparing ||
        external ||
        _stopped != stopped ||
        stopped.sessionId != session.id) {
      return;
    }
    final owner = _memoryEpoch;
    final images = await _restoreImages(stopped.images);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        _stopped != stopped) {
      return;
    }
    if (stopped.hasImages && images.isEmpty) {
      if (stopped.text.trim().isEmpty) return notice('原图已不在本机，请重新添加图片');
      notice('原图已不在本机，仅重发文字');
    } else if (images.length < stopped.images.length) {
      notice('部分原图已不在本机，将重发剩余 ${images.length} 张图片');
    }
    await request(edit: _stoppedEdit(stopped).withImages(images));
  }

  Future<void> _editStopped(StoppedTurn stopped) async {
    final owner = _memoryEpoch;
    if (_savingTurn case final save?) {
      if (!await _waitForTurnSave(save)) return;
    }
    await Future.wait([_preferencesReady, _profilesReady]);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        saving ||
        _preparing ||
        external ||
        _stopped != stopped ||
        stopped.sessionId != session.id) {
      return;
    }
    closeMenu();
    endTyping();
    final before = session;
    final current = endpoint;
    final images = await _restoreImages(stopped.images);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        _stopped != stopped) {
      return;
    }
    final text = await editMessageDialog(
      context,
      original: stopped.text,
      temporary: incognito,
      hasImages: stopped.hasImages,
      images: images.length,
      missingImages: stopped.images.length - images.length,
      inPlace: true,
    );
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        text == null ||
        saving ||
        _preparing ||
        session != before ||
        current != endpoint ||
        _stopped != stopped) {
      return;
    }
    await request(
      edit: _stoppedEdit(stopped).withText(text).withImages(images),
    );
  }

  Future<void> resumeTask() async {
    final target = session, e = endpoint;
    final checkpoint = target.pendingTask;
    if (!aiBuiltinEnabled ||
        busy ||
        _preparing ||
        incognito ||
        checkpoint == null ||
        e == null) {
      return;
    }
    try {
      final originalStore = store;
      final revision = originalStore.revision;
      final originalSettings = profiles;
      final visit = _memoryEpoch;
      final recovery = await TaskRecovery.inspect(
        target,
        term,
        e,
        profiles.taskLimits,
        skills: _skillStore,
      );
      bool current() =>
          mounted &&
          widget.active &&
          session == target &&
          visit == _memoryEpoch &&
          target.pendingTask == checkpoint &&
          target.canResumeTask &&
          identical(store, originalStore) &&
          store.revision == revision &&
          identical(originalSettings, profiles) &&
          !incognito &&
          endpoint == e &&
          !busy &&
          !_preparing;
      if (!current()) return;
      final used = recovery.budget.counts['modelRequests'];
      final steps = recovery.steps.isEmpty ? '无' : recovery.steps.join('、');
      if (!await confirm(
            '继续未完成的任务？',
            '${checkpoint["originalInput"] ?? recovery.question}\n\n已用 $used 次模型请求。已完成的工具调用有 $steps。将按当前授权重新取数，沿用剩余预算，可能再次计费。',
          ) ||
          !current()) {
        return;
      }
      if (input.text.isNotEmpty || _items.isNotEmpty) {
        notice('请先处理输入框里的草稿');
        return;
      }
      final replace = target.hasInterruptedTask;
      final index = target.messages.length - 2;
      final before = ChatCheckpoint(target);
      target.pendingTask = null;
      try {
        late final int version;
        bool left() =>
            mounted &&
            !incognito &&
            session.id != target.id &&
            _background?.target.id != target.id &&
            identical(store, originalStore) &&
            store.revision == revision &&
            identical(originalSettings, profiles) &&
            endpoint == e &&
            before.current &&
            target.pendingTask == null &&
            storage.versionOf(target.id) == version;

        var cancelled = false;
        final write = storage.saveWithSanitizer(
          target,
          cancelBeforeCommit: () => cancelled = left(),
        );
        // 写入在排队前同步登记版本，期间的重置、删除和新写入优先。
        version = storage.versionOf(target.id);
        await write;
        if (cancelled || left()) {
          // 切走时还没派发，保留原目标和预算。若已经在替换文件，补回断点。
          if (before.current && storage.versionOf(target.id) == version) {
            target.pendingTask = checkpoint;
            if (!cancelled) await storage.save(target);
          }
          return;
        }
      } catch (_) {
        if (visit == _memoryEpoch) target.pendingTask = checkpoint;
        rethrow;
      }
      if (!mounted ||
          visit != _memoryEpoch ||
          !identical(store, originalStore) ||
          store.revision != revision ||
          !identical(originalSettings, profiles) ||
          session != target ||
          endpoint != e ||
          busy ||
          _preparing ||
          incognito ||
          !widget.active) {
        return;
      }
      await request(
        edit: MessageEdit.fromMessage(
          replace ? target.forkBefore(index, inPlace: true) : target,
          {
            'content': recovery.question,
            'originalInput': checkpoint['originalInput'],
            'userSkills': checkpoint['userSkills'],
          },
        ),
        continued: recovery.budget,
      );
    } on AiEndpointException catch (error) {
      notice(error.message);
    } catch (_) {
      notice('无法继续此任务，请重新提问');
    }
  }

  Future<bool> _waitForTurnSave(
    _PageTurn previous, {
    bool draft = false,
  }) async {
    if (previous.waitingAction != null) {
      notice('正在保存，请勿重复操作');
      return false;
    }
    if (session.hasQueuedMessages && !_queue.paused) {
      notice('正在保存，排队的消息会先发送');
      return false;
    }
    final action = Object();
    previous.waitingAction = action;
    final target = session, route = endpoint, settings = profiles;
    final visit = _memoryEpoch, revision = store.revision;
    final text = input.text, skill = _draftSkill;
    final attachments = files;
    notice('正在保存，完成后继续');
    // 等 request 清理本次授权和预算，切会话、撤权或进入后台都会取消等待。
    await previous.finished.future;
    if (!previous.persisted ||
        previous.waitingAction != action ||
        !mounted ||
        !widget.active ||
        term.id != termId ||
        visit != _memoryEpoch ||
        revision != store.revision ||
        !identical(target, session) ||
        !identical(settings, profiles) ||
        route != endpoint) {
      return false;
    }
    if (draft &&
        (text != input.text ||
            skill != _draftSkill ||
            _attachmentsPending ||
            !listEquals(attachments, files))) {
      notice('草稿已修改，请重新发送');
      return false;
    }
    return true;
  }

  Future<bool> request({
    AgentBudget? continued,
    bool compress = false,
    bool fromCard = false,
    Data? retryExplanation,
    Data? continueFrom,
    bool singleSearch = false,
    MessageEdit? edit,
    QueuedMessage? queued,
    String? followUp,
  }) async {
    if (!mounted || busy || !widget.active) return false;
    final directReply = followUp != null;
    if (_savingTurn case final save?) {
      final draft =
          !compress &&
          !directReply &&
          retryExplanation == null &&
          continueFrom == null &&
          edit == null &&
          queued == null;
      if (!await _waitForTurnSave(save, draft: draft)) return false;
    }
    if (_preparing || busy) {
      notice('上一个操作正在处理中，请稍候');
      return false;
    }
    if (directReply && (external || session.hasQueuedMessages)) return false;
    if (queued == null &&
        session.hasQueuedMessages &&
        _queue.items.any((item) => item.state == QueueState.sending)) {
      return false;
    }
    final finished = Completer<void>();
    var budget = continued ?? AgentBudget(policy: profiles.taskLimits);
    final requestProfile = profiles;
    _activeBudget = budget;
    final epoch = _memoryEpoch;
    final initial = session;
    final original = followUp ?? queued?.text ?? input.text;
    final attachments = queued == null && !directReply
        ? [...files]
        : const <ChatAttachment>[];
    bool stillClaimed() =>
        queued != null &&
        _canDispatch &&
        !_queue.paused &&
        _queue.items.contains(queued);
    bool currentDraft() =>
        mounted &&
        widget.active &&
        budget.active &&
        epoch == _memoryEpoch &&
        identical(session, initial) &&
        (queued != null
            ? stillClaimed()
            : directReply
            ? !external && !session.hasQueuedMessages
            : original == input.text && listEquals(attachments, files));
    var completed = false;
    String? webQuery;
    try {
      await Future.wait([_preferencesReady, _profilesReady]);
      if (!mounted || !currentDraft() || busy) return false;
      if (!identical(requestProfile, profiles)) {
        if (continued != null || queued != null) return false;
        budget.cancel();
        _activeBudget = budget = AgentBudget(policy: profiles.taskLimits);
      }
      // 纯检索命令走独立查询。涉及本机技能的复合问题由运行时先提取公开关键词。
      final current = endpoint;
      final question = continueFrom != null
          ? LimitStop.prompt
          : edit?.text ?? original;
      final search = singleSearch || edit?.searchOnly == true;
      if (search && profiles.webMode == WebSearchMode.off) {
        notice('请先在 AI 设置中开启联网搜索');
        return false;
      }
      final direct =
          aiBuiltinEnabled &&
          current != null &&
          !fromCard &&
          !compress &&
          retryExplanation == null &&
          edit?.attached != true &&
          (edit != null || attachments.isEmpty) &&
          (search ||
              !TurnInput.containsCredential(profiles, question) &&
                  TurnInput.directSearch(
                    edit?.target ?? session,
                    question,
                    profiles.webMode,
                  ));
      // 斜杠也可能是路径或 /search。只有实际匹配或按原 ID 重放才按点名处理。
      final command = customCommand(question);
      var skills = const <UserSkill>[];
      if (aiBuiltinEnabled &&
          current != null &&
          !compress &&
          !fromCard &&
          (!direct || command != null)) {
        try {
          final store = _skillStore;
          if (store != null) skills = await store.list();
        } catch (_) {
          if (!currentDraft()) return false;
          notice('自定义技能读取失败，已保留原文件');
          if (command != null || retryExplanation != null) return false;
        }
        if (!currentDraft() || busy || current != endpoint) return false;
      }
      final custom =
          edit?.skillRefs != null || skillNamed(skills, command) != null;
      if (search && custom) {
        notice('点名技能请直接发送，不能使用单次搜索');
        return false;
      }
      if (direct && !custom) {
        webQuery = question.trim().replaceFirst(
          RegExp(r'^/search\s+', caseSensitive: false),
          '',
        );
      }
      if (search && webQuery == null) return false;
      // 恢复输入绑定到原消息。排队、重试或后来追加的轮次不替换它。
      final index = session.messages.length - 2;
      final replacing =
          !directReply &&
          continueFrom == null &&
          queued == null &&
          !fromCard &&
          !compress &&
          retryExplanation == null &&
          edit == null &&
          index >= session.historyFrom &&
          identical(session.messages[index], _restoredQuestion) &&
          session.messages.last['interrupted'] == true;
      final requestSession = replacing
          ? session.forkBefore(index, inPlace: true)
          : session;
      final skill = directReply
          ? null
          : queued == null
          ? _draftSkill
          : _queuedSkill(queued);
      if (queued?.skill != null && skill == null) {
        notice('找不到这条消息选的技能，已暂停排队。请撤回后重新选择');
        return false;
      }
      // 追问沿用上一轮的原图，避免模型只看到占位却要用户重发。
      var carried = const <ChatAttachment>[];
      final study =
          !directReply && queued == null && edit == null && !compress
          ? _pendingStudy
          : null;
      if (continueFrom == null &&
          !replacing &&
          edit == null &&
          webQuery == null &&
          !compress &&
          !fromCard &&
          retryExplanation == null &&
          current != null &&
          study == null &&
          !attachments.any((f) => f.image != null) &&
          (attachments.isEmpty ||
              !hasStudyContext(session.messages, session.messages.length))) {
        final refs = carriedImages(session, normalizeApiOrigin(current.url));
        if (refs.isNotEmpty) {
          carried = await _restoreImages(refs.take(_attachmentLimit).toList());
          // _preparing 是这次发送自己设的，这里不能再查，否则追问永远发不出去。
          if (!currentDraft() || busy) return false;
        }
      }
      final prepared = TurnInput.prepare(
        study: study,
        userSkills: skills,
        selectedSkill:
            edit == null &&
                !compress &&
                retryExplanation == null &&
                webQuery == null &&
                !fromCard &&
                !custom
            ? skill
            : null,
        session: requestSession,
        input: original,
        files: attachments,
        profiles: profiles,
        disabled: disabledSkills,
        notice: notice,
        compress: compress,
        fromCard: fromCard,
        retry: retryExplanation,
        continueFrom: continueFrom,
        webQuery: webQuery,
        edit: edit,
        carried: carried,
      );
      if (prepared == null) return false;
      await _runRequest(
        budget,
        prepared,
        () => completed = true,
        finished,
        queued,
        directReply,
      );
      return completed;
    } finally {
      budget.cancel();
      if (identical(_activeBudget, budget)) {
        providerConsents.clearOnce();
        _activeBudget = null;
        _savingTurn = null;
        if (mounted && _stopped != null) setState(() {});
        if (mounted && identical(session, initial) && _queue.items.isNotEmpty) {
          if (completed) {
            unawaited(_sendNext());
          } else {
            _pauseQueue();
          }
        }
      }
      finished.complete();
      _wakeReview();
    }
  }

  Future<void> _runRequest(
    AgentBudget budget,
    TurnInput prepared,
    VoidCallback onSuccess,
    Completer<void> finished,
    QueuedMessage? queued,
    bool directReply,
  ) async {
    if (term.id != termId) return notice('课表已切换，请重新进入助手');
    final readTerm = AgentRun.termReader(term, () => term);
    final target = prepared.session;
    final decision = prepared.decision;
    final webQuery = prepared.webQuery;
    final compress = prepared.compress;
    var epoch = _memoryEpoch;
    if (queued == null) FocusManager.instance.primaryFocus?.unfocus();
    final revision = store.revision;
    final e = endpoint;
    if (e == null) {
      if (compress || prepared.edited || directReply) return;
      session.provider = null;
      session.record(
        'assistant',
        aiBuiltinEnabled ? visibleReply(prepared.text) : prepared.text,
      );
      parse(session.messages.last, revision, decision);
      setState(() {
        _stopped = null;
        input.clear();
        _items.clear();
        _menu = null;
      });
      bottom(force: true);
      await persist();
      return;
    }
    if (!aiBuiltinEnabled) return;
    final temporary = incognito;
    final requestSettings = profiles;
    final originalInput = input.text;
    final originalFiles = [...files];
    bool stillHere() =>
        mounted &&
        widget.active &&
        epoch == _memoryEpoch &&
        term.id == termId &&
        identical(requestSettings, profiles) &&
        (directReply
            ? !session.hasQueuedMessages
            : queued == null
            ? originalInput == input.text && listEquals(originalFiles, files)
            : _canDispatch &&
                  !_queue.paused &&
                  _queue.items.contains(queued)) &&
        store.revision == revision &&
        endpoint == e;
    bool active() => budget.active && stillHere();
    if (prepared.attachments.isNotEmpty) {
      final images = prepared.attachments.where((f) => f.image != null).length;
      final hasFiles = images < prepared.attachments.length;
      final contents = [
        if (images > 0) '$images 张图片',
        if (hasFiles) '文件名及回答所需的文档片段',
      ].join('、');
      final approved = await confirm(
        '发送本轮附件？',
        '将向 ${Uri.parse(e.url).authority} 发送 $contents。'
            '${hasFiles ? '文件仅本轮可读，回答中的引文可能保存在会话里。' : ''}',
      );
      if (!approved || !active()) return;
    }
    final normalizedOrigin = normalizeApiOrigin(e.url);
    if (webQuery == null &&
        target.provider != normalizedOrigin &&
        target.hasContext) {
      if (!await confirm(
            '更换服务商',
            '历史对话和摘要将发送到 ${Uri.parse(e.url).host}。也可以先清空上下文。',
          ) ||
          !active()) {
        return;
      }
      providerConsents.clearOnce();
    }
    if (!identical(target, session)) {
      if (!active()) return;
      switchSession(
        target,
        temporary: incognito,
        keepDraft: true,
        keepBudget: true,
      );
      epoch = _memoryEpoch;
    }
    // 独立的服务商长期记忆发送授权（与历史对话切换授权分开处理）
    if (!compress &&
        webQuery == null &&
        !prepared.hasAttachments &&
        decision.memory &&
        (!temporary || target.temporaryPersonalization) &&
        memoryEnabled &&
        capabilityPolicy.allows(AiCapability.readMemory)) {
      final firstUse = !memoryReviewSeen;
      if (firstUse) {
        if (!mounted || !active()) return;
        final both = autoMemory && referenceChats;
        _dismissMemoryGuide();
        final choice = await showMemoryPrivacy(
          context,
          host: Uri.parse(e.url).host,
          bothEnabled: both,
        );
        if (choice == null || !active()) return;
        setState(() {
          memoryReviewSeen = true;
          memoryGuideSeen = true;
          if (choice == ProviderConsentDecision.allowAlways ||
              choice == ProviderConsentDecision.deny) {
            autoMemory = choice == ProviderConsentDecision.allowAlways;
            referenceChats = autoMemory;
          }
          if (choice != ProviderConsentDecision.unset) {
            // 升级前持久化的允许不能在单次许可消费后再次生效。
            if (choice == ProviderConsentDecision.allowOnce) {
              providerConsents.record(e.url, ProviderConsentDecision.unset);
            }
            providerConsents.record(e.url, choice);
          }
        });
        await savePrefs();
        if (!active()) return;
        if (!temporary) unawaited(_recoverReviews());
      }
      final prePolicy = _buildMemoryPolicy(providerUrl: e.url);
      if (!firstUse &&
          prePolicy
              .evaluate(MemoryOperation.autoRecall)
              .requiresProviderConsent) {
        final loadedMemories = await memory!.load();
        if (!active()) return;
        final hasVisible = loadedMemories.any(
          (m) => prePolicy.canAccessScope(
            scope: m.scope.name,
            itemWorkspaceId: m.workspaceId,
            itemSessionId: m.sessionId,
          ),
        );
        if (hasVisible || autoMemory || referenceChats) {
          final decision = await askMemoryProviderConsent(
            Uri.parse(e.url).host,
          );
          if (!active()) return;
          providerConsents.record(e.url, decision);
          if (decision == ProviderConsentDecision.allowAlways ||
              decision == ProviderConsentDecision.deny) {
            await savePrefs();
          }
        }
      }
    }
    // 资料库按接口单独授权，与长期记忆分开。没有可查的文件时不打扰。
    if (library case final files?
        when !compress &&
            webQuery == null &&
            !prepared.contextual &&
            !incognito &&
            decision.memory &&
            normalizedOrigin != null) {
      await files.load();
      if (!mounted || !active()) return;
      if (files.allows(normalizedOrigin) == null &&
          files.candidates(termId).isNotEmpty) {
        final allowed = await askLibraryConsent(
          context,
          Uri.parse(e.url).authority,
        );
        if (!active()) return;
        if (allowed != null) {
          try {
            await files.setAllowed(normalizedOrigin, allowed);
          } catch (_) {
            notice('未能保存资料库授权，本轮不查找文件');
          }
        }
      }
    }
    if (!mounted || !active()) return;

    var ok = false;
    late final ChatTurn turn;
    late final _PageTurn owner;
    bool visible() =>
        mounted &&
        widget.active &&
        identical(_foreground, owner) &&
        identical(session, target);
    bool valid() =>
        mounted &&
        widget.active &&
        term.id == termId &&
        term.id == target.term &&
        (incognito == temporary ||
            (!temporary && identical(_background, owner))) &&
        endpoint == e &&
        (turn.sent || stillHere()) &&
        (visible() || identical(_background, owner));
    void inform(String text) {
      if (visible()) notice(text);
    }

    bool foreground() =>
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    Future<bool> approve(Future<bool> Function() ask) async {
      if (!visible() || !turn.active()) return false;
      final visit = _memoryEpoch;
      return await ask() &&
          visit == _memoryEpoch &&
          foreground() &&
          visible() &&
          turn.active();
    }

    turn = ChatTurn(
      target: target,
      budget: budget,
      visualization: visualization,
      isCurrent: valid,
      onTimeout: () {
        if (turn.sent) turn.keepInterrupted = true;
        if (!visible() || turn.run.timeStop) return;
        // 超时同样保留问题和已收到的部分，不随回滚一起消失。
        if (owner.keepRow && turn.sent) return;
        final kept = turn.captureStopped();
        if (kept != null) setState(() => _stopped = kept);
        if (_stopped == null) {
          notice(budget.stopReason ?? budget.timeoutMessage);
        }
      },
      publish: (view) {
        if (!visible() || !turn.active()) return;
        live.value = view;
        if ((view.body.isNotEmpty ||
                view.thinking ||
                view.reasoning.isNotEmpty ||
                view.activities.isNotEmpty) &&
            !_pausedFollow) {
          if (turn.reply.hasFigureAnchor && !_preferBottom) {
            _followFigure();
          } else {
            bottom();
          }
        }
      },
    );
    // 固定本轮的服务商授权，不能借用另一个对话稍后取得的「本次允许」。
    final consents = ProviderConsentStore()
      ..record(e.url, providerConsents.decisionFor(e.url));
    owner = _PageTurn(turn, consents, temporary, finished, queued != null);
    if (webQuery == null) {
      final media = MediaQuery.of(context);
      turn.reply.renderCheck = GugaRenderProbe(
        view: View.of(context),
        onPlotWarning: turn.run.activity,
        width: math.max(1, (context.size?.width ?? media.size.width) - 36),
        theme: Theme.of(context),
        media: media,
        term: decision.localFigures ? term : null,
        capabilities: capabilityPolicy,
      ).check;
    }
    setState(() {
      _foreground = owner;
      _runOpen = null;
      _stopped = null;
      _menu = null;
      cheering = false;
      _petHidden = null;
    });
    _petCalm?.cancel();
    _spoken = 0;
    livePet?.face = PetFace.calm;
    turn.run.currentTerm = readTerm;
    target.pendingTask = null;
    if (budget.policy.recovery &&
        !incognito &&
        !compress &&
        webQuery == null &&
        !prepared.contextual &&
        prepared.retry == null &&
        prepared.question.isNotEmpty &&
        !TurnInput.containsCredential(profiles, prepared.question)) {
      owner.recovery = TaskRecovery(storage, turn, e, prepared.question, term)
        ..install();
    }
    // 关闭长期记忆时仍可向同一接口预写本会话摘要。「本次允许」由调度时核对。
    bool canPrecompute() => !memoryEnabled || memoryReviewSeen;
    final summaries = canPrecompute() ? _summaries : null;
    if (summaries == null) _summaries.cancel();
    final dispatch = ChatDispatch(
      precompute: summaries,
      turn: turn,
      input: prepared,
      settings: requestSettings,
      endpoint: e,
      term: term,
      policy: _buildMemoryPolicy(providerUrl: e.url, owner: owner),
      service: memoryService!,
      archive: storage,
      library: library,
      figures: activeUiRegistry,
      cards: () => cardState,
      companion: livePet != null,
    );
    try {
      final done = await dispatch.execute(
        allowTavily: widget.allowTavily,
        autoCompact: autoCompact,
        previousUsage: usage,
        autoCompactThreshold: autoCompactThreshold,
        informRecipient: () => approve(() => showTavilyNotice(context)),
        readPage: widget.readPage,
        approveMcp: (request) => approve(() => askMcp(context, request)),
        // ignore: invalid_use_of_visible_for_testing_member
        actions: aiBuiltinEnabled && AgentActions.enabled
            ? _actionsFor(
                owner,
                readTerm,
                () =>
                    prepared.contextual || dispatch.answer?.usedLibrary == true,
                decision.userAttachment,
              )
            : null,
        askUser: (id, request) => _askUser(owner, id, request),
        approveContext: (access) => approve(
          () =>
              confirm(access.title, access.description(Uri.parse(e.url).host)),
        ),
        onSent: () {
          turn.markSent();
          if (temporary) target.choiceLocked = true;
          if (queued != null) {
            if (!_queue.sent(queued, target.messages.last)) {
              budget.cancel();
              throw const AiEndpointException(
                '待发消息已变化',
                kind: AiErrorKind.unauthorized,
              );
            }
            turn.keepInterrupted = true;
            unawaited(_saveInterrupted(owner));
            setState(() {
              _figureOffset = null;
              _pausedFollow = false;
            });
            bottom(force: true);
            return;
          }
          _keepImages(prepared.attachments);
          final keep = _saveFiles
              ? [
                  for (final f in _savable)
                    if (prepared.attachments.contains(f)) f,
                ]
              : const <ChatAttachment>[];
          unawaited(_keepFiles(keep));
          setState(() {
            if (!directReply) _saveFiles = false;
            _figureOffset = null;
            _pausedFollow = false;
            _preferBottom = false;
            _manualScrollDir = 0;
            if (!directReply &&
                !prepared.keepDraft &&
                (webQuery == null || input.text.trim() == webQuery)) {
              input.clear();
              if (webQuery == null && !prepared.fromCard) {
                _items.clear();
                _photosOpen = false;
              }
            }
          });
          bottom(force: true);
        },
        notice: inform,
        currentPolicy: () => valid() ? _buildMemoryPolicy(owner: owner) : null,
        foregroundPolicy: () =>
            valid() &&
                (turn.reply.historyCurrent == null || visible()) &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed
            ? _buildMemoryPolicy(owner: owner)
            : null,
      );
      if (!done || !turn.active()) return;
      if (visible() && dispatch.compressed) usage = null;
      final answer = dispatch.answer;
      final message = dispatch.message;
      if (!visible() && message != null) {
        parse(
          message,
          revision,
          decision,
          expired: true,
          verified: answer?.changes ?? const [],
        );
        if (answer?.proposed.isNotEmpty == true) {
          message['status'] = pendingOperationStatus;
        }
      } else if (answer != null && message != null) {
        _chatTitles.addAll(answer.chatTitles);
        if (!temporary) _memoryById.addAll(answer.cache);
        if (answer.saved.isNotEmpty) _restoreNotices();
        for (final action in answer.proposed) {
          _queueConfirmation(message, action);
        }
        usage = answer.usage;
        parse(
          message,
          owner.before == null ? revision : owner.revision,
          decision,
          verified: answer.changes,
        );
      }
      if (turn.reply.companion && message != null) {
        final from = Spoken.startIn(message['content'], turn.reply.saying);
        if (from > 0) message['saidFrom'] = from;
      }
      _recordWrites(owner, message);
      ok = true;
    } catch (error, stack) {
      dispatch.fail(error, inform, stack);
      final last = target.messages.lastOrNull;
      if (last?['role'] == 'assistant' && last?['failed'] == true) {
        if (owner.saved.isNotEmpty) {
          last!['content'] = [last['content'], ...owner.saved].join('\n\n');
        }
        _recordWrites(owner, last);
      }
    } finally {
      if (owner.before != null && mounted) {
        // 用户中途停止，回答没有留下，但确认过的修改是真的。
        notice('已确认的 ${owner.written.length} 项修改已写入课表');
      }
      final background = identical(_background, owner);
      final interrupted =
          (background || visible()) &&
              !turn.active() &&
              (turn.keepInterrupted ||
                  turn.sent && turn.run.timeStop && valid())
          ? turn.interruptedCopy()
          : null;
      if (interrupted != null && turn.run.timeStop) {
        final row = interrupted.messages.last;
        row['limitStop'] = turn.run.limitStop(readTerm());
        // 有正文时卡片已说明停在哪里。一个字都没写时，保留超时原因。
        if ('${row['content']}'.trim().isNotEmpty) row.remove('error');
      }
      final limited =
          dispatch.message?['limitStop'] != null ||
          interrupted?.messages.last['limitStop'] != null;
      final accepted = turn.finish(success: ok);
      if (accepted && ok && temporary && !limited) onSuccess();
      if (accepted && !ok || limited) {
        target.queueFor(incognito: temporary).pause();
      }
      final answer = dispatch.answer;
      if ((background || !accepted || !ok) && answer != null) {
        if (dispatch.message case final m?) _cancelWaitingRows(m);
        for (final action in answer.proposed) {
          action.reject();
          _expiry.remove(action)?.cancel();
        }
      }
      if (background) _background = null;
      if (mounted && identical(turn, _turn)) {
        final last = target.messages.lastOrNull;
        if (accepted && _runOpen != null && last?['role'] == 'assistant') {
          _processOpen[last!] = _runOpen;
        }
        _faceAfter(failed: accepted && !ok);
        setState(() {
          _foreground = null;
          cheering = accepted && ok;
        });
        if (accepted && ok) {
          cheer?.cancel();
          cheer = Timer(const Duration(milliseconds: 2600), () {
            if (mounted) setState(() => cheering = false);
          });
        }
        if (!_pausedFollow) {
          if (turn.reply.hasFigureAnchor && !_preferBottom) {
            _followFigure();
          } else {
            bottom();
          }
        }
      }
      Future<bool> saveResult(ChatSession result) async {
        if (identical(_activeBudget, budget)) _savingTurn = owner;
        owner.persisted = await _persistSession(result);
        return owner.persisted;
      }

      if (interrupted != null) {
        interrupted.pendingTask = limited ? null : owner.recovery?.pending;
        if (limited ||
            background ||
            owner.keepRow ||
            turn.run.budget.stopReason != null) {
          target
            ..messages = interrupted.messages
            ..provider = interrupted.provider
            ..title = interrupted.title
            ..pendingTask = interrupted.pendingTask;
        }
        if (!temporary) await saveResult(interrupted);
      } else if (accepted &&
          !temporary &&
          (dispatch.sent || (compress && ok))) {
        if (!ok && turn.keepInterrupted && owner.recovery?.pending != null) {
          target.pendingTask = owner.recovery?.pending;
          target.messages.last['runId'] = turn.run.runId;
        }
        final visit = _memoryEpoch;
        final message = dispatch.message;
        final reviewDue =
            ok &&
            message != null &&
            dispatch.answer?.canReview == true &&
            periodicReviewer?.shouldTrigger(target, dispatch.policy) == true;
        if (reviewDue) {
          final previous = target.reviewJob;
          target.reviewJob = {
            'route': ModelAdapter.identity(e),
            'answer': target.messages.indexOf(message),
            if (previous?['after'] != null) 'after': previous!['after'],
            if (previous?['failures'] != null)
              'failures': previous!['failures'],
          };
        }
        final saved = await saveResult(target);
        if (saved && ok && !limited) onSuccess();
        bool reviewing() =>
            mounted &&
            widget.active &&
            !background &&
            _background == null &&
            visit == _memoryEpoch &&
            term.id == termId &&
            endpoint == e &&
            identical(requestSettings, profiles) &&
            identical(session, target) &&
            !busy &&
            !incognito;
        Future<void>? precompute;
        if (ok &&
            !limited &&
            saved &&
            message != null &&
            summaries != null &&
            autoCompact &&
            reviewing() &&
            (WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed ||
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.inactive)) {
          final threshold = autoCompactThreshold;
          precompute = summaries.schedule(
            dispatch,
            // 切标签、系统失焦和只读浏览设置都不改变摘要授权。
            // 以实时接口、窗口和权限核对，不依赖页面访问次数或配置对象身份。
            currentPolicy: () =>
                mounted &&
                    canPrecompute() &&
                    autoCompact &&
                    threshold == autoCompactThreshold &&
                    turn.run.visualization == visualization &&
                    !incognito &&
                    identical(session, target) &&
                    profiles.effectiveWindow ==
                        requestSettings.effectiveWindow &&
                    endpoint == e &&
                    term.id == termId
                ? _buildMemoryPolicy()
                : null,
            account: (remaining) {
              final runMetrics = message['runMetrics'] as Map;
              runMetrics.addAll(remaining.counts);
              runMetrics.addAll(summaries.metricsFor(dispatch));
              // 新一轮已有暂存提问时，计量随新一轮正常保存，不能提前写出草稿。
              if (!busy && !_preparing) unawaited(persist());
            },
          );
        }
        if (reviewDue && saved && mounted) {
          _queueReview(
            target,
            adapter: turn.run.modelFor(e),
            afterSummary: precompute,
          );
          if (background ||
              !widget.active ||
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed) {
            _periodicReviewer?.flush();
          }
        } else if (precompute != null) {
          unawaited(precompute);
        }
      } else if (!accepted &&
          !turn.keepInterrupted &&
          identical(_activeBudget, budget)) {
        try {
          await owner.recovery?.discard();
        } catch (_) {
          if (mounted) notice('未能清除本次恢复点');
        }
      }
    }
  }

  // ───────────────────────── 外观 ─────────────────────────

  bool get dark => Theme.of(context).brightness == Brightness.dark;

  /// AI 页的底色：浅色纯白，深色沿用 App 的深色底。
  Color get paper => dark ? IosColors.of(context).page : Colors.white;
  Color get ink => Theme.of(context).colorScheme.onSurface;

  PetMood get mood {
    if (_turn != null) {
      return live.value.awaitingApproval ? PetMood.wait : PetMood.work;
    }
    if (session.messages.isNotEmpty &&
        pending.containsKey(session.messages.last)) {
      return PetMood.wait;
    }
    if (cheering) return PetMood.done;
    if (typing || focus.hasFocus || input.text.trim().isNotEmpty) {
      return PetMood.listen;
    }
    return PetMood.sleep;
  }

  // ───────── 立绘小咕嘎 ─────────

  bool get _wantsLivePet => pet == 'live' && livePetAllowed && !_livePetFailed;

  /// 按设置和开发者模式建立或收掉立绘，在 setState 里调用。
  void _syncLivePet() {
    final old = livePet;
    if ((old != null) == _wantsLivePet) return;
    if (old != null) {
      livePet = null;
      // 舞台这一帧还挂着，等它卸下来再释放模型。
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      return;
    }
    final next = LivePetController();
    next.addListener(() {
      if (!mounted || !next.failed || livePet != next) return;
      setState(() {
        _livePetFailed = true;
        _syncLivePet();
      });
      notice('立绘小咕嘎没能加载，先换回像素版');
    });
    livePet = next;
  }

  LiquidGlassSceneSource? _dockGlass;

  void _releaseDockGlass() {
    if (_dockGlass?.calm == _onlyPetMoves) _dockGlass?.calm = null;
    _dockGlass = null;
  }

  /// 只有立绘自己在动，页面其他部分都停着：底栏玻璃不用每帧重取背景。
  bool _onlyPetMoves() =>
      widget.active &&
      (livePet?.onStage.value ?? false) &&
      _turn == null &&
      !menuOpen &&
      !_pointerDown &&
      !_composerMotion.isAnimating &&
      !(scroll.hasClients && scroll.position.isScrollingNotifier.value);

  /// 抽屉展开时开始打字，正看着末尾就跟着键盘贴住末尾。
  bool _typingAtEnd = false;

  void _speakAlong() {
    if (_turn != null) {
      livePet
        ?..doing(_petTask)
        ..sync(mood);
      _edgesSoon();
    }
    if (_turn case final turn?) {
      livePet?.face = turn.reply.face ?? PetFace.calm;
      final length = _saying.words.length;
      if (length > _spoken) livePet?.say();
      _spoken = length;
    }
  }

  /// 说完停一会儿回到平静；没答完就难过着，等用户处理。
  void _faceAfter({required bool failed}) {
    _spoken = 0;
    _petCalm?.cancel();
    if (failed) {
      livePet?.face = PetFace.sad;
    } else if (livePet?.face != PetFace.sad) {
      _petCalm = Timer(const Duration(milliseconds: 3500), () {
        if (mounted && _turn == null) livePet?.face = PetFace.calm;
      });
    }
  }

  /// 等布局和滚动都落定再看位置。列表停住后可能没有下一帧，要主动要一帧。
  void _edgesSoon() => WidgetsBinding.instance
    ..addPostFrameCallback((_) => _updateEdges())
    ..ensureVisualUpdate();

  /// 滚动位置变化后更新「跳到最新」和立绘小窗。
  void _updateEdges() {
    if (!mounted) return;
    final at = scroll.hasClients && scroll.position.hasContentDimensions
        ? scroll.position
        : null;
    _showLatest.value = at != null && at.extentAfter > 180;
  }

  /// 抽屉展开或收起。列表只在抽屉里挂载，位置由 [_revealLog] 定。
  void _petOpened() {
    if (!mounted) return;
    setState(() {
      if (!_petOpen.value) _petHidden = null;
    });
    if (!_petOpen.value) _pausedFollow = false;
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 正在输入框里写字（键盘弹起，消息可见区很矮）。
  bool get composing => docked ? typing : focus.hasFocus;

  /// 她正在做的事，取自这一轮真实的步骤。
  String get _petTask {
    final view = live.value;
    if (view.awaitingApproval) return '等你确认';
    final step = view.processSteps
        .where((s) => !s.thought && s.status == StepStatus.running)
        .lastOrNull;
    return switch (step?.verb) {
      null => view.body.isEmpty ? '在想' : '在回答你',
      '载入技能' || '查找远程工具' => '在想',
      '工具' || '远程工具' => '在用工具',
      '记住' => '在记下来',
      final verb => '在$verb',
    };
  }

  /// 对话小窗里她旁边的气泡：只在有事时出现。
  Widget _petStatusBubble(LivePetController pet) => ListenableBuilder(
    listenable: Listenable.merge([pet.label, live]),
    builder: (context, _) {
      final ios = IosColors.of(context);
      final last = session.messages.lastOrNull;
      final failed =
          !busy &&
          session.messages.length > session.historyFrom + 1 &&
          last?['role'] == 'assistant' &&
          last?['failed'] == true;
      final resting = pet.resting;
      final retry =
          failed && resting && !external && canRetryAnswer(session, last!);
      final text = !resting
          ? pet.label.value
          : failed
          ? '没答完'
          : '';
      final detail = retry
          ? '点我重试'
          : _turn != null && live.value.body.isEmpty && !pet.reacting
          ? '${live.value.seconds} 秒'
          : '';
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        // 换字时原地换，只有出现和收起才淡入淡出。
        child: text.isEmpty
            ? const SizedBox.shrink()
            : GestureDetector(
                key: const ValueKey('guga-pet-status'),
                onTap: retry ? () => request(retryExplanation: last) : null,
                child: Semantics(
                  button: retry,
                  child: AiGlass(
                    radius: 16,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 7, 13, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _petDot(
                                failed && resting
                                    ? const Color(0xffff453a)
                                    : null,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    height: 1.35,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (detail.isNotEmpty)
                            Text(
                              detail,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.4,
                                color: ios.secondary,
                                fontFeatures: const [
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _petDot([Color? color]) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color:
          color ??
          switch (mood) {
            PetMood.work => Theme.of(context).colorScheme.primary,
            PetMood.wait => const Color(0xffff9f0a),
            _ => const Color(0xff34c759),
          },
    ),
    child: const SizedBox.square(dimension: 7),
  );

  void _toLatest() {
    _pausedFollow = false;
    _preferBottom = true;
    bottom(force: true);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void onLivePetInteract(PetInteraction kind) {
    if (kind == PetInteraction.combo) return;
    onPetInteract(kind);
  }

  void showPetSpeech(
    PetSpeech speech, {
    Duration duration = const Duration(milliseconds: 3200),
  }) {
    petSpeechTimer?.cancel();
    setState(() => petSpeech = speech);
    petSpeechTimer = Timer(duration, () {
      if (mounted) setState(() => petSpeech = null);
    });
  }

  void dismissPetSpeech() {
    petSpeechTimer?.cancel();
    if (petSpeech != null) setState(() => petSpeech = null);
  }

  void askFromPet(String prompt) {
    dismissPetSpeech();
    input.text = prompt;
    beginTyping();
  }

  void onPetInteract(PetInteraction kind) {
    if (kind == PetInteraction.dragEnd) {
      showPetSpeech(
        PetSpeech(
          petPos < .25
              ? '挪到左边坐好啦～'
              : petPos > .75
              ? '回到右边啦，随时叫我'
              : '这里视野真不错～',
        ),
        duration: const Duration(milliseconds: 2000),
      );
      return;
    }
    if (kind == PetInteraction.combo) {
      const combos = ['呜喵～再摸要睡着啦', '被你摸精神了，今天想查什么课？', '咕噜噜…好舒服呀'];
      showPetSpeech(PetSpeech(combos[petTapCount++ % combos.length]));
      return;
    }
    final step = petTapCount++;
    switch (mood) {
      case PetMood.work:
        const lines = ['正在帮你翻课表，马上就好～', '努力思考中，别急别急'];
        showPetSpeech(PetSpeech(lines[step % lines.length]));
      case PetMood.wait:
        showPetSpeech(const PetSpeech('上面有课表变动等你确认哦'));
      case PetMood.done:
        showPetSpeech(const PetSpeech('搞定啦！还需要调整什么吗？'));
      case PetMood.listen:
        const lines = ['我在听，写完发给我就行～', '慢慢写，我帮你看着课表'];
        showPetSpeech(PetSpeech(lines[step % lines.length]));
      case PetMood.sleep:
        final next = nextClass();
        final exam = examLine();
        final pool = external
            ? <PetSpeech>[
                if (next != null) PetSpeech('下节 $next，记得提前出发哦'),
                if (exam != null) PetSpeech('$exam，加油复习呀'),
                if (remainingToday() == 0) const PetSpeech('今天没课啦，摸会儿鱼吧～'),
                PetSpeech(
                  '要复制课表提示词给外部 AI 吗？',
                  onTap: () {
                    dismissPetSpeech();
                    copyPrompt();
                  },
                ),
                _idleTip,
              ]
            : <PetSpeech>[
                if (next != null)
                  PetSpeech(
                    '下节 $next，要看看安排吗？',
                    onTap: () => askFromPet('今天剩下的课程和空闲时间怎么安排比较合适？'),
                  ),
                if (exam != null)
                  PetSpeech(
                    '$exam，要排复习计划吗？',
                    onTap: () => askFromPet('查询未来两周的考试和空闲时间，生成一份复习计划。'),
                  ),
                if (remainingToday() == 0)
                  PetSpeech(
                    '今天没课啦，看看明天有什么课？',
                    onTap: () => askFromPet('明天有哪些课？几点开始，在哪个教室？'),
                  ),
                _idleTip,
                PetSpeech(
                  '喵～要帮你找下周空闲时间吗？',
                  onTap: () => askFromPet('下周有哪些至少连续两小时的空闲时间？'),
                ),
              ];
        showPetSpeech(pool[step % pool.length]);
    }
  }

  PetSpeech get _idleTip =>
      PetSpeech(livePet == null ? '呼…被戳醒了！左右拖我可以散步哦' : '我在呢，按住我可以摸头哦');

  Widget buildPetRail({required bool visible}) => GugaPetRail(
    visible: visible,
    mood: mood,
    size: 56,
    position: petPos,
    onPositionChanged: (v) => setState(() => petPos = v),
    speech: petSpeech,
    controller: petController,
    onInteract: onPetInteract,
    onDismissSpeech: dismissPetSpeech,
    onLongPress: petMenu,
  );

  Widget glassButton(
    AiIcons icon,
    String tooltip,
    VoidCallback? onTap, {
    Key? key,
    double dimension = 44,
  }) => AiPressable(
    key: key,
    tooltip: tooltip,
    onTap: onTap,
    child: SizedBox.square(
      dimension: dimension,
      child: AiGlass(
        radius: dimension / 2,
        child: Center(child: AiIcon(icon, size: 22, color: ink)),
      ),
    ),
  );

  /// 黑色主按钮，深色模式反成白色。
  Widget blackButton(String label, VoidCallback? onTap) => SizedBox(
    height: 50,
    child: FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: ink,
        foregroundColor: paper,
        disabledBackgroundColor: IosColors.of(context).fill,
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      onPressed: onTap,
      child: Text(label),
    ),
  );

  /// 发送：有字时颜色渐变、从 0.82 弹到 1；回复中变成停止。
  Widget sendButton({double size = 36}) => ListenableBuilder(
    listenable: input,
    builder: (context, _) {
      // 底栏里用 App 主题、输入卡里用 AI 主题，颜色都从所在位置取。
      final ios = IosColors.of(context);
      final ink = Theme.of(context).colorScheme.onSurface;
      final paper = ios.dark ? ios.page : Colors.white;
      final running =
          _turn != null ||
          _queue.items.any((m) => m.state == QueueState.sending);
      final empty = input.text.trim().isEmpty && _shown.isEmpty;
      final waiting = !running && !empty && _attachmentsPending;
      final live = running || (!empty && !waiting);
      final still = MediaQuery.disableAnimationsOf(context);
      final button = AiPressable(
        tooltip: running
            ? '停止'
            : external
            ? '预览回复'
            : '发送',
        onTap: running
            ? stop
            : saving || empty
            ? null
            : waiting
            ? () => notice(
                _shown.any((i) => i.state == AttachmentState.failed)
                    ? '有图片读取失败，点缩略图重试或移除后再发送'
                    : '图片还在处理，马上就好',
              )
            : () => request(),
        child: TweenAnimationBuilder<double>(
          key: ValueKey(live),
          tween: Tween(begin: live && !still ? .82 : 1, end: 1),
          duration: const Duration(milliseconds: 350),
          curve: const Cubic(.3, 1.6, .5, 1),
          builder: (context, k, child) =>
              Transform.scale(scale: k, child: child),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: live ? ink : ios.fill,
            ),
            child: Center(
              child: AiIcon(
                running ? AiIcons.stop : AiIcons.up,
                size: 20,
                width: 2,
                color: live ? paper : ios.secondary,
              ),
            ),
          ),
        ),
      );
      if (_turn == null || input.text.trim().isEmpty) return button;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AiPressable(
            onTap: _enqueue,
            radius: 16,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                '排队',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          button,
        ],
      );
    },
  );

  Future<void> saveEffort(String value) async {
    final profile = profiles.active;
    if (profile['effort'] == value) return;
    _summaries.cancel();
    _abortBackground();
    final previous = profile['effort'];
    setState(() => profile['effort'] = value);
    try {
      await profiles.persist();
    } catch (_) {
      if (mounted && profile['effort'] == value) {
        setState(() => profile['effort'] = previous);
        notice('思考强度未能保存，请重试');
      }
    }
  }

  /// 两个入口共用输入框上方的位置，切换菜单时保留键盘和草稿。
  Widget composerMenu({required bool withComposer}) {
    final attaching = _menu == _ComposerMenu.attachments;
    final e = endpoint;
    if (!attaching && e == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(
        left: attaching && !withComposer ? GugaDock.height + 8 : 0,
        bottom: withComposer ? 8 : 0,
      ),
      child: Align(
        alignment: attaching ? Alignment.centerLeft : Alignment.centerRight,
        child: TextFieldTapRegion(
          child: TapRegion(
            groupId: _menuRegion,
            onTapOutside: (_) => closeMenu(),
            child: SizedBox(
              width: attaching ? (external ? 208 : 248) : 296,
              child: attaching
                  ? attachmentMenu()
                  : EffortCard(
                      e!,
                      onChanged: saveEffort,
                      onConfig: () {
                        closeMenu();
                        chooseModel();
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget effortChip(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final e = endpoint!;
    final effort = selectedEffort(e);
    return TapRegion(
      groupId: _menuRegion,
      child: Tooltip(
        message: '模型与思考强度',
        child: AiPressable(
          key: const ValueKey('guga-ai-effort'),
          scale: .96,
          onTap: busy
              ? null
              : () {
                  if (effortOptions(e).isEmpty) {
                    closeMenu();
                    chooseModel();
                    return;
                  }
                  toggleMenu(_ComposerMenu.effort);
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    shortModel(e.model),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                ),
                if (effort != null)
                  Text(
                    ' ${effortLabels[effort]}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: effortColor(context, effort),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget attachments() => ComposerAttachments(
    items: _items,
    onRemove: _removeItem,
    onOpen: _openItem,
    onRetry: _process,
    onReorder: _reorderItems,
  );

  /// 底栏拉长后的一行：＋、草稿或提示、强度、发送。点文字开始打字。
  /// 属于底栏，[context] 是底栏的，按 App 主题取色。
  Widget compactBar(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final draft = input.text.trim().replaceAll('\n', ' ');
    return Material(
      type: MaterialType.transparency,
      child: Row(
        children: [
          const SizedBox(width: 4),
          TapRegion(
            groupId: _menuRegion,
            child: AiPressable(
              tooltip: '添加附件',
              onTap: busy ? null : attach,
              child: SizedBox.square(
                dimension: 44,
                child: Center(
                  child: Badge(
                    isLabelVisible: _shown.isNotEmpty,
                    label: Text('${_shown.length}'),
                    child: AiIcon(AiIcons.plus, size: 22, color: ink),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: GestureDetector(
              key: const ValueKey('guga-ai-input'),
              behavior: HitTestBehavior.opaque,
              onTap: beginTyping,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  draft.isNotEmpty
                      ? draft
                      : external
                      ? '粘贴 AI 回复…'
                      : session.messages.isEmpty
                      ? '问问课表'
                      : '继续提问',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    color: draft.isEmpty ? ios.secondary : ink,
                  ),
                ),
              ),
            ),
          ),
          if (endpoint != null)
            Expanded(
              flex: 6,
              child: Align(
                alignment: Alignment.centerRight,
                child: effortChip(context),
              ),
            ),
          sendButton(size: 34),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  BoxDecoration _cardDecoration(IosColors ios, double radius) => BoxDecoration(
    color: paper,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: ios.separator, width: .6),
    boxShadow: const [
      BoxShadow(color: Color(0x100F2545), blurRadius: 20, offset: Offset(0, 4)),
    ],
  );

  Widget _inputField({Key? key, required int maxLines, required String hint}) =>
      TextField(
        key: key,
        controller: input,
        focusNode: focus,
        autofocus: widget.autofocus,
        textInputAction: _turn != null ? TextInputAction.send : null,
        onSubmitted: _turn != null ? (_) => _enqueue() : null,
        minLines: 1,
        maxLines: maxLines,
        onTap: () {
          closeMenu();
          _yieldPhotos();
        },
        onTapOutside: (_) {
          if (!menuOpen && !_photosOpen) endTyping();
        },
        // 输入法里的剪贴板图片、表情图直接作为图片附件。
        contentInsertionConfiguration: aiBuiltinEnabled && !external
            ? ContentInsertionConfiguration(
                allowedMimeTypes: const [
                  'image/png',
                  'image/jpeg',
                  'image/webp',
                  'image/gif',
                ],
                onContentInserted: (content) {
                  final data = content.data;
                  if (data == null || data.isEmpty) {
                    notice('无法读取这张图片');
                  } else if (_canAddAttachment()) {
                    _importImages(raw: data);
                  }
                },
              )
            : null,
        contextMenuBuilder: aiBuiltinEnabled && !external
            ? (context, editable) => _PasteImageToolbar(
                editable: editable,
                onPasteImage: () {
                  editable.hideToolbar();
                  _pasteImage();
                },
              )
            : null,
        style: TextStyle(fontSize: 16, color: ink),
        decoration: InputDecoration.collapsed(
          hintText: hint,
          hintStyle: TextStyle(color: IosColors.of(context).secondary),
        ),
      );

  /// 打字时（或单独打开时）的输入卡。
  Widget composer({required bool small}) {
    final ios = IosColors.of(context);
    return RepaintBoundary(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_items.isNotEmpty) attachments(),
            if (_savable.isNotEmpty) _saveRow(ios),
            // 文字从底栏加号旁边移到卡片左上角，保持排版宽度，避免逐帧折行。
            AnimatedBuilder(
              animation: _expansion,
              builder: (_, child) {
                final folded = 1 - _expansion.value;
                return Transform.translate(
                  offset: Offset((AiDock.gap + 30) * folded, 6 * folded),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                    child: child,
                  ),
                );
              },
              child: _inputField(
                maxLines: small ? 2 : 5,
                hint: external ? '粘贴 AI 回复…' : '问问课表，或粘贴一条通知…',
              ),
            ),
            FadeTransition(
              opacity: docked ? _toolsOpacity : kAlwaysCompleteAnimation,
              child: _composerTools(ios, small: small),
            ),
          ],
        ),
      ),
    );
  }

  Widget _composerTools(IosColors ios, {required bool small}) => Padding(
    padding: EdgeInsets.fromLTRB(10, small ? 6 : 13, 10, 10),
    child: Row(
      children: [
        TapRegion(
          groupId: _menuRegion,
          child: AiPressable(
            tooltip: '添加附件',
            onTap: busy ? null : attach,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: ios.fill,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: AnimatedRotation(
                  turns: _photosOpen ? .125 : 0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  child: AiIcon(AiIcons.plus, size: 21, color: ink),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        if (_shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Text(
              '${_shown.length}/$_attachmentLimit',
              style: TextStyle(
                fontSize: 12.5,
                color: ios.secondary,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (endpoint != null)
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: effortChip(context),
            ),
          )
        else ...[
          const Spacer(),
          IconButton(
            tooltip: '粘贴',
            onPressed: () async {
              final data = await Clipboard.getData('text/plain');
              if (mounted) input.text = data?.text ?? '';
            },
            icon: Icon(Icons.content_paste_rounded, size: 20, color: ink),
          ),
        ],
        const SizedBox(width: 4),
        sendButton(),
      ],
    ),
  );

  // ───────────────────────── 消息 ─────────────────────────

  static const _tagColors = {
    '调课': Color(0xffc96f00),
    '修改考试': Color(0xffc96f00),
    '停课': Color(0xffd70015),
    '删除考试': Color(0xffd70015),
    '删除整门课': Color(0xffd70015),
    '冲突': Color(0xffd70015),
    '换教室': Color(0xff2f6fe4),
  };

  /// 回答末尾的变更卡用消息 [m] 找内容，回答过程中的确认卡用 [ask]。
  /// [bare] 时外面已经有卡片，不再画自己的底。
  Widget proposal(Data? m, [_TurnAsk? ask, bool bare = false]) {
    // 回答过程中的确认卡要能点，其余时候忙碌就锁住。
    final busy = ask == null && this.busy;
    final ios = IosColors.of(context);
    final list = ask?.items ?? pending[m]!;
    final selection = ask?.chosen ?? checked[m]!;
    final stale =
        (ask?.revision ?? stamps[m]) != store.revision || term.id != termId;
    var warnings = <String>[];
    if (!stale) {
      try {
        final copy = LocalTerm.read(term.toJson());
        for (final c in selection) {
          c.applyTo(copy);
        }
        final old = conflicts(events(term)).toSet();
        warnings = conflicts(
          events(copy),
        ).where((v) => !old.contains(v)).take(4).toList();
      } catch (_) {
        warnings = ['调整可能有冲突，请核对'];
      }
    }
    final rows = [for (final c in list) (c, describeChange(c, term))];
    final adds = rows
        .where((r) => !r.$1.deleting && r.$2.$3 == null || r.$2.$3 == '考试')
        .length;
    final drops = rows.where((r) => r.$1.deleting).length;
    final edits = rows.length - adds - drops;
    const green = Color(0xff1f8f3f), red = Color(0xffd70015);
    return Container(
      margin: EdgeInsets.only(top: bare ? 0 : 6),
      decoration: bare
          ? null
          : BoxDecoration(
              color: dark ? ios.cell : Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: ios.separator, width: .6),
            ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.calendar_month_outlined, size: 18, color: ink),
              const SizedBox(width: 6),
              Text(
                '课表变动 ${list.length} 项',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              for (final (n, sign, color) in [
                (adds, '+', green),
                (drops, '−', red),
                (edits, '~', const Color(0xffc96f00)),
              ])
                if (n > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      '$sign$n',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                  ),
            ],
          ),
          if (ask?.attachment ?? m?['attachmentProposal'] == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '依据附件内容，请核对课程、考试和时间。',
                style: TextStyle(fontSize: 13, color: ios.secondary),
              ),
            ),
          if (ask?.webInContext ?? m?['webInContext'] == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '这段对话里有网页内容，请核对课程、考试和时间。',
                style: TextStyle(fontSize: 13, color: ios.secondary),
              ),
            ),
          const SizedBox(height: 4),
          for (final (c, (title, detail, tag)) in rows)
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: busy || stale
                  ? null
                  : () => setState(() {
                      if (!selection.remove(c)) selection.add(c);
                    }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  children: [
                    Semantics(
                      checked: selection.contains(c),
                      child: Icon(
                        selection.contains(c)
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 22,
                        color: selection.contains(c)
                            ? Theme.of(context).colorScheme.primary
                            : ios.secondary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: c.deleting ? red : null,
                            ),
                          ),
                          Text(
                            detail,
                            style: TextStyle(
                              fontSize: 13,
                              color: ios.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Builder(
                      builder: (_) {
                        final label = tag ?? '新增';
                        final color = _tagColors[label] ?? green;
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: .12),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            label,
                            style: TextStyle(fontSize: 11.5, color: color),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          if (!stale && warnings.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 4),
              child: Row(
                children: [
                  Icon(Icons.shield_outlined, size: 15, color: green),
                  SizedBox(width: 4),
                  Text('没有时间冲突', style: TextStyle(fontSize: 13, color: green)),
                ],
              ),
            ),
          for (final w in warnings)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '时间冲突 · $w',
                style: const TextStyle(fontSize: 13, color: Colors.deepOrange),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                height: 44,
                child: TextButton(
                  style: TextButton.styleFrom(
                    backgroundColor: ios.fill,
                    foregroundColor: ink,
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                  ),
                  onPressed: busy
                      ? null
                      : () => ask == null ? ignore(m!) : ask.answer(false),
                  child: Text(ask == null ? '忽略' : '先不改'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: ink,
                      foregroundColor: paper,
                      disabledBackgroundColor: ios.fill,
                      shape: const StadiumBorder(),
                    ),
                    onPressed: busy || incognito || stale || selection.isEmpty
                        ? null
                        : () => ask == null ? apply(m!) : ask.answer(true),
                    child: Text(
                      incognito
                          ? '临时对话仅供预览'
                          : stale
                          ? '课表已变化，请重新生成'
                          : '${ask == null ? '应用' : '确认修改'} ${selection.length} 项',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget process(int index, Data m) {
    // A1 把使用时的名称快照存放在对应的提问上。打开历史时无需再读技能库。
    final question = aiBuiltinEnabled && index > 0
        ? session.messages[index - 1]
        : null;
    String? userSkills;
    if (question case {'role': 'user', 'userSkills': final List refs}) {
      final names = [
        for (final ref in refs)
          if (ref case {'name': final String name} when name.isNotEmpty) name,
      ];
      if (names.isNotEmpty) {
        final label = namedSkillRefs(question) == null ? '已加载' : '已选择';
        userSkills = '$label：${names.join("、")}';
      }
    }
    final next = session.messages.elementAtOrNull(index + 1);
    final hasCard =
        aiBuiltinEnabled &&
        LimitStop.read(m) != null &&
        (next == null || next['continues'] == m['runId']);
    return _savedProcess(m, userSkills, hideTasks: hasCard);
  }

  Widget _savedProcess(Data m, String? userSkills, {bool hideTasks = false}) {
    final tasks = AgentActions.readSteps(m['taskSteps']) ?? const <TaskStep>[];
    // 只列了清单时没有过程行，避免旧档兼容逻辑把更新清单又列成一次查询。
    final steps = tasks.isNotEmpty && m['processSteps'] == null
        ? <ProcessStep>[]
        : ProcessStep.read(m);
    if (steps.isNotEmpty || !hideTasks && tasks.isNotEmpty) {
      // 离开会话会撤销确认卡，重开存档时只更新显示，保留回查限制。
      if (m['pendingMemory'] == true && !_unresolved.containsKey(m)) {
        for (final (i, step) in steps.indexed) {
          if (step.waitingMemory) steps[i] = step.cancelled;
        }
      }
      final metrics = <String, int>{
        if (m['runMetrics'] case final Map data)
          for (final entry in data.entries)
            if (entry.key is String && entry.value is int)
              entry.key: entry.value,
      };
      return RunProgress(
        AgentRunView(
          metrics: metrics,
          processSteps: steps,
          tasks: hideTasks ? const [] : tasks,
          thinkingMs: m['thinkingMs'] is int
              ? m['thinkingMs']
              : metrics['firstTextMs'] ?? 0,
          seconds: (metrics['elapsedMs'] ?? 0) ~/ 1000,
          reasoning: m['reasoning'] is String ? m['reasoning'] : '',
          toolSteps: m['toolSteps'] is List
              ? (m['toolSteps'] as List).whereType<Data>().toList()
              : const [],
          sources: m['webSources'] is List
              ? (m['webSources'] as List).whereType<Data>().toList()
              : const [],
        ),
        key: ObjectKey(m),
        open: _processOpen[m],
        onChanged: (open) => _processOpen[m] = open,
        interrupted: m['failed'] == true || m['stopped'] == true,
        notice: m['insufficientEvidence'] == true
            ? '联网证据不足'
            : m['stopped'] == true
            ? '已停止'
            : m['failed'] == true
            ? '未完成'
            : null,
        details: (_) => _activityRecord(m, userSkills, inSheet: true),
      );
    }
    return _activityRecord(m, userSkills);
  }

  Widget _activityRecord(Data m, String? userSkills, {bool inSheet = false}) {
    final ios = IosColors.of(context);
    final List tools = m['tools'] ?? const [];
    final List activities = m['activities'] ?? tools;
    final failed =
        m['failed'] == true ||
        m['stopped'] == true ||
        m['insufficientEvidence'] == true;
    final metrics = m['runMetrics'];
    final ms = metrics is Map ? metrics['elapsedMs'] : null;
    final first = metrics is Map ? metrics['firstTextMs'] : null;
    final count = metrics is Map ? metrics['figures'] : null;
    final String? thought = m['reasoning'];
    final skill = aiBuiltinEnabled
        ? AiSkill.byName(m['skill'] as String?)
        : null;
    final List memories = aiBuiltinEnabled
        ? (m['memories'] ?? const [])
        : const [];
    final showSkill = skill != null && skill != AiSkill.free;
    if (!failed &&
        activities.isEmpty &&
        thought == null &&
        !showSkill &&
        userSkills == null &&
        memories.isEmpty &&
        ms == null) {
      return const SizedBox.shrink();
    }
    final open = opened.contains(m);
    final style = TextStyle(fontSize: 13, color: ios.secondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!inSheet)
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () =>
                setState(() => open ? opened.remove(m) : opened.add(m)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    failed
                        ? Icons.info_outline_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 15,
                    color: ios.secondary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      [
                        if (m['insufficientEvidence'] == true)
                          '联网证据不足'
                        else if (failed)
                          (m['stopped'] == true ? '已停止' : '未完成')
                        else
                          '已完成',
                        if (ms is int) '${(ms / 1000).toStringAsFixed(1)} 秒',
                        if (tools.isNotEmpty)
                          ms == null
                              ? '${tools.length} 次查询'
                              : '${tools.length} 次调用',
                        if (m['webSources'] case final List refs)
                          '${refs.length} 个来源',
                        if (memories.isNotEmpty) '引用了 ${memories.length} 条记忆',
                        if (thought != null) '思考过',
                      ].join(' · '),
                      style: style,
                    ),
                  ),
                  Icon(
                    open
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: ios.secondary,
                  ),
                ],
              ),
            ),
          ),
        if (open || inSheet)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: ios.separator, width: 2)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (skill != null && (userSkills == null || showSkill))
                  Text('技能 · ${skill.title}', style: style),
                if (userSkills != null) Text(userSkills, style: style),
                if (inSheet && ms is int)
                  Text(
                    '总耗时 · ${(ms / 1000).toStringAsFixed(1)} 秒',
                    style: style,
                  ),
                if (first is int)
                  Text(
                    '首次显示正文 · ${(first / 1000).toStringAsFixed(1)} 秒',
                    style: style,
                  ),
                if (metrics is Map) ...[
                  if (metrics['modelRequests'] case final int n when n > 0)
                    Text('模型请求 $n 次', style: style),
                  if (metrics['reviewRequests'] case final int n when n > 0)
                    Text(
                      '其中后台整理记忆 $n 次${metrics['reviewInputTokens'] != null ? ' · 输入 ${metrics['reviewInputTokens']}、输出 ${metrics['reviewOutputTokens']} token' : ''}',
                      style: style,
                    ),
                  if (metrics['compatibilityRetries'] case final int n
                      when n > 0)
                    Text('其中兼容重试 $n 次', style: style),
                  if (metrics['repairRequests'] case final int n when n > 0)
                    Text('其中图解修订 $n 次', style: style),
                  if (metrics['repairSucceeded'] case final int fixed
                      when fixed > 0 ||
                          metrics['safeDegraded'] != 0 ||
                          metrics['deliveryFailed'] != 0)
                    Text(
                      '修复成功 $fixed · 安全降级 ${metrics["safeDegraded"]} · 仍然失败 ${metrics["deliveryFailed"]}',
                      style: style,
                    ),
                  if (metrics['inspectionUs'] case final int us when us > 0)
                    Text(
                      '本地检查 ${(us / 1000).toStringAsFixed(1)} 毫秒，离屏 ${metrics["layoutFrames"]} 帧',
                      style: style,
                    ),
                  if (metrics['reportedTokens'] case final int n)
                    Text('供应商已报告 $n Token', style: style),
                  if (metrics['estimatedMicros'] case final int cost)
                    Text(
                      '模型费用估计 ${(cost / 1000000).toStringAsFixed(5)}',
                      style: style,
                    ),
                  if (metrics['firstFigureMs'] case final int t)
                    Text(
                      '首张图解就绪 · ${(t / 1000).toStringAsFixed(1)} 秒',
                      style: style,
                    ),
                ],
                if (count is int && count > 0)
                  Text('互动图解 · $count 张', style: style),
                for (final t in activities)
                  if (!inSheet || !tools.contains(t)) Text('$t', style: style),
                for (final mem in memories)
                  if (mem is Map)
                    Builder(
                      builder: (_) {
                        final id = mem['id'] is String
                            ? mem['id'] as String
                            : '';
                        final item = _memoryById[id];
                        final liveMem =
                            item != null &&
                                memoryEnabled &&
                                !incognito &&
                                term.id == termId &&
                                _buildMemoryPolicy().canAccessScope(
                                  scope: item.scope.name,
                                  itemSessionId: item.sessionId,
                                  itemWorkspaceId: item.workspaceId,
                                )
                            ? item
                            : null;
                        final cat =
                            liveMem?.category.title ??
                            (mem['category'] is String
                                ? mem['category'] as String
                                : '记忆');
                        // 优先按 ID 从加密记忆库读取；已删除或无原文时显示「已删除的记忆」
                        final body = liveMem?.text ?? '已删除或不可访问的记忆';
                        return Text('记忆 · [$cat] $body', style: style);
                      },
                    ),
                if (thought != null)
                  if (inSheet)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('查看思考摘要'),
                      children: [SelectableText(thought, style: style)],
                    )
                  else
                    SelectableText(thought, style: style),
              ],
            ),
          ),
      ],
    );
  }

  // 仅旧版本写入过 lesson 元数据。新回复统一经 Answer 在原围栏处渲染。
  Widget _storedLessonCard(LearningExample lesson, int index) => Padding(
    key: ValueKey('lesson-$index-${lesson.name}'),
    padding: const EdgeInsets.only(bottom: 12),
    child: replayLesson(
      lesson,
      GugaUiStateRegistry.scopeKey(
        workspaceId: termId,
        sessionId: session.id,
        messageId: 'm$index',
        cardId: 'lesson-${lesson.name}',
      ),
      activeUiRegistry,
    ),
  );

  String _displayReply(int index, Data message, String text) {
    final body = visibleReply(withoutPayload(text));
    if (!isReadOnlyReplay(message) || index == 0 || !body.contains('```')) {
      return body;
    }
    return ReplayDecoder().replayDrawings(body);
  }

  Widget _stoppedEntry(StoppedTurn stopped) {
    final ios = IosColors.of(context);
    final partial = stopped.partial.isEmpty
        ? ''
        : (aiBuiltinEnabled
              ? visibleReply(withoutPayload(stopped.partial))
              : withoutPayload(stopped.partial));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UserMessage(
          key: ObjectKey(stopped),
          text: stopped.text,
          sentAt: stopped.sentAt,
          images: stopped.images,
          loadImage: _image,
          onEdit: saving || external ? null : () => _editStopped(stopped),
        ),
        const SizedBox(height: 6),
        if (stopped.process case final record?) _savedProcess(record, null),
        if (partial.isNotEmpty) ...[
          Answer(
            partial,
            uiLanguage: stopped.uiLanguage,
            visualization: stopped.visualization,
            temporary: incognito,
            images: stopped.figureImages,
            stopped: true,
            toolSteps: stopped.toolSteps,
            sources: stopped.sources,
            verifiedLinks: stopped.sources.isEmpty
                ? null
                : _verifiedLinks(stopped.sources),
            term: stopped.localFigures ? term : null,
            capabilities: capabilityPolicy,
          ),
          const SizedBox(height: 6),
        ],
        if (stopped.process?['applicationNote'] case final String note)
          Text(
            '应用说明：$note',
            style: TextStyle(fontSize: 13, color: ios.secondary),
          ),
        if (stopped.reason case final reason? when reason != '已停止')
          Text(reason, style: TextStyle(fontSize: 13, color: ios.secondary)),
        Row(
          children: [
            Icon(Icons.stop_circle_outlined, size: 15, color: ios.secondary),
            const SizedBox(width: 6),
            if (stopped.process == null)
              Text('已停止', style: TextStyle(fontSize: 13, color: ios.secondary)),
            if (partial.isNotEmpty)
              IconButton(
                tooltip: '复制回答',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.copy_rounded, size: 17, color: ios.secondary),
                onPressed: () => Clipboard.setData(
                  ClipboardData(
                    text: aiBuiltinEnabled
                        ? copyableReply(
                            partial,
                            uiLanguage: stopped.uiLanguage,
                            sources: stopped.sources,
                            applicationNote:
                                stopped.process?['applicationNote'] as String?,
                          )
                        : withoutDataFigures(partial),
                  ),
                ),
              ),
            if (!external) ...[
              const SizedBox(width: 4),
              TextButton(
                onPressed: saving || _preparing
                    ? null
                    : () => _resendStopped(stopped),
                child: const Text('重新发送'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
      ],
    );
  }

  // 围栏先闭合时即可交互。流式内容和最终气泡共用本轮的控件读数。
  ({GugaUiStateRegistry registry, String scope})? _figureControls(
    String? messageId,
  ) {
    if (!aiBuiltinEnabled || messageId == null) {
      return null;
    }
    return (
      registry: activeUiRegistry,
      scope: GugaUiStateRegistry.scopeKey(
        workspaceId: termId,
        sessionId: session.id,
        messageId: messageId,
        cardId: 'guga',
      ),
    );
  }

  // 只定位本次勾选并已写入的考试。撤销、换课表或再次编辑后不沿用旧日期。
  DateTime? _appliedExamDay(Data message) {
    DateTime? first;
    for (final item in checked[message] ?? const <AiChange>{}) {
      final day = item.exam?.parsedDate;
      if (item.deleting || day == null || teachingWeekOf(term, day) == null) {
        continue;
      }
      if (first == null || day.isBefore(first)) first = day;
    }
    return first;
  }

  Widget _memoryAsk(Data m, PendingMemoryConfirmation action) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          const Text('记忆变更 · 5 分钟内有效'),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: SingleChildScrollView(child: Text(action.summary)),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => _resolveMemory(m, action, false),
                child: const Text('拒绝'),
              ),
              TextButton(
                onPressed: () => _resolveMemory(m, action, true),
                child: const Text('确认变更'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  /// 刚写入课表的回答：查看和撤销。
  List<Widget> _undoButtons(Data m) =>
      undo?.message == m && undo?.revision == store.revision
      ? [
          if (widget.onOpenSchedule != null)
            if (_appliedExamDay(m) case final day?)
              TextButton(
                onPressed: busy ? null : () => widget.onOpenSchedule!(day),
                child: const Text('在课表查看'),
              ),
          TextButton(onPressed: busy ? null : revert, child: const Text('撤销')),
        ]
      : const [];

  /// 没答完或格式不对时能做的事，只给最后一条。
  List<Widget> _retryButtons(int i, Data m) => [
    if (!external &&
        i == session.messages.length - 1 &&
        i > session.historyFrom &&
        m['failed'] == true &&
        canRetryAnswer(session, m))
      TextButton(
        onPressed: busy ? null : () => request(retryExplanation: m),
        child: const Text('重试回答'),
      )
    else if (!external &&
        LimitStop.read(m) == null &&
        (i < 1 || !session.messages[i - 1].containsKey('continues')) &&
        i == session.messages.length - 1 &&
        (m['failed'] == true || m['error'] != null))
      TextButton(
        onPressed: busy
            ? null
            : () {
                if (m['failed'] == true && i > 0) {
                  _restoreInput(session.messages[i - 1]);
                } else {
                  input.text = '请修正 JSON：${m["error"]}';
                }
              },
        child: Text(m['failed'] == true ? '恢复输入' : '修正格式'),
      ),
  ];

  Widget _limitProgress(int index, Data message, Data stop) {
    final rows = session.messages;
    final last = index == rows.length - 1;
    final followed = !last && rows[index + 1]['continues'] == message['runId'];
    final running = followed && index == rows.length - 2 && _turn != null;
    if (!last && !followed || last && index < session.historyFrom + 1) {
      return const SizedBox.shrink();
    }
    return LimitProgress(
      tasks: AgentActions.readSteps(message['taskSteps']) ?? const [],
      running: running,
      history: !last && !running,
      changed: last && stop['schedule'] != LimitStop.fingerprint(term),
      onContinue: busy || external
          ? null
          : () => request(continueFrom: message),
    );
  }

  Widget message(int i) {
    final m = session.messages[i];
    if (aiBuiltinEnabled && m['role'] == 'user' && m.containsKey('continues')) {
      return const SizedBox.shrink();
    }
    final language = savedUiLanguage(m['uiLanguage']);
    final user = m['role'] == 'user';
    final steps = m['toolSteps'] is List ? m['toolSteps'] as List : const [];
    final researched = m['agentSearch'] == true && m['webSources'] is List;
    final canFollowUp =
        m['agentSearch'] != true &&
        m['webQuery'] != true &&
        m['interrupted'] != true &&
        m['stopped'] != true &&
        _messageCanAct(m, i);
    final String text = m['content'];
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final small = TextStyle(color: ios.secondary, fontSize: 13);
    return Column(
      key: !user && i == session.messages.length - 1 && _turn == null
          ? _petAnswer
          : null,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (user)
          UserMessage(
            key: ObjectKey(m),
            text: originalInput(m),
            sentAt: m['sentAt'] is int ? m['sentAt'] as int : null,
            images: messageImages(m),
            loadImage: _image,
            onEdit: saving || external ? null : () => editMessage(i),
            onResend: saving || external ? null : () => resendMessage(i),
          )
        else ...[
          process(i, m),
          if (aiBuiltinEnabled)
            if (LearningExample.stored(m['lesson']) case final lesson?)
              _storedLessonCard(lesson, i),
          if (aiBuiltinEnabled && !researched && m['webSources'] is List)
            SearchReply(text, m['webSources'] as List)
          else
            Answer(
              aiBuiltinEnabled
                  ? _displayReply(i, m, text)
                  : withoutPayload(text),
              uiLanguage: language,
              visualization: m['visualization'] != false,
              studyBuilder: aiBuiltinEnabled
                  ? (body, index) => _studyReader(i, body, index)
                  : null,
              traceBuilder: aiBuiltinEnabled
                  ? (body, index) => _traceReader(i, body, index)
                  : null,
              question: switch (session.questionOf(m['runId'])) {
                final result? => QuestionCard.history(
                  result,
                  stopped: m['stopped'] == true,
                ),
                null => null,
              },
              toolSteps: steps,
              sources: researched ? m['webSources'] as List : const [],
              firstFigureKey: i == session.messages.length - 1 && _turn == null
                  ? _finishedFigure
                  : null,
              figureControls: _figureControls(m['runId'] as String? ?? 'm$i'),
              term: m['localFigures'] == false ? null : term,
              capabilities: capabilityPolicy,
              verifiedLinks: researched || m['webQuery'] == true
                  ? _verifiedLinks(m['webSources'] ?? const [])
                  : null,
              cardBuilder: aiBuiltinEnabled
                  ? (body, fallback) =>
                        _nativeCard(body, fallback, message: m, index: i)
                  : null,
              temporary: incognito,
              images: FigureImages.approved(m['figureImages']),
              stopped: m['stopped'] == true || m['interrupted'] == true,
              figureNumber: (source) =>
                  TurnHistory.figureNumber(session, i, source),
              onDraftPrompt: canFollowUp
                  ? (value) => _draftFromReplay(m, i, value)
                  : null,
              uiBuilder: aiBuiltinEnabled && isReadOnlyReplay(m)
                  ? (body, blockIndex, blockStreaming, fallback) =>
                        replayFigure(
                          body: body,
                          scope: GugaUiStateRegistry.scopeKey(
                            workspaceId: termId,
                            sessionId: session.id,
                            messageId: 'm$i',
                            cardId: 'ui$blockIndex',
                          ),
                          registry: activeUiRegistry,
                          cards: replayCards,
                          draft: !canFollowUp
                              ? null
                              : (value) => _draftFromReplay(m, i, value),
                          fallback: fallback,
                          term: term,
                          capabilities: capabilityPolicy,
                        )
                  : null,
            ),
          if (aiBuiltinEnabled)
            if (LimitStop.read(m) case final stop?) _limitProgress(i, m, stop),
          if (aiBuiltinEnabled && researched && steps.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: SearchReply('', m['webSources'] as List),
            ),
          if (aiBuiltinEnabled &&
              m['failed'] != true &&
              m['lesson'] == LearningExample.paths.name)
            StairsCheck(
              choice: _answers[m],
              onSelect: (n) {
                setState(() => _answers[m] = n);
                // 练习在最后一轮时给新出现的反馈留出空间。
                if (i == session.messages.length - 1) bottom();
              },
            ),
          if (aiBuiltinEnabled)
            for (final action
                in _confirmations[m] ?? const <PendingMemoryConfirmation>[])
              _memoryAsk(m, action),
          if (aiBuiltinEnabled)
            for (final (id, stamp) in chatSources(m))
              if (id != session.id)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '参考聊天记录 · ${_chatTitles[id] ?? DateTime.fromMillisecondsSinceEpoch(stamp).toLocal().toString().split(".").first}',
                    style: TextStyle(
                      fontSize: 12,
                      color: IosColors.of(context).secondary,
                    ),
                  ),
                ),
          ?_librarySources(m),
          for (final n in savedMemories[m] ?? const <SavedMemoryNotice>[])
            MemorySavedCard(
              notice: n,
              onEdit: () => editSavedMemory(n),
              onUndo: () => undoSavedMemory(n),
            ),
          if (pending.containsKey(m))
            proposal(m)
          else if (m['status'] case final String status)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(
                    status.startsWith('已应用')
                        ? Icons.check_circle_rounded
                        : Icons.info_outline_rounded,
                    size: 16,
                    color: status.startsWith('已应用')
                        ? const Color(0xff1f8f3f)
                        : ios.secondary,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      status == pendingOperationStatus
                          ? '原提案已过期，请重新生成'
                          : status,
                      style: small,
                    ),
                  ),
                ],
              ),
            ),
          if (m['applied'] case final List changes when m['status'] != '已撤销')
            for (final item in changes)
              Padding(
                padding: const EdgeInsets.only(left: 21),
                child: Text('$item', style: small.copyWith(fontSize: 12)),
              ),
          if (m['applicationNote'] case final String note)
            Text('应用说明：$note', style: small),
          if (m['stopped'] == true && !m.containsKey('processSteps'))
            Text('已停止', style: small),
          if (m['error'] != null && m['stopped'] != true)
            Text(m['error'], style: TextStyle(color: scheme.error)),
          Row(
            children: [
              if (!aiBuiltinEnabled ||
                  text.isNotEmpty ||
                  m['applicationNote'] != null ||
                  LimitStop.read(m) == null)
                IconButton(
                  tooltip: '复制回答',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 17,
                    color: ios.secondary,
                  ),
                  onPressed: () => Clipboard.setData(
                    ClipboardData(
                      text: aiBuiltinEnabled
                          ? copyableReply(
                              visibleReply(text),
                              applicationNote: m['applicationNote'] as String?,
                              uiLanguage: language,
                              sources: m['webSources'] is List
                                  ? m['webSources'] as List
                                  : const [],
                            )
                          : withoutDataFigures(text),
                    ),
                  ),
                ),
              ..._undoButtons(m),
              ..._retryButtons(i, m),
            ],
          ),
        ],
        if (i + 1 == session.compactedTo)
          TextButton(
            onPressed: contextPanel,
            child: Text(
              session.summary.isEmpty ? '以上内容不会再发送' : '已压缩前 ${i + 1} 条消息',
            ),
          ),
        SizedBox(height: user ? 6 : 14),
      ],
    );
  }

  Widget _nativeCard(
    String body,
    WidgetBuilder fallback, {
    Data? message,
    required int index,
  }) {
    if (message?['failed'] == true ||
        message?['externalTool'] == true ||
        (message == null &&
            _turn?.run.state.toolNames.any((n) => n.startsWith('mcp_')) ==
                true) ||
        message?['insufficientEvidence'] == true) {
      return const SizedBox.shrink();
    }
    final streaming = message == null;
    final researched = message?['agentSearch'] == true;
    final free = availabilityRequest('guga-card', body) != null;
    Widget render() {
      final canRead =
          term.id == termId && capabilityPolicy.allowsTool('find_free_time');
      final tools = streaming ? _turn?.run.state.tools : message['tools'];
      final queried =
          tools is List && tools.contains(toolNames['find_free_time']);
      if (free &&
          (!canRead ||
              researched ||
              ((streaming || !isReadOnlyReplay(message)) && !queried) ||
              message?['failed'] == true ||
              message?['insufficientEvidence'] == true)) {
        return const Text('本轮无法展示本机空档。');
      }
      final actions =
          message == null ||
              isReadOnlyReplay(message) ||
              !_messageCanAct(message, index)
          ? const GugaCardActions()
          : _cardActions(message, index);
      return GugaCardRenderer(
        raw: body,
        term: term,
        capabilities: capabilityPolicy,
        state: message != null && isReadOnlyReplay(message)
            ? replayCards
            : cardState!,
        workspaceId: termId,
        sessionId: session.id,
        messageId: 'm$index',
        runId: streaming ? _turn?.run.runId : message['runId'] as String?,
        allowFreeTime: canRead,
        streaming: streaming,
        actions: researched
            ? GugaCardActions(
                planButton: '预览与调整',
                onSaveStudyPlan: actions.onSaveStudyPlan,
              )
            : actions,
        fallback: fallback,
      );
    }

    return free
        ? ListenableBuilder(listenable: store, builder: (_, _) => render())
        : render();
  }

  Widget? _liveQuestion() {
    final owner = _foreground;
    if (owner == null) return null;
    final q = owner.question;
    if (q == null) {
      final result = owner.target.questionOf(owner.turn.run.runId);
      return result == null ? null : QuestionCard.history(result);
    }
    return QuestionCard(
      key: ObjectKey(q),
      request: q.request,
      draft: q.draft,
      expiresAt: q.expires,
      canSubmit: () => _canAnswer(owner, q),
      containsCredential: (value) =>
          TurnInput.containsCredential(profiles, value),
      onResult: (value) {
        if (_canAnswer(owner, q)) q.finish(value);
      },
    );
  }

  /// 等待状态与正文分开保存，避免正文里的对勾、阶段字样被误作进度。
  Widget streaming() => ValueListenableBuilder(
    valueListenable: live,
    builder: (_, progress, _) {
      final researched = progress.sources.isNotEmpty;
      final question = _liveQuestion();
      const language = UiLanguage.v2;
      return Column(
        key: _petAnswer,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RunProgress(
            progress,
            key: ValueKey(_turn?.run.runId),
            open: _runOpen,
            onChanged: (open) => _runOpen = open,
          ),
          if (progress.body.isNotEmpty || question != null)
            Answer(
              progress.body,
              question: question,
              toolSteps: progress.toolSteps,
              sources: progress.sources,
              streaming: true,
              firstFigureKey: _streamFigure,
              temporary: incognito,
              images: _turn?.run.figures.images ?? const {},
              onRenderError: _turn?.reply.recordRenderError,
              cardBuilder: aiBuiltinEnabled
                  ? (body, fallback) => _nativeCard(
                      body,
                      fallback,
                      index: session.messages.length,
                    )
                  : null,
              uiLanguage: language,
              visualization: _turn?.run.visualization ?? visualization,
              figureControls: _figureControls(_turn?.run.runId),
              term: _turn?.reply.localFigures == true ? term : null,
              capabilities: capabilityPolicy,
              verifiedLinks: researched
                  ? _verifiedLinks(progress.sources)
                  : null,
            ),
          if (_foreground case final owner?)
            ListenableBuilder(
              // 课表在别处变了，确认卡要立刻显示已过期。
              listenable: Listenable.merge([owner.ask, store]),
              builder: (_, _) => switch (owner.ask.value) {
                null => const SizedBox.shrink(),
                final ask when ask.plan != null => planProposal(ask.plan!, ask),
                final ask => proposal(null, ask),
              },
            ),
        ],
      );
    },
  );

  /// 复习计划的确认卡：按天列出排好的时间，可以先调整再保存。
  Widget planProposal(StudyPlan plan, _TurnAsk ask, [bool bare = false]) {
    final ios = IosColors.of(context);
    final open = plan.tasks.where((t) => !t.completed).toList();
    final done = plan.tasks.length - open.length;
    final editing = studyPlans?.byId(plan.id) != null;
    final byDay = <String, List<StudyTask>>{};
    for (final t in [
      ...open,
    ]..sort((a, b) => '${a.date}${a.start}'.compareTo('${b.date}${b.start}'))) {
      (byDay[t.date!] ??= []).add(t);
    }
    final minutes = open.fold(0, (n, t) => n + t.plannedMinutes);
    String day(String date) {
      final d = DateTime.parse(date);
      return '${d.month}月${d.day}日 周${timetableWeekdayNames[d.weekday - 1]}';
    }

    Widget pill(String label, VoidCallback onPressed) => SizedBox(
      height: 44,
      child: TextButton(
        style: TextButton.styleFrom(
          backgroundColor: ios.fill,
          foregroundColor: ink,
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 18),
        ),
        onPressed: onPressed,
        child: Text(label),
      ),
    );
    return Container(
      margin: EdgeInsets.only(top: bare ? 0 : 6),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: bare
          ? null
          : BoxDecoration(
              color: dark ? ios.cell : Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: ios.separator, width: .6),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.checklist_rounded, size: 18, color: ink),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  editing ? '修改 · ${plan.title}' : plan.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${open.length} 项 · ${minutes ~/ 60} 小时${minutes % 60 == 0 ? '' : ' ${minutes % 60} 分'}',
                style: TextStyle(fontSize: 13, color: ios.secondary),
              ),
            ],
          ),
          if (ask.attachment)
            Text(
              '依据附件内容，请核对计划和时间。',
              style: TextStyle(fontSize: 13, color: ios.secondary),
            ),
          for (final MapEntry(key: date, value: tasks) in byDay.entries) ...[
            const SizedBox(height: 10),
            Text(
              day(date),
              style: TextStyle(fontSize: 13, color: ios.secondary),
            ),
            for (final t in tasks)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 96,
                      child: Text(
                        '${t.start}–${t.end}',
                        style: const TextStyle(
                          fontSize: 14,
                          fontFeatures: [ui.FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '${t.subject} · ${t.title}',
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (done > 0) ...[
            const SizedBox(height: 10),
            Text(
              '已完成的 $done 项保留',
              style: TextStyle(fontSize: 13, color: ios.secondary),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              pill(editing ? '先不改' : '先不存', () => ask.answer(false)),
              const SizedBox(width: 8),
              // 改已有的计划时直接说想怎么改，不再打开整份调整。
              if (!editing) ...[
                pill('调整', () async {
                  final edited = await showModalBottomSheet<StudyPlan>(
                    context: context,
                    backgroundColor: Colors.transparent,
                    useSafeArea: true,
                    isScrollControlled: true,
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .86,
                      maxWidth: 600,
                    ),
                    builder: (_) => StudyPlanPreview(
                      plan: plan,
                      workspace: store,
                      revision: store.revision,
                      allowSave: true,
                      validFor: PlanConfirmation.lifetime,
                    ),
                  );
                  if (edited != null) ask.answer(edited);
                }),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: ink,
                      foregroundColor: paper,
                      shape: const StadiumBorder(),
                    ),
                    onPressed: () => ask.answer(plan),
                    child: Text(editing ? '保存修改' : '保存计划'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Set<String> _verifiedLinks(List sources) => {
    for (final source
        in sources.map(SearchSource.read).whereType<SearchSource>().take(16))
      source.uri.toString(),
  };

  // ───────────────────────── 空态 ─────────────────────────

  int remainingToday() {
    final day = schoolToday();
    final week = teachingWeekOf(term, day);
    if (week == null) return 0;
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    final clock =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final periods = term.periodsOn(day);
    return term.blocks.where((c) {
      if (c.weekday != day.weekday || !c.isActiveInWeek(week)) return false;
      final end =
          term.customClock(c)?.$2 ??
          periods.ends.elementAtOrNull(c.endSection - 1);
      return end == null || end.compareTo(clock) > 0;
    }).length;
  }

  String greeting() {
    final hour = DateTime.now().toUtc().add(const Duration(hours: 8)).hour;
    final hello = hour < 5
        ? '夜深了'
        : hour < 11
        ? '早上好'
        : hour < 13
        ? '中午好'
        : hour < 18
        ? '下午好'
        : '晚上好';
    if (!external && term.blocks.isEmpty && term.exams.isEmpty) {
      return '今天想学点什么？';
    }
    final n = remainingToday();
    return '$hello，${n > 0 ? '今天还有 $n 节课' : '今天没课了'}';
  }

  /// 今天还没上完的下一节课：「14:50 大学英语听说」。
  String? nextClass() {
    final day = calendarDate(schoolToday());
    final date = DateTime.parse(day);
    final week = teachingWeekOf(term, date);
    if (week == null) return null;
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    final clock =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final periods = term.periodsOn(date);
    (String, String)? best;
    for (final c in term.blocks) {
      if (c.weekday != date.weekday || !c.isActiveInWeek(week)) continue;
      final start =
          term.customClock(c)?.$1 ??
          periods.starts.elementAtOrNull(c.startSection - 1);
      if (start == null || start.compareTo(clock) <= 0) continue;
      if (best == null || start.compareTo(best.$1) < 0) best = (start, c.name);
    }
    return best == null ? null : '${best.$1} ${best.$2}';
  }

  /// 最近一场考试；没有待考就不显示，免得和标题重复说课表名。
  String? examLine() {
    final today = calendarDate(schoolToday());
    final next = term.exams.where((e) => e.date.compareTo(today) >= 0).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    if (next.isEmpty) return null;
    final e = next.first;
    final days = DateTime.parse(
      e.date,
    ).difference(DateTime.parse(today)).inDays;
    const week = ['一', '二', '三', '四', '五', '六', '日'];
    final when = days == 0
        ? '今天'
        : days == 1
        ? '明天'
        : '周${week[DateTime.parse(e.date).weekday - 1]}';
    return '$when有 ${e.name} 考试${days > 1 ? ' · 还有 $days 天' : ''}';
  }

  List<(AiIcons, String, VoidCallback)> _suggestions() {
    final preview = (AiIcons.book, '体验互动图解', () => showLessonPreview(context));
    return external
        ? [
            (AiIcons.edit, '复制课表提示词', copyPrompt),
            if (aiBuiltinEnabled) (AiIcons.book, '互动复习', studyHub),
            if (aiBuiltinEnabled) (AiIcons.server, '设置 AI 接口', settings),
            (AiIcons.import, '粘贴外部 AI 的回复', beginTyping),
            if (aiBuiltinEnabled) preview,
          ]
        : [
            (
              AiIcons.image,
              '识别课表截图或通知',
              () {
                input.text = '请识别图片中的课程和考试，整理为待确认的变动。';
                _selectSuggestion(AiSkill.scan);
                attach();
              },
            ),
            if (aiBuiltinEnabled) (AiIcons.book, '互动复习', studyHub),
            (
              AiIcons.clock,
              '找出下周的空闲时间',
              () {
                input.text = '下周有哪些至少连续两小时的空闲时间？';
                _selectSuggestion(AiSkill.freeTime);
                beginTyping();
              },
            ),
            (
              AiIcons.swap,
              '按通知调整课程',
              () {
                input.text = '我收到一条调课通知：';
                _selectSuggestion(AiSkill.adjust);
                beginTyping();
              },
            ),
            if (aiBuiltinEnabled) preview,
            if (term.exams.isNotEmpty)
              (
                AiIcons.exam,
                '按考试安排复习计划',
                () {
                  input.text = '查询未来两周的考试和空闲时间，生成一份可交互的 HTML 复习计划。';
                  _selectSuggestion(AiSkill.study);
                  beginTyping();
                },
              ),
          ];
  }

  Widget welcome(EdgeInsets pad) {
    final ios = IosColors.of(context);
    if (aiBuiltinEnabled && incognito) {
      return Center(
        child: SingleChildScrollView(
          padding: pad,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '临时对话',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.3,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                session.temporaryPersonalization
                    ? '可以参考记忆和旧对话。\n这次的内容不保存，也不会记住。'
                    : '不使用记忆和旧对话。\n这次的内容不保存，也不会记住。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.6,
                  color: ios.secondary,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final next = nextClass();
    final exam = next == null ? examLine() : null;
    final suggestions = _suggestions();
    // 让视口在布局阶段分配空白，避免随键盘高度逐帧重建问候语和建议项。
    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: pad,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(flex: 3),
                AiRise(
                  key: ValueKey('greet-${session.id}'),
                  child: Text(
                    greeting(),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -.2,
                    ),
                  ),
                ),
                if (next != null || exam != null) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: ios.fill,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text.rich(
                        TextSpan(
                          style: TextStyle(
                            fontSize: 12.5,
                            color: ios.secondary,
                          ),
                          children: [
                            TextSpan(text: next != null ? '下一节  ' : ''),
                            TextSpan(
                              text: next ?? exam,
                              style: TextStyle(
                                color: ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                const Spacer(flex: 4),
                // 打字时问候语留在原处，建议项随输入卡展开淡出，
                // 不会在输入卡上沿被切掉一半。只重建这一段的透明度和位移。
                AnimatedBuilder(
                  animation: _composerMotion,
                  builder: (context, child) {
                    final t = docked ? _shape.value : 0.0;
                    final fade = 1 - const Interval(0, .5).transform(t);
                    return IgnorePointer(
                      ignoring: t > .5,
                      child: Opacity(
                        key: const ValueKey('guga-welcome-suggestions'),
                        opacity: fade,
                        child: Transform.translate(
                          offset: Offset(0, 8 * (1 - fade)),
                          child: child,
                        ),
                      ),
                    );
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, (icon, label, onTap))
                          in suggestions.indexed)
                        AiRise(
                          key: ValueKey('sug-${session.id}-$i'),
                          delay: Duration(milliseconds: 60 + 40 * i),
                          child: AiPressable(
                            scale: .985,
                            onTap: busy ? null : onTap,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  AiIcon(
                                    icon,
                                    size: 21,
                                    color: ink.withValues(alpha: .8),
                                  ),
                                  const SizedBox(width: 15),
                                  Expanded(
                                    child: Text(
                                      label,
                                      style: const TextStyle(fontSize: 16),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ───────────────────────── 页面 ─────────────────────────

  @override
  Widget build(BuildContext context) => AiGlassScope(
    solid: livePet?.onStage,
    child: docked
        ? page(context)
        : AiBackdrop(
            push: ownPush,
            sink: ownSink,
            child: Builder(builder: page),
          ),
  );

  void _trackKeyboard(double keyboard, double drawerHeight) {
    if (_awaitKeyboard?.isActive == true && keyboard <= widget.bottomInset) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_awaitKeyboard?.isActive == true) _foldComposer();
      });
    }
    final dockBottom = math.max(0.0, widget.bottomInset - GugaDock.height);
    if (typing && keyboard > dockBottom && (!_photosOpen || _photosYield)) {
      sawKeyboard = true;
    }
    // 记住键盘高度，选图抽屉照这个高度出现，切换时输入框不跳。
    if (keyboard > _keyboardMemory && keyboard > 120) {
      _keyboardMemory = keyboard;
    }
    if (_photosYield && keyboard >= drawerHeight - 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_photosYield) _closePhotos();
      });
    }
    // 键盘退到底栏下沿时就可收拢，不必等待输入法最后几像素的回弹。
    if (typing &&
        sawKeyboard &&
        keyboard <= dockBottom &&
        docked &&
        !menuOpen &&
        !_photosOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && sawKeyboard && !menuOpen && !_photosOpen) endTyping();
      });
    }
  }

  /// 点空白处：收起选图抽屉或输入框。
  void _tapBlank() {
    if (_photosOpen) {
      final drawer = _drawerKey.currentState;
      drawer == null ? _closePhotos() : drawer.close();
      return;
    }
    if ((typing || focus.hasFocus) && !menuOpen) endTyping();
  }

  Widget _dockedComposer(
    IosColors ios,
    double inset,
    double keyboard,
    double bottom,
    Widget content,
  ) {
    final width = MediaQuery.sizeOf(context).width - 2 * inset;
    return AnimatedBuilder(
      animation: _composerMotion,
      child: content,
      builder: (_, child) {
        final t = _shape.value;
        final folded = AiDock.gap * (1 - t);
        final y = math.max(keyboard + 8, bottom + 8 - folded);
        final decoration = _cardDecoration(ios, 32 - 8 * t);
        // 右边缘不动。用实际内容高度和底栏高度插值，附件和多行草稿同样适用。
        final body = Padding(
          padding: EdgeInsets.only(bottom: GugaDock.height * (1 - t)),
          child: Align(
            heightFactor: t,
            alignment: Alignment.topRight,
            child: OverflowBox(
              fit: OverflowBoxFit.deferToChild,
              minWidth: width,
              maxWidth: width,
              alignment: Alignment.topRight,
              child: child,
            ),
          ),
        );
        return Padding(
          padding: EdgeInsets.fromLTRB(inset + folded, 0, inset, y),
          child: TextFieldTapRegion(
            key: const ValueKey('guga-composer-region'),
            child: GestureDetector(
              onTap: typing ? null : beginTyping,
              behavior: HitTestBehavior.opaque,
              child: IgnorePointer(
                ignoring: !typing,
                child: Opacity(
                  opacity: AiDock.handoff.transform(_composerMotion.value),
                  child: DecoratedBox(
                    decoration: decoration,
                    child: ClipRRect(
                      borderRadius: decoration.borderRadius!,
                      clipBehavior: t == 1 ? Clip.none : Clip.antiAlias,
                      child: body,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _contextHint() => AiGlass(
    radius: 16,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: contextPanel,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            '上下文较长 · 查看压缩选项',
            style: TextStyle(
              fontSize: 13,
              color: IosColors.of(context).secondary,
            ),
          ),
        ),
      ),
    ),
  );

  void _stand(bool on) {
    if (_petStanding == on && (widget.dock?.standing.value ?? on) == on) return;
    _petStanding = on;
    // 底栏和本页同一帧构建，等这一帧结束再通知它。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.dock?.standing.value = _petStanding;
    });
  }

  Widget page(BuildContext context) {
    final ios = IosColors.of(context);
    final safe = MediaQuery.viewPaddingOf(context);
    final top = safe.top;
    final height = MediaQuery.sizeOf(context).height;
    final drawerHeight = _drawerHeight(height, safe.bottom);
    _sheetSpace = height - top;
    final hasStopped = _stopped != null && _stopped!.sessionId == session.id;
    final storedCount =
        session.messages.length -
        (hasStopped && _replacesStopped(_stopped!) ? 2 : 0);
    final empty = session.messages.isEmpty && _turn == null && !hasStopped;
    // 换了会话（新对话、打开历史）时直接切换；同一会话发出第一条消息才淡化。
    final sessionChanged = _pageSession != null && _pageSession != session.id;
    _pageSession = session.id;
    final still = MediaQuery.disableAnimationsOf(context);
    final livePet = this.livePet;
    // 屏幕太矮时，对话里不放她。
    final petRoom = livePet != null && (empty || height >= 600);
    final withComposer =
        !petRoom &&
        (!docked || (widget.active && (typing || _composerMotion.value > 0)));
    final base = docked ? widget.bottomInset : safe.bottom;
    // 常驻输入框占去的高度也算进底部。
    final lift = base + 8 + (petRoom ? LivePetScene.composerHeight + 8 : 0);
    _stand(petRoom);
    if (petRoom) {
      _edgesSoon();
      _restWords(
        empty || _turn != null || hasStopped || composing || _petOpen.value
            ? null
            : _petLast,
      );
    }
    final showPet =
        livePet == null &&
        (empty || (docked ? typing : focus.hasFocus)) &&
        pet != 'off' &&
        !menuOpen &&
        widget.active &&
        (!docked || widget.fieldShown || typing);
    final inset = docked ? 16.0 : 12.0;
    // 输入卡收到底栏时高度刚好是 base，移除它时补回相同的留白。
    final hasQueue = aiBuiltinEnabled && session.hasQueuedMessages;
    final reserve = withComposer || hasQueue ? 0.0 : base;
    final pad = empty
        // 欢迎区本身已从 top + 56 开始，这里只补上原来多出的 8。
        ? EdgeInsets.fromLTRB(18, 8, 18, reserve + (showPet ? 74 : 22))
        : EdgeInsets.fromLTRB(
            18,
            petRoom ? 38 : 12,
            18,
            petRoom ? lift + 20 : reserve + (docked ? 8 : 2),
          );

    // 只让输入卡外的留白跟随键盘。当前页面内容变化时这两个局部缓存也会更新。
    final showBar = widget.showBack && !widget.fieldShown && !typing;
    late final bar = AiGlass(
      radius: 24,
      raised: true,
      child: SizedBox(height: 48, child: compactBar(context)),
    );
    late final regular = composer(small: false);
    late final compact = composer(small: true);
    final menuBarrier = menuOpen
        ? Listener(
            behavior: HitTestBehavior.opaque,
            child: _menu == _ComposerMenu.effort
                ? BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 3, sigmaY: 3),
                    child: ColoredBox(color: paper.withValues(alpha: .2)),
                  )
                : null,
          )
        : null;
    final menu = menuOpen
        ? SingleChildScrollView(
            primary: false,
            child: composerMenu(withComposer: withComposer || petRoom),
          )
        : null;
    Widget chatLayout({required List<Widget> children}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: Stack(children: children)),
        if (hasQueue && !petRoom)
          Builder(
            builder: (ctx) => _queueArea(
              ctx,
              bottom: withComposer
                  ? 0
                  : math.max(base, MediaQuery.viewInsetsOf(ctx).bottom),
            ),
          ),
        // 有附件时保留缩略图和滚动位置，重新弹出键盘的首帧无需再创建整条图片列表。
        if (withComposer || !petRoom && _items.isNotEmpty)
          Offstage(
            offstage: !withComposer,
            child: TickerMode(
              enabled: withComposer,
              child: ExcludeFocusTraversal(
                excluding: !withComposer,
                child: ValueListenableBuilder<double>(
                  valueListenable: _sheetPx,
                  builder: (context, sheet, _) {
                    final keyboard = withComposer
                        ? MediaQuery.viewInsetsOf(context).bottom
                        : 0.0;
                    if (withComposer) _trackKeyboard(keyboard, drawerHeight);
                    // 输入法动画的首尾几帧比底栏矮，保持原位直到键盘追上输入框。
                    final bottom = _photosOpen
                        ? math.max(keyboard, math.min(sheet, drawerHeight))
                        : math.max(base, keyboard);
                    // 底栏模式量到键盘高度后，一次输入只选一次，键盘升到一半时
                    // 不再换一套内边距和行数。
                    final small = docked && _keyboardMemory > 120
                        ? _compactLocked ??= height - _keyboardMemory < 450
                        : height - keyboard < 450;
                    final content = small ? compact : regular;
                    if (docked) {
                      return _dockedComposer(
                        ios,
                        inset,
                        keyboard,
                        bottom,
                        content,
                      );
                    }
                    return Padding(
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, bottom + 8),
                      child: TextFieldTapRegion(
                        key: const ValueKey('guga-composer-region'),
                        child: showBar
                            ? bar
                            : DecoratedBox(
                                decoration: _cardDecoration(ios, 24),
                                child: content,
                              ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
    Widget messages() => Listener(
      onPointerDown: (_) => _pointerDown = true,
      onPointerUp: (_) => _releasePointer(),
      onPointerCancel: (_) => _releasePointer(),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (event) =>
            event.depth == 0 && _onScrollMetrics(event.metrics),
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) =>
              event.depth == 0 && _onScrollNotification(event),
          child: FigureThumbnailScope(
            session: !incognito && aiBuiltinEnabled ? session.id : null,
            active: widget.active,
            approved: (url) =>
                _turn?.run.figures.images.contains(url) == true ||
                hasStopped && _stopped?.figureImages.contains(url) == true ||
                session.messages.any(
                  (m) =>
                      m['role'] == 'assistant' &&
                      m['figureImages'] is List &&
                      (m['figureImages'] as List).take(40).contains(url),
                ),
            child: Builder(
              builder: (context) {
                // 输入卡和待发区会自行避让。收起时让图内编辑框看到真实视口，
                // 浮动底栏被键盘盖住的部分不重复计入列表末尾留白。
                final keyboard = withComposer || hasQueue || petRoom
                    ? 0.0
                    : MediaQuery.viewInsetsOf(context).bottom;
                return Padding(
                  padding: EdgeInsets.only(bottom: keyboard),
                  child: ChatTimeline(
                    key: ValueKey(session.id),
                    controller: scroll,
                    padding: pad.copyWith(
                      bottom: pad.bottom - math.min(reserve, keyboard),
                    ),
                    count: storedCount + (_turn != null || hasStopped ? 1 : 0),
                    buildEntry: (_, i) => i < storedCount
                        ? message(i)
                        : (_turn != null
                              ? streaming()
                              : _stoppedEntry(_stopped!)),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop:
          !saving &&
          !menuOpen &&
          !_photosOpen &&
          !(docked && typing) &&
          !(petRoom && !empty && _petOpen.value),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_photosOpen) {
          final drawer = _drawerKey.currentState;
          drawer == null ? _closePhotos() : drawer.collapseOrClose();
        } else if (menuOpen) {
          closeMenu();
        } else if (docked && typing) {
          endTyping();
        } else if (petRoom && _petOpen.value) {
          _petOpen.value = false;
        }
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: paper,
        body: Stack(
          children: [
            Positioned.fill(
              child: chatLayout(
                children: [
                  Positioned.fill(
                    top: empty ? 0 : top + 56,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _tapBlank,
                      child: petRoom
                          ? const SizedBox.expand()
                          // 欢迎区和对话的内容区上沿都在 top + 56，发出第一条消息时
                          // 两者在原位交叉淡化，容器不跳。
                          : Padding(
                              padding: EdgeInsets.only(
                                top: empty ? top + 56 : 0,
                              ),
                              child: AnimatedSwitcher(
                                duration: sessionChanged || still
                                    ? Duration.zero
                                    : const Duration(milliseconds: 220),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                layoutBuilder: (current, previous) => Stack(
                                  fit: StackFit.expand,
                                  children: [...previous, ?current],
                                ),
                                transitionBuilder: (child, animation) =>
                                    FadeTransition(
                                      opacity: animation,
                                      child: SlideTransition(
                                        position: Tween(
                                          begin: const Offset(0, -.015),
                                          end: Offset.zero,
                                        ).animate(animation),
                                        child: child,
                                      ),
                                    ),
                                child: empty
                                    ? KeyedSubtree(
                                        key: ValueKey('welcome-${session.id}'),
                                        child: welcome(pad),
                                      )
                                    : KeyedSubtree(
                                        // 对话列表只能有一份：它的滚动控制器和内部 GlobalKey 不能同时挂两次，
                                        // 换会话时由 ChatTimeline 自己按会话重建。
                                        key: const ValueKey('chat'),
                                        child: messages(),
                                      ),
                              ),
                            ),
                    ),
                  ),
                  if (petRoom)
                    Positioned.fill(
                      child: LivePetScene(
                        controller: livePet,
                        mood: mood,
                        active: widget.active,
                        chat: !empty,
                        open: _petOpen,
                        asking: _asking,
                        talk: _petTalk,
                        log: (_) => messages(),
                        title: session.title,
                        status: _petStatusBubble(livePet),
                        paper: paper,
                        top: top + 56,
                        bottom: base + 8,
                        menu: menu,
                        menuBarrier: menuBarrier,
                        composer: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasQueue) _queueArea(context, bottom: 0),
                            _petComposer(small: height < 700),
                          ],
                        ),
                        lift: _sheetPx,
                        liftMost: _photosOpen ? drawerHeight : 0,
                        onKeyboard: (keyboard) =>
                            _trackKeyboard(keyboard, drawerHeight),
                        onReveal: _revealLog,
                        speech: petSpeech,
                        onInteract: onLivePetInteract,
                        onDismissSpeech: dismissPetSpeech,
                        onMiss: _tapBlank,
                      ),
                    ),
                  // 正文可以从悬浮底栏下方滚过，仅在列表末尾为最后一条消息留出空间。
                  if (!empty && !withComposer && !petRoom && !hasQueue)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: lift,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                paper.withValues(alpha: 0),
                                paper.withValues(alpha: .72),
                                paper,
                              ],
                              stops: const [0, .42, .72],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (!empty && !typing && !menuOpen)
                    Positioned(
                      bottom: withComposer ? 4 : lift + 4,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: ValueListenableBuilder(
                          valueListenable: _showLatest,
                          builder: (context, show, _) =>
                              !show || petRoom && !_petOpen.value
                              ? const SizedBox.shrink()
                              : AiGlass(
                                  radius: 24,
                                  menu: true,
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: IconButton(
                                      tooltip: '跳到最新回复',
                                      icon: const Icon(
                                        Icons.arrow_downward_rounded,
                                        size: 20,
                                      ),
                                      onPressed: _toLatest,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  if (empty && !petRoom)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: top + 62,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [paper, paper.withValues(alpha: 0)],
                              stops: const [.55, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: top + 6,
                    left: 14,
                    right: 14,
                    child: Row(
                      children: [
                        if (widget.showBack)
                          const AiGlass(radius: 22, child: BackButton()),
                        glassButton(
                          AiIcons.menu,
                          '对话列表',
                          saving ? null : sidebar,
                          key: const ValueKey('guga-ai-sidebar'),
                        ),
                        Expanded(child: Center(child: titlePill())),
                        SizedBox(
                          height: 44,
                          child: AiGlass(
                            radius: 22,
                            // 成对按钮按下只压暗，不缩放。
                            child: Row(
                              children: [
                                AiPressable(
                                  scale: 1,
                                  radius: 22,
                                  tooltip: _blankChat
                                      ? (incognito ? '退出临时对话' : '临时对话')
                                      : '新对话',
                                  onTap: saving
                                      ? null
                                      : _blankChat
                                      ? toggleIncognito
                                      : () =>
                                            switchSession(ChatSession(termId)),
                                  child: SizedBox(
                                    width: aiBuiltinEnabled ? 44 : 46,
                                    height: 44,
                                    child: Center(
                                      child: AiIcon(
                                        _blankChat
                                            ? AiIcons.temporary
                                            : AiIcons.edit,
                                        color: _blankChat && incognito
                                            ? Theme.of(
                                                context,
                                              ).colorScheme.primary
                                            : ink,
                                      ),
                                    ),
                                  ),
                                ),
                                AiPressable(
                                  scale: 1,
                                  radius: 22,
                                  tooltip: '更多',
                                  onTap: saving ? null : more,
                                  child: SizedBox(
                                    width: aiBuiltinEnabled ? 44 : 46,
                                    height: 44,
                                    child: Center(
                                      child: AiIcon(AiIcons.more, color: ink),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!petRoom && menuBarrier != null)
                    Positioned.fill(child: menuBarrier),
                  // 小咕嘎悬在输入框上沿，轨道不为正文留空，只有角色和气泡响应触摸。
                  AnimatedBuilder(
                    animation: _expansion,
                    child: TextFieldTapRegion(
                      child: buildPetRail(visible: showPet),
                    ),
                    builder: (_, child) {
                      final folded = 1 - _expansion.value;
                      return Positioned(
                        left: inset + 18 + (AiDock.gap - 4) * folded,
                        right: inset + 18 - 4 * folded,
                        bottom: withComposer ? -3 : base - 3,
                        child: child!,
                      );
                    },
                  ),
                  if (!petRoom)
                    Builder(
                      key: const ValueKey('guga-composer-stack'),
                      builder: (context) => Positioned(
                        top: menuOpen ? top + 4 : null,
                        left: inset,
                        right: inset,
                        bottom: withComposer ? 0 : (showPet ? base + 56 : lift),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.end,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!external &&
                                !busy &&
                                !menuOpen &&
                                tokens > _contextWindow * .75)
                              Center(
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: _contextHint(),
                                ),
                              ),
                            if (menu != null) Flexible(child: menu),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_photosOpen)
              Positioned(
                top: top,
                left: 0,
                right: 0,
                bottom: 0,
                child: PhotoDrawer(
                  key: _drawerKey,
                  library: _photoLibrary,
                  thumbs: _thumbs,
                  controller: _sheet,
                  half: (drawerHeight / _sheetSpace).clamp(.2, .9),
                  instant: _photosInstant,
                  selected: [
                    for (final i in _shown)
                      if (i.photo case final p?) p.id,
                  ],
                  remaining: _remainingAttachments,
                  original: _originalImages,
                  onOriginal: _setOriginal,
                  onToggle: _togglePhoto,
                  onClose: _closePhotos,
                  onDone: () {
                    final drawer = _drawerKey.currentState;
                    drawer == null ? _closePhotos() : drawer.close();
                  },
                  onCamera: () => _pickSystemImages(true),
                  onSystemPicker: () {
                    _closePhotos();
                    _pickSystemImages(false);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 立绘小咕嘎的状态：名字、小圆点和正在做什么。
  Widget _livePetStatus(LivePetController pet) => ValueListenableBuilder(
    valueListenable: pet.label,
    builder: (context, label, _) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          incognito ? '临时对话' : '小咕嘎',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 8),
        _petDot(),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              color: IosColors.of(context).secondary,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _titleText() => Text(
    incognito ? '临时对话' : (session.title.isEmpty ? '咕嘎 AI' : session.title),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
  );

  bool get _blankChat =>
      aiBuiltinEnabled &&
      session.messages.isEmpty &&
      !session.choiceLocked &&
      _turn == null &&
      _stopped == null &&
      !session.hasQueuedMessages &&
      session.pendingTask == null;

  Future<void> _choosePersonalization() async {
    if (!_blankChat || !incognito || _preparing || saving) return;
    final target = session;
    final selected = await showAiMenu<bool>(
      context,
      top: MediaQuery.paddingOf(context).top + 54,
      centered: true,
      entries: [
        AiMenuEntry(
          true,
          '使用个性化',
          Icons.check,
          subtitle: '参考长期记忆和旧对话',
          checked: target.temporaryPersonalization,
        ),
        null,
        AiMenuEntry(
          false,
          '不使用',
          Icons.check,
          subtitle: '记忆和旧对话都不会发送',
          checked: !target.temporaryPersonalization,
        ),
      ],
    );
    if (!mounted ||
        selected == null ||
        !identical(session, target) ||
        !_blankChat ||
        _preparing ||
        saving ||
        !incognito) {
      return;
    }
    setState(() => target.temporaryPersonalization = selected);
  }

  Widget titlePill() {
    if (aiBuiltinEnabled && incognito) {
      final editable = _blankChat;
      final sub = IosColors.of(context).secondary;
      final pill = AiGlass(
        radius: 22,
        child: Container(
          height: 44,
          constraints: const BoxConstraints(maxWidth: 190),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '临时对话',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      session.temporaryPersonalization ? '个性化：开' : '个性化：关',
                      style: TextStyle(fontSize: 11.5, height: 1.2, color: sub),
                    ),
                    if (editable) ...[
                      const SizedBox(width: 2),
                      Icon(Icons.keyboard_arrow_down, size: 11, color: sub),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      if (!editable) return pill;
      return AiPressable(
        radius: 22,
        onTap: _choosePersonalization,
        child: pill,
      );
    }
    final pet = livePet;
    if (pet == null ||
        session.messages.isEmpty &&
            _turn == null &&
            _stopped?.sessionId != session.id) {
      return _titleGlass(pet == null ? _titleText() : _livePetStatus(pet));
    }
    // 面对面时和首页一样显示状态；抽屉展开后她的头占着这里，标题在抽屉上。
    return ValueListenableBuilder(
      valueListenable: _petOpen,
      builder: (_, open, _) => MediaQuery.sizeOf(context).height < 600
          ? _titleGlass(_titleText())
          : IgnorePointer(
              ignoring: open,
              child: ExcludeSemantics(
                excluding: open,
                child: AnimatedOpacity(
                  opacity: open ? 0 : 1,
                  duration: const Duration(milliseconds: 180),
                  child: _titleGlass(_livePetStatus(pet)),
                ),
              ),
            ),
    );
  }

  Widget _titleGlass(Widget child) => GestureDetector(
    onTap: session.messages.isEmpty || saving || incognito ? null : rename,
    child: AiGlass(
      radius: 22,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 190),
          child: child,
        ),
      ),
    ),
  );
}

/// 长按输入框的菜单：剪贴板里有图片时多一项「粘贴图片」。
class _PasteImageToolbar extends StatefulWidget {
  const _PasteImageToolbar({
    required this.editable,
    required this.onPasteImage,
  });
  final EditableTextState editable;
  final VoidCallback onPasteImage;

  @override
  State<_PasteImageToolbar> createState() => _PasteImageToolbarState();
}

class _PasteImageToolbarState extends State<_PasteImageToolbar> {
  bool _image = false;

  @override
  void initState() {
    super.initState();
    ImageImport.clipboardHasImage().then((v) {
      if (mounted && v) setState(() => _image = true);
    });
  }

  @override
  Widget build(BuildContext context) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: widget.editable.contextMenuAnchors,
        buttonItems: [
          ...widget.editable.contextMenuButtonItems,
          if (_image)
            ContextMenuButtonItem(
              label: '粘贴图片',
              onPressed: widget.onPasteImage,
            ),
        ],
      );
}
