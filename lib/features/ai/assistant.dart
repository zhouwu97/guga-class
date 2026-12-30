import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'decision_diagnostics.dart';
import 'files/composer_attachments.dart';
import 'files/document.dart' show SelectedDocument, maxPdfPageImages;
import 'files/library_page.dart';
import 'files/library_store.dart';
import 'files/image_import.dart';
import 'files/photo_drawer.dart';
import 'files/photo_library.dart';
import 'files/picker.dart';
import 'files/pdf_page_picker.dart';
import 'files/pdf_reading.dart';
import 'mcp/mcp.dart';
import 'task_settings.dart';
import 'task_recovery.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:markdown/markdown.dart' as md;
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
import 'answer_format.dart';
import 'chat_timeline.dart';
import 'conversation_search.dart';
import 'components/availability_binding.dart' show availabilityRequest;
import 'components/card_state.dart';
import 'components/cards.dart';
import 'components/renderer.dart';
import 'figure_images.dart';
import 'generative_ui/figure_context.dart' show HistoryFigure;
import 'generative_ui/figure_notice.dart' show FigureNotice;
import 'generative_ui/replay.dart';
import 'generative_ui/replay_decoder.dart';
import 'generative_ui/lesson.dart';
import 'generative_ui/lesson_view.dart';
import 'generative_ui/lang/lang_view.dart' show FigureThumbnailScope;
import 'generative_ui/lang/render_probe.dart';
import 'generative_ui/lang/reply_blocks.dart' show replyBlocks;
import 'study/course.dart' show StudyBook;
import 'files/pdf_explanation.dart';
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
import 'memory/memory_filter.dart'
    show containsPrivateDetails, containsSensitiveMemory;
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

part 'attachment_host.dart';
part 'chat_composer.dart';
part 'chat_dock.dart';
part 'chat_layout.dart';
part 'chat_scroll.dart';
part 'chat_sidebar.dart';
part 'chat_welcome.dart';
part 'library_flow.dart';
part 'memory_confirmations.dart';
part 'memory_host.dart';
part 'message_actions.dart';
part 'files/pdf_consent.dart';
part 'message_editing.dart';
part 'message_process.dart';
part 'message_view.dart';
part 'panels.dart';
part 'proposal_cards.dart';
part 'queue_host.dart';
part 'session_lifecycle.dart';
part 'session_menu.dart';
part 'settings_panel.dart';
part 'pet_face.dart';
part 'pet_host.dart';
part 'study_host.dart';
part 'turn_actions.dart';
part 'turn_host.dart';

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
  // 只关联主动引用的草稿。附件说明保留到清空，题卡按引用片段判断。
  StudyQuote? _studyQuote;
  ({String run, int epoch})? _lastDocumentFigure;
  // 只识别本页刚生成的回答。切换会话或资料接收方后不可重新取用。
  ({
    int epoch,
    String run,
    WeakReference<ChatSession> chat,
    WeakReference<Data> answer,
    WeakReference<Data> source,
    SelectedDocument document,
    bool canQuoteAnswer,
    String? previous,
    WeakReference<AiProfiles> recipient,
  })?
  _lastPdfLesson;
  // 只记住本次输入开始时的可见题面。弱引用与当次讲解共用身份，不延长会话寿命。
  ({WeakReference<Data> answer, String? prompt})? _questionAtFocus;
  _StudyTopic? _studyTopic;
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
  final _items = <ComposerItem>[];
  int _attachmentDraft = 0;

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
  int get _usedAttachments =>
      _shown.fold(0, (total, item) => total + 1 + (item.data?.pageCount ?? 0));
  int get _remainingAttachments => _attachmentLimit - _usedAttachments;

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
  ChatTurn? get _turn => _foreground?.turn;
  StoppedTurn? _stopped;
  Data? _restoredQuestion;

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

  int periodicReviewTurns = 0;
  AiCapabilityPolicy capabilityPolicy = AiCapabilityPolicy(
    disabled: AiCapability.values.toSet(),
  );
  ProviderConsentStore providerConsents = ProviderConsentStore();
  final Map<String, MemoryItem> _memoryById = {};
  int _memoryEpoch = 0;
  // 普通切换只结束当前页面访问。后台任务还要在提交前核对期间是否撤过权。
  int _accessEpoch = 0;
  final _pendingDeliveries = <ChatTurn, _PendingDelivery>{};
  AgentBudget? _activeBudget;
  bool get _preparing => _activeBudget != null;
  // 只有前台回答收尾时可以等待上一轮，准备请求时不能等自己。
  _PageTurn? _savingTurn;
  bool get _requestBlocked =>
      _preparing && (_savingTurn == null || _savingTurn!.waitingAction != null);
  bool _previewing = false;
  final _confirmations = _MemoryConfirmations();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _handleSessionLifecycle(state);

  void _workspaceChanged() {
    if ((livePet != null) != _wantsLivePet) setState(_syncLivePet);
    if (term.id != termId) _invalidateSessionAccess(rebuild: true);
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
      _questionAtFocus = null;
      final reply = _lastPdfLesson?.answer;
      final answer = reply?.target;
      if (focus.hasFocus &&
          input.text.isEmpty &&
          !incognito &&
          reply != null &&
          answer != null &&
          identical(answer, session.messages.lastOrNull)) {
        _questionAtFocus = (
          answer: reply,
          prompt: _studies.activeQuestion(answer),
        );
      }
      if (!focus.hasFocus && typing && docked && !menuOpen && !_photosOpen) {
        sawKeyboard = false;
        setState(() => typing = false);
      } else if (focus.hasFocus && _petStanding && docked && !typing) {
        beginTyping();
      } else if (mounted) {
        setState(() {});
      }
    });
    var hadText = input.text.isNotEmpty;
    input.addListener(() {
      if (hadText && input.text.isEmpty) _questionAtFocus = null;
      hadText = input.text.isNotEmpty;
      final quote = _studyQuote;
      if (quote != null && !quote.retained(input.text)) {
        _studyQuote = null;
        _studyTopic = null;
      }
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

  Completer<void>? _reviewWait;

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
      _invalidateSessionAccess();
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
      _invalidateSessionAccess(preserveSummary: true, keepReviews: true);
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
            _invalidateSessionAccess();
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
    _invalidateSessionAccess();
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

  Future<void> editMessage(int index) => _rewriteMessage(index, ask: true);

  /// 原样重发这条消息（连同本机还在的原图），替换它之后的对话。
  Future<void> resendMessage(int index) => _rewriteMessage(index, ask: false);

  void stop() {
    _queue.pause();
    final captured = _captureRunning();
    _abortTurn(userStop: true);
    if (mounted) setState(() => _stopped = captured);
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
      // 仅沿用断点或同一次中断问题上已有的引用标记，不恢复标题延续权限。
      final source = replace ? target.messages[index] : checkpoint;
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
            'studyIntent': source['studyIntent'],
            'studySpans': source['studySpans'],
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
    ({String question, FigureOrigin origin})? followUp,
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
    // 整份图文有独立的发送确认。非本次草稿、已有预算及普通附件沿用原时限。
    final wholePages =
        queued == null &&
            !directReply &&
            !compress &&
            edit == null &&
            retryExplanation == null &&
            continueFrom == null &&
            !external
        ? files.fold<int>(0, (sum, f) {
            final doc = f.content;
            return sum +
                (doc is SelectedDocument && doc.unit == '页' ? doc.length : 0);
          })
        : 0;
    AgentBudget newBudget() => wholePages == 0
        ? AgentBudget(policy: profiles.taskLimits)
        : AgentBudget(
            policy: profiles.taskLimits,
            deadline: PdfReading.wholeDeadline(wholePages),
          );
    var budget = continued ?? newBudget();
    final requestProfile = profiles;
    _activeBudget = budget;
    final epoch = _memoryEpoch;
    final initial = session;
    final original = followUp?.question ?? queued?.text ?? input.text;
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
            ? !external &&
                  !session.hasQueuedMessages &&
                  _messageCanAct(followUp.origin.message, followUp.origin.index)
            : original == input.text && listEquals(attachments, files));
    var completed = false;
    String? webQuery;
    try {
      await Future.wait([_preferencesReady, _profilesReady]);
      if (!mounted || !currentDraft() || busy) return false;
      if (!identical(requestProfile, profiles)) {
        if (continued != null || queued != null) return false;
        budget.cancel();
        _activeBudget = budget = newBudget();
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
      var study =
          _studyQuote != null &&
              !directReply &&
              queued == null &&
              edit == null &&
              !compress
          ? StudyIntent.quote
          : null;
      if (_studyTopic case final topic?
          when study != null &&
              continueFrom == null &&
              retryExplanation == null &&
              !fromCard) {
        if (!topic.valid()) {
          notice(
            _studyQuote?.explanationOnly == true
                ? '引用已失效，请清空草稿后重新起草'
                : '引用已失效，请清空草稿后回到原课程重新起草',
          );
          return false;
        }
        if (webQuery != null) {
          notice('继续学习时请关闭单次搜索');
          return false;
        }
        final line = topic.line;
        if (line != null && attachments.isEmpty && original.contains(line)) {
          study = StudyIntent.title;
        }
      }
      if (!directReply &&
          continueFrom == null &&
          !replacing &&
          edit == null &&
          webQuery == null &&
          !compress &&
          !fromCard &&
          retryExplanation == null &&
          current != null &&
          study == null &&
          attachments.isEmpty) {
        final refs = carriedImages(session, normalizeApiOrigin(current.url));
        if (refs.isNotEmpty) {
          carried = await _restoreImages(refs.take(_attachmentLimit).toList());
          // _preparing 是这次发送自己设的，这里不能再查，否则追问永远发不出去。
          if (!currentDraft() || busy) return false;
        }
      }
      var citation = study == null ? null : _studyQuote;
      var followsPdf = false;
      if (study == null &&
          !directReply &&
          !fromCard &&
          !replacing &&
          !compress &&
          queued == null &&
          edit == null &&
          retryExplanation == null &&
          continueFrom == null &&
          webQuery == null &&
          !custom &&
          skill == null &&
          command == null &&
          AiSkill.command(original) == null &&
          original.trim().isNotEmpty &&
          attachments.isEmpty &&
          carried.isEmpty &&
          !session.hasQueuedMessages &&
          current != null) {
        if (!mounted) return false;
        citation = _recentPdfLesson(original);
        if (citation != null) {
          study = StudyIntent.quote;
          followsPdf = true;
        }
      }
      final prepared = TurnInput.prepare(
        study: study,
        citation: citation,
        lessonPdf: _lastPdfLesson?.document,
        pdfFollowUp:
            followsPdf ||
            (study == StudyIntent.quote &&
                citation != null &&
                _activePdfQuestion()),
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
        followUp?.origin,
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

  // ───────────────────────── 外观 ─────────────────────────

  bool get dark => Theme.of(context).brightness == Brightness.dark;

  /// AI 页的底色：浅色纯白，深色沿用 App 的深色底。
  Color get paper => dark ? IosColors.of(context).page : Colors.white;
  Color get ink => Theme.of(context).colorScheme.onSurface;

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

  /// 正在输入框里写字（键盘弹起，消息可见区很矮）。
  bool get composing => docked ? typing : focus.hasFocus;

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
}
