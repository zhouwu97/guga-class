import '../workspaces/workspace.dart';
import 'agent_context.dart';
import 'answer.dart' show fences;
import 'answer_sources.dart';
import 'components/availability_binding.dart';
import 'components/card_model.dart';
import 'components/card_state.dart';
import 'generative_ui/figure_context.dart';
import 'generative_ui/lang/guga_lang.dart' show GugaFigureSummary;
import 'generative_ui/lookup_anchor.dart';
import 'generative_ui/state.dart';
import 'history_lookup.dart';
import 'host_message.dart';
import 'message_time.dart';
import 'model_adapter.dart';
import 'reasoning_replay.dart';
import 'research.dart' show SearchPrivacy;
import 'security/repair_privacy.dart';
import 'session.dart';
import 'tool_history.dart';
import 'tools.dart' show calendarPrompt;
import 'turn_decision.dart';
import 'turn_shape.dart';
import 'web_history.dart';

/// 对话、控件追问和记忆召回使用同一个历史起点。本轮只改请求副本。
class TurnHistory {
  TurnHistory._(
    this.messages,
    this.positions,
    this.recent,
    this.lookup,
    this.protected,
    bool hasFigures, [
    this.edit,
    FigureReading? reading,
  ]) : figurePrivacy = hasFigures || reading != null
           ? FigureHistoryPrivacy(
               messages.take(messages.length - 1),
               reading: reading,
             )
           : null;

  final List<Data> messages;
  final Map<Data, int> positions;
  final List<String> recent;
  final LookupAnchor? lookup;
  final SearchPrivacy protected;
  final FigureHistoryPrivacy? figurePrivacy;
  final FigureEditTarget? edit;

  static bool _visiblePair(
    List<Data> original,
    int from,
    bool Function(int) visible,
    int i,
  ) {
    if (i <= from) return false;
    final a = original[i], q = original[i - 1];
    return a['role'] == 'assistant' &&
        q['role'] == 'user' &&
        visible(i) &&
        visible(i - 1) &&
        !ChatSession.privateInput(q) &&
        a['story'] != true &&
        a['status'] == null &&
        a['content'] is String;
  }

  static List<_FigureReply> _figureReplies(
    List<Data> original,
    int previous,
    bool Function(int) visiblePair,
    bool locateEarlier,
  ) {
    final eligible = <_FigureReply>[];
    for (var i = previous; visiblePair(i); i -= 2) {
      final a = original[i], q = original[i - 1];
      final body = a['content'] as String;
      final blocks = HistoryFigure.inMessage(a);
      if (blocks.isNotEmpty) {
        eligible.add((
          index: i,
          text: body,
          date: locateEarlier ? historyDate(q['sentAt']) : null,
          figures: blocks,
        ));
      }
      if (!locateEarlier ||
          a['tools'] is List && (a['tools'] as List).isNotEmpty ||
          body.contains('```guga-ui') ||
          body.contains('```guga-card') ||
          body.contains('```guga-failure')) {
        break;
      }
    }
    return eligible;
  }

  /// 点补全时才按与出站相同的可见问答顺序计算图号。这里只填文字，
  /// 实际发送时仍由 prepare 按当时的来源和授权重新定位。
  static int? figureNumber(ChatSession session, int index, String source) {
    final from = session.conversationStart(null) ?? session.historyFrom;
    final replies = _figureReplies(
      session.messages,
      session.messages.length - 1,
      (i) => _visiblePair(session.messages, from, session.inHistory, i),
      true,
    );
    var count = 0;
    for (final reply in replies.reversed) {
      for (final f in reply.figures) {
        count++;
        if (reply.index == index && f.block.source == source) return count;
      }
    }
    return null;
  }

  static TurnHistory prepare({
    required ChatSession session,
    required TurnDecision decision,
    required LocalTerm term,
    required String question,
    required Object content,
    required bool contextualInput,
    required GugaUiStateRegistry figures,
    required CardStateStore? Function() cards,
    required bool allowAvailability,
    bool Function(Data)? memoryAllowed,
    int? sceneFrom,
    AnswerSources? sources,
    ModelAdapter? adapter,
    int replayWindow = 0,
    bool allowReplayMemory = false,
    bool allowCalendarReplay = false,
    SearchPrivacy? privacy,
    Set<String> credentials = const {},
  }) {
    bool visible(int i) => session.inHistory(i, memoryAllowed: memoryAllowed);
    final start = session.conversationStart(sceneFrom ?? decision.scene.from);
    final from = start ?? session.historyFrom;
    final original = session.messages;
    final protected = privacy ?? SearchPrivacy();
    final recent = <String>[];
    final same = !decision.story && !contextualInput && term.id == session.term;
    final allow = same && !decision.noTools;
    final locateEarlier = allow && FigureEdit.requested(question);
    final hasFrames = allow && figures.hasControlFrames;
    // 追问线索只扩充记忆检索词，不参与选取历史。
    final expandRecall = decision.memory && TurnShape.refersBack(question);
    for (var i = original.length - 1; i >= from; i--) {
      final m = original[i];
      if (m['role'] != 'user' || !ChatSession.inConversation(m)) continue;
      final body = m['content'];
      if (body is! String) continue;
      if (ChatSession.privateInput(m)) {
        protected.protectText(body);
        continue;
      }
      if (expandRecall &&
          recent.length < 4 &&
          i < original.length - 1 &&
          visible(i)) {
        recent.add(body);
      }
    }
    final eligible = <_FigureReply>[];
    String scope(int i) => GugaUiStateRegistry.scopeKey(
      workspaceId: term.id,
      sessionId: session.id,
      messageId: original[i]['runId'] as String? ?? 'm$i',
      cardId: 'guga',
    );
    ({HistoryFigure figure, GugaFigureSummary frame})? live;
    bool visiblePair(int i) => _visiblePair(original, from, visible, i);
    // 默认只看紧邻回答。只有定位更早原件时才回找，旧操作帧本身不授权回找。
    final previous = original.length - 2;
    if (allow) {
      eligible.addAll(
        _figureReplies(original, previous, visiblePair, locateEarlier),
      );
    }
    final immediate = eligible.firstOrNull;
    // 原件按会话位置提供。只有唯一定位到其他图时才替换默认候选。
    final adjacent = immediate?.index == previous
        ? immediate?.figures.last
        : null;
    final located = locateEarlier
        ? _target(
            question,
            eligible,
            historyDate(original.last['sentAt']) ?? schoolToday(),
          )
        : null;
    final source = located ?? adjacent;
    final reply = source == null
        ? null
        : eligible.firstWhere((r) => r.figures.contains(source));
    if (hasFrames && located != null && reply != null) {
      final frame = figures.controlFrame(
        '${scope(reply.index)}/${located.index}',
        located.block.source,
      );
      if (frame != null) live = (figure: located, frame: frame);
    } else if (hasFrames && adjacent != null && immediate != null) {
      final event = figures.latestFrame(scope(immediate.index), [
        for (final f in immediate.figures) f.block.source,
      ]);
      if (event != null) {
        live = (figure: immediate.figures[event.index], frame: event.frame);
      }
    }
    bool permits(String value) {
      return same &&
          RepairPrivacy.permitsFigure(
            value,
            credentials: credentials,
            protected: protected,
          );
    }

    final rows = <Data>[];
    final replay = ReasoningReplay();
    late final available = {
      if (allowReplayMemory && !decision.refusesMemory && sources != null)
        for (final m in sources.available) m.id: m.revision,
    };
    final userPositions = <int, int>{};
    final positions = Map<Data, int>.identity();
    var hasFigures = false;
    Data? targetRow, previousRow;
    for (final (:index, :row, tools: _) in session.historyRows(
      memoryAllowed: memoryAllowed,
      withheld: sources?.withheld,
      start: start,
      live: live,
      source: source,
      permits: permits,
    )) {
      if (index == null) {
        final summary = hostMessage(row['content']);
        rows.add(summary);
        if (session.summarySources.isNotEmpty) {
          sources?.history[summary] = session.summarySources;
        }
        continue;
      }
      rows.add(TimedUserMessage.attach(row, original[index]['sentAt']));
      if (row['role'] == 'user') positions[rows.last] = index;
      if (row['role'] == 'user' &&
          (ChatSession.privateInput(original[index]) ||
              original[index]['userSkills'] != null)) {
        sources?.privateInputs.add(rows.last);
      }
      // 只有占位的历史也要防止序列化前被换回原图。
      hasFigures =
          hasFigures || HistoryFigure.inMessage(original[index]).isNotEmpty;
      if (row['role'] == 'assistant') {
        sources?.history[row] = original[index];
        final answer = original[index];
        if (sources != null &&
            sources.localOrigins.isNotEmpty &&
            !sources.withheld.contains(row)) {
          sources.requireOriginals(rows.length - 1, row, {
            for (final id in usedRevisions(original[index]).keys)
              userPositions[sources.localOrigins[id]?.index] ?? -1,
          });
          if (sources.withheld.contains(row)) continue;
        }
        if (answer.containsKey('replay') &&
            index > from &&
            sources != null &&
            !sources.withheld.contains(row) &&
            visible(index) &&
            HistoryFigure.inMessage(answer).every(
              (f) =>
                  f.checkedSummary(permits: permits) != null &&
                  permits(f.block.source),
            )) {
          final input = original[index - 1];
          final saved = answer['replay'];
          final trace = saved is Map ? saved['trace'] : null;
          // 思考可能复述发过的全部作息。原批次消失后，只可用本轮重新授权的同一份作息核对。
          final calendar = saved is Map ? saved['calendar'] : null;
          if (calendar == null ||
              allowCalendarReplay &&
                  (calendar == StateUpdate.digest([calendarPrompt(term)]) ||
                      calendar ==
                          StateUpdate.digest([
                            for (final u in session.stateUpdates)
                              if (u.index < index &&
                                  u.calendar != null &&
                                  u.matches(session))
                                u.calendar,
                          ]))) {
            replay.collect(
              adapter: adapter,
              row: row,
              question: input,
              answer: answer,
              available: (id, version) => available[id] == version,
              originalCurrent: () =>
                  identical(
                    session.messages.elementAtOrNull(index - 1),
                    input,
                  ) &&
                  identical(session.messages.elementAtOrNull(index), answer) &&
                  identical(answer['replay'], saved) &&
                  saved is Map &&
                  identical(saved['trace'], trace) &&
                  visible(index - 1) &&
                  visible(index),
            );
          }
        }
      } else if (sources?.localOrigins.isNotEmpty == true &&
          row['role'] == 'user' &&
          row['content'] == original[index]['content']) {
        userPositions[index] = rows.length - 1;
      }
      if (row['role'] == 'user') {
        row['content'] = quoteHostMarker(
          index == original.length - 1 ? content : row['content'],
        );
      }
      if (index == reply?.index) targetRow = row;
      if (index == previous) previousRow = row;
    }
    FigureEditTarget? target;
    FigureReading? reading;
    LookupAnchor? lookup;
    void separate(Data row, String stable, List<String> states) {
      final text = row['content'];
      if (states.isEmpty ||
          text is! String ||
          text == stable ||
          sources?.withheld.contains(row) == true ||
          !states.every(text.contains)) {
        return;
      }
      reading = FigureReading(row, stable, states);
    }

    if (live != null &&
        reply != null &&
        targetRow != null &&
        sources?.withheld.contains(targetRow) != true) {
      final states = <String>[];
      final a = original[reply.index];
      final stable =
          toolHistoryPrefix(completedToolLabels(a)) +
          figureContext(
            reply.text,
            figures: HistoryFigure.inMessage(a),
            source: source,
            live: live,
            permits: permits,
            onReading: states.add,
          );
      separate(
        targetRow,
        hasWebHistory(a) ? webHistoryText(a, stable) : stable,
        states,
      );
    }
    if (source != null && reply != null && source.initial != null) {
      final i = reply.index;
      final q = original[i - 1], a = original[i];
      final stamp = q['sentAt'],
          input = q['content'],
          run = a['runId'],
          version = a['uiLanguage'];
      final row = targetRow?['content'];
      final b = source.block;
      if (row is String && row.contains(reply.text.substring(b.start, b.end))) {
        target = FigureEditTarget(
          b.source,
          () =>
              identical(session.messages.elementAtOrNull(i - 1), q) &&
              identical(session.messages.elementAtOrNull(i), a) &&
              q['sentAt'] == stamp &&
              q['content'] == input &&
              a['content'] == reply.text &&
              a['runId'] == run &&
              a['uiLanguage'] == version &&
              visible(i - 1) &&
              visible(i),
          historyContent: row,
        );
      }
    }
    // 旧 JSONL 与空档卡同样只投影紧邻一轮，先核对原始配对，避免过滤后错位。
    if (allow &&
        previousRow != null &&
        visiblePair(previous) &&
        HistoryFigure.inMessage(original[previous]).isEmpty) {
      final a = original[previous];
      final body = a['content'] as String;
      if (body.contains('```guga-ui')) {
        final anchors = <LookupAnchor>[];
        String scope(int block) => GugaUiStateRegistry.scopeKey(
          workspaceId: term.id,
          sessionId: session.id,
          messageId: 'm$previous',
          cardId: 'ui$block',
        );
        String project({void Function(String)? onReading}) =>
            toolHistoryPrefix(completedToolLabels(a)) +
            figureContext(
              body,
              figures: const [],
              permits: permits,
              onLookup: onReading == null ? anchors.add : null,
              onReading: onReading,
              current: (block) => figures.currentNumbers(scope(block)),
              displayedMetric: (block, doc, id) =>
                  figures.displayedMetric(scope(block), doc, id),
              vectorLabels: (block, doc, id) =>
                  figures.vectorLabels(scope(block), doc, id),
            );
        final projected = project();
        previousRow['content'] = hasWebHistory(a)
            ? webHistoryText(a, projected)
            : projected;
        final states = <String>[];
        final stable = project(onReading: states.add);
        separate(
          previousRow,
          hasWebHistory(a) ? webHistoryText(a, stable) : stable,
          states,
        );
        lookup = anchors.length == 1 ? anchors.single.followUp(question) : null;
      } else if (allowAvailability &&
          decision.schedule &&
          decision.readTools.contains('find_free_time') &&
          a['runId'] is String &&
          body.contains('```guga-card') &&
          _selection.hasMatch(question)) {
        final cleaned = previousRow['content'] as String;
        final states = <String>[];
        final stable = StringBuffer();
        var start = 0;
        previousRow['content'] = cleaned.replaceAllMapped(fences, (m) {
          if (m[1]?.trim() != 'guga-card' ||
              availabilityRequest('guga-card', m[2]!) == null) {
            return m[0]!;
          }
          final spec = parseGugaCard(m[2]!, term);
          if (spec is! FreeTimeCardSpec) return m[0]!;
          final summary = cards()?.availabilitySummary(
            spec,
            workspaceId: term.id,
            sessionId: session.id,
            messageId: a['runId'] as String,
          );
          if (summary == null) return m[0]!;
          stable
            ..write(cleaned.substring(start, m.start))
            ..write('〔空档筛选〕');
          start = m.end;
          states.add('空档筛选状态（仅供参考，未授权写入）$summary');
          return states.last;
        });
        if (states.isNotEmpty) {
          stable.write(cleaned.substring(start));
          separate(previousRow, stable.toString(), states);
        }
      }
    }
    if (sources != null) {
      replay.project(
        sessionId: session.id,
        term: term,
        allowTools: allow && !hasFigures && reading == null,
        sources: sources,
        limit: AgentContext.limit(replayWindow),
        credentials: credentials,
        protected: protected,
      );
    }
    return TurnHistory._(
      rows,
      positions,
      recent,
      lookup,
      protected,
      hasFigures,
      target,
      reading,
    );
  }

  // 图号在当前可见话题中按时间正序计数。标题、图号和指代必须指向同一块。
  static HistoryFigure? _target(
    String question,
    List<_FigureReply> replies,
    DateTime today,
  ) {
    if (replies.isEmpty) return null;
    final all = replies.reversed.expand((r) => r.figures).toList();
    final range = figureDates(question, today);
    final candidates = replies
        .where((r) => withinDates(r.date, range))
        .expand((r) => r.figures)
        .toSet();
    var specified = range != null;
    for (final quote in FigureEdit.quote.allMatches(question)) {
      final line = quote[1]!.trim();
      if (line.length < 4) return null;
      final matches = replies.where((r) {
        final b = r.figures.first.block;
        return r.figures.length == 1 &&
            [
              r.text.substring(0, b.start),
              r.text.substring(b.end),
            ].any((s) => s.split('\n').any((l) => l.trim() == line));
      });
      candidates.retainAll(matches.map((r) => r.figures.single));
      specified = true;
    }
    for (final m in FigureEdit.number.allMatches(question)) {
      final n = FigureEdit.ordinal(m);
      if (n < 1 || n > all.length) return null;
      candidates.retainAll([all[n - 1]]);
      specified = true;
    }
    final titles = all.map((f) => f.initial?.title ?? '').toSet();
    for (final title in titles) {
      if (title.length < 2 ||
          title.endsWith('…') ||
          !question.contains(title)) {
        continue;
      }
      candidates.retainWhere((f) => f.initial?.title == title);
      specified = true;
    }
    if (specified) return candidates.singleOrNull;
    return FigureEdit.adjacent.hasMatch(question)
        ? replies.first.figures.singleOrNull
        : null;
  }

  static final _selection = RegExp('刚选|选中|所选|我选|筛选|[这那](一?[段天]|个时[间段])');
}

typedef _FigureReply = ({
  int index,
  String text,
  DateTime? date,
  List<HistoryFigure> figures,
});
