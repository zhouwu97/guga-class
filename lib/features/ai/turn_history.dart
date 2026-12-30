import '../workspaces/workspace.dart';
import 'agent_context.dart';
import 'answer.dart' show fences;
import 'answer_sources.dart';
import 'components/availability_binding.dart';
import 'components/card_model.dart';
import 'components/card_state.dart';
import 'generative_ui/figure_context.dart';
import 'generative_ui/lang/guga_lang.dart' show GugaFigureSummary;
import 'generative_ui/lang/reply_blocks.dart';
import 'generative_ui/state.dart';
import 'host_message.dart';
import 'message_time.dart';
import 'model_adapter.dart';
import 'reasoning_replay.dart';
import 'research.dart' show SearchPrivacy;
import 'security/repair_privacy.dart';
import 'session.dart';
import 'study/course.dart' show hasStudyBlock;
import 'tool_history.dart';
import 'tools.dart' show calendarPrompt;
import 'turn_access.dart';
import 'web_history.dart';

/// 仅在本次点击中有效。消息身份和图块都要在当前可见历史内重新核对。
/// 旧版卡片没有普通图块，仍用消息身份隔离其他回答的状态。
typedef FigureOrigin = ({
  Data message,
  int index,
  ({int index, String source})? figure,
});

/// 对话、控件追问和记忆召回使用同一个历史起点。本轮只改请求副本。
class TurnHistory {
  TurnHistory._(
    this.messages,
    this.positions,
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
  final SearchPrivacy protected;
  final FigureHistoryPrivacy? figurePrivacy;
  final FigureEditTarget? edit;

  /// 只引用真实入窗、一般文本的上一句。不能把旧附件、卡片、回答或操作上下文带入分批请求。
  String? previousPdfRequest(
    ChatSession session, {
    required String? previousProvider,
    required String? recipient,
    required Set<String> credentials,
  }) {
    if (recipient == null ||
        recipient.isEmpty ||
        recipient != previousProvider ||
        recipient != session.provider) {
      return null;
    }
    final old = session.messages;
    final i = old.length - 3;
    if (i < session.historyFrom ||
        old.last['role'] != 'user' ||
        !_visiblePair(old, session.historyFrom, session.inHistory, i + 1)) {
      return null;
    }
    final original = old[i];
    final text = original['content'];
    if (text is! String ||
        text.trim().isEmpty ||
        original['inputVersion'] != 2 ||
        original['userSkills'] != null ||
        original['namedSkill'] != null ||
        original['studyIntent'] != null ||
        original['continues'] != null ||
        original['originalInput'] != null ||
        original['webQuery'] == true ||
        original['hasFiles'] == true ||
        original['carriedImages'] != null ||
        credentials.any((s) => s.isNotEmpty && text.contains(s))) {
      return null;
    }
    final prior = messages
        .where((row) => positions[row] == i && row['role'] == 'user')
        .singleOrNull;
    if (prior == null || prior['content'] != text) return null;
    return text;
  }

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
      final a = original[i];
      final body = a['content'] as String;
      final blocks = HistoryFigure.inMessage(a);
      if (blocks.isNotEmpty) {
        eligible.add((index: i, text: body, figures: blocks));
      }
      if (!locateEarlier ||
          a['tools'] is List && (a['tools'] as List).isNotEmpty ||
          body.contains('```guga-ui') ||
          body.contains('```guga-card') ||
          hasStudyBlock(body) ||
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
    required TurnAccess decision,
    required LocalTerm term,
    required String question,
    required Object content,
    required bool contextualInput,
    required GugaUiStateRegistry figures,
    FigureOrigin? figureOrigin,
    required CardStateStore? Function() cards,
    required bool allowAvailability,
    bool visualization = true,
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
    final start = session.conversationStart(sceneFrom ?? decision.legacyStart);
    final from = start ?? session.historyFrom;
    final original = session.messages;
    bool dataPair(int i) =>
        i > from &&
        original[i]['role'] == 'assistant' &&
        original[i - 1]['role'] == 'user' &&
        HistoryFigure.inMessage(original[i]).any((f) => f.bound) &&
        session.dataFigureAccess(i, memoryAllowed: memoryAllowed) &&
        session.dataFigureAccess(i - 1, memoryAllowed: memoryAllowed);
    final protected = privacy ?? SearchPrivacy();
    final same = !contextualInput && term.id == session.term;
    final allow = same && !decision.noTools;
    final hasFrames = allow && figures.hasControlFrames;
    // 追问线索只扩充记忆检索词，不参与选取历史。
    for (var i = original.length - 1; i >= from; i--) {
      final m = original[i];
      if (m.containsKey('continues') ||
          m['role'] != 'user' ||
          !ChatSession.inConversation(m)) {
        continue;
      }
      final body = m['content'];
      if (body is! String) continue;
      if (ChatSession.privateInput(m)) {
        protected.protectText(body);
        continue;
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
    // 点图追问只定位原消息。失效时不以最近的图、卡片或读数替代。
    final previous = original.length - 2;
    final selected = figureOrigin?.index ?? previous;
    final clicked = figureOrigin?.figure;
    final matches =
        figureOrigin == null ||
        selected > from &&
            selected <= previous &&
            identical(original[selected], figureOrigin.message);
    if (visualization && allow && matches && figureOrigin != null) {
      if (clicked != null &&
          (visiblePair(selected) ||
              selected == previous && dataPair(selected))) {
        final message = original[selected];
        final blocks = HistoryFigure.inMessage(message);
        if (blocks.elementAtOrNull(clicked.index)?.block.source ==
            clicked.source) {
          eligible.add((
            index: selected,
            text: message['content'] as String,
            figures: blocks,
          ));
        }
      }
    } else if (visualization && allow && figureOrigin == null) {
      eligible.addAll(_figureReplies(original, previous, visiblePair, false));
      // 表格追问的答复可能只有一句话。沿可见问答找到最近的数据图，
      // 不跨新图、隐藏问答或会话边界，也不根据问题文字猜测改图意图。
      if (eligible.isEmpty) {
        for (var i = previous; i > from; i -= 2) {
          final answer = original[i];
          if (dataPair(i)) {
            eligible.add((
              index: i,
              text: answer['content'] as String,
              figures: HistoryFigure.inMessage(answer),
            ));
            break;
          }
          if (!visiblePair(i) ||
              HistoryFigure.inMessage(answer).isNotEmpty ||
              hasStudyBlock(answer['content'] as String)) {
            break;
          }
        }
      }
    }
    final reply = eligible.firstOrNull;
    if (hasFrames && reply != null) {
      if (clicked != null) {
        final frame = figures.controlFrame(
          '${scope(reply.index)}/${clicked.index}',
          clicked.source,
        );
        if (frame != null) {
          live = (figure: reply.figures[clicked.index], frame: frame);
        }
      } else if (reply.index == previous) {
        final event = figures.latestFrame(scope(reply.index), [
          for (final f in reply.figures) f.block.source,
        ]);
        if (event != null) {
          live = (figure: reply.figures[event.index], frame: event.frame);
        }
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

    final originals = <HistoryFigure, int>{};
    if (reply != null) {
      final dataReply = dataPair(reply.index);
      final prior = dataReply
          ? const <_FigureReply>[]
          : _figureReplies(
              original,
              reply.index,
              (i) => _visiblePair(
                original,
                session.conversationStart(null) ?? session.historyFrom,
                session.inHistory,
                i,
              ),
              true,
            );
      final offset = prior.skip(1).fold<int>(0, (n, r) => n + r.figures.length);
      var room = replayWindow > 0
          ? AgentContext.limit(replayWindow) ~/ 2
          : 17000;
      var chars = 256 * 1024;
      for (final f in {
        if (clicked != null)
          reply.figures[clicked.index]
        else if (live != null)
          live.figure,
        ...reply.figures.reversed,
      }) {
        if (dataReply) {
          final value = f.dataText;
          if (value != null && permits(value) && permits(f.editableSource)) {
            originals[f] = f.index + 1;
          }
          continue;
        }
        final raw = reply.text.substring(f.block.start, f.block.end);
        if (f.checkedSummary(permits: permits) == null ||
            !permits(raw) ||
            !permits(f.block.source)) {
          continue;
        }
        final cost = estimateTokens(raw) + 16;
        if (raw.length > chars || cost > room) continue;
        originals[f] = offset + f.index + 1;
        room -= cost;
        chars -= raw.length;
      }
    }
    final rows = <Data>[];
    final replay = ReasoningReplay();
    late final available = {
      if (allowReplayMemory && sources != null)
        for (final m in sources.available) m.id: m.revision,
    };
    final userPositions = <int, int>{};
    final positions = Map<Data, int>.identity();
    var hasFigures = false;
    Data? targetRow, previousRow;
    for (final (:index, :row, tools: _) in session.historyRows(
      visualization: visualization,
      memoryAllowed: memoryAllowed,
      questionSources: sources?.questionSources,
      withheld: sources?.withheld,
      start: start,
      live: live,
      originals: originals,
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
        final question = session.questionOf(answer['runId']);
        if (question == null &&
            (visualization || answer['visualization'] == false) &&
            answer.containsKey('replay') &&
            !hasStudyBlock(answer['content'] as String) &&
            !(index == original.length - 2 &&
                original.last['continues'] != null &&
                original.last['continues'] == answer['runId']) &&
            index > from &&
            sources != null &&
            !sources.withheld.contains(row) &&
            visible(index) &&
            HistoryFigure.inMessage(answer).every(
              (f) =>
                  !f.bound &&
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
          (hasWebHistory(a) ? '' : toolHistoryPrefix(completedToolLabels(a))) +
          figureContext(
            reply.text,
            figures: HistoryFigure.inMessage(a),
            hideFigures: dataPair(reply.index),
            allowDataFigures: dataPair(reply.index),
            originals: originals,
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
    final htmlEligible =
        visualization &&
        figureOrigin == null &&
        allow &&
        previousRow != null &&
        visiblePair(previous) &&
        sources?.withheld.contains(previousRow) != true &&
        (reply == null || reply.index == previous);
    if ((reply != null &&
            originals.isNotEmpty &&
            sources?.withheld.contains(targetRow) != true) ||
        htmlEligible) {
      final i = reply?.index ?? previous;
      final q = original[i - 1], a = original[i];
      final stamp = q['sentAt'],
          input = q['content'],
          run = a['runId'],
          version = a['uiLanguage'],
          text = a['content'] as String;
      final row = (reply?.index == i ? targetRow : previousRow)?['content'];
      if (row is String) {
        final sent = {
          if (reply != null && reply.index == i)
            for (final f in reply.figures)
              if (originals[f] case final n?
                  when (!f.bound || f.dataOriginal != null) &&
                      row.contains(
                        f.dataOriginal ??
                            '〔图 $n 原件〕\n${reply.text.substring(f.block.start, f.block.end)}',
                      ))
                n: f.editableSource,
        };
        final htmlSent = <int, String>{};
        if (htmlEligible) {
          var nextKey = sent.keys.fold<int>(0, (m, k) => k > m ? k : m) + 1;
          const htmlLimit = 256 * 1024;
          final parsed = replyBlocks(text).toList();
          final htmlBlocks = parsed
              .where((b) => b.language == 'html' && !b.incomplete && !b.raw)
              .toList();
          if (htmlBlocks.isNotEmpty) {
            for (final b in htmlBlocks) {
              final raw = text.substring(b.start, b.end);
              if (b.source.length <= htmlLimit &&
                  permits(raw) &&
                  permits(b.source) &&
                  row.contains(raw)) {
                htmlSent[nextKey++] = b.source;
              }
            }
          } else if (parsed.isEmpty &&
              RegExp(
                r'^\s*<(?:!doctype html|html)',
                caseSensitive: false,
              ).hasMatch(text) &&
              text.length <= htmlLimit &&
              permits(text) &&
              row.contains(text)) {
            htmlSent[nextKey++] = text;
          }
        }
        final allOriginals = {...sent, ...htmlSent};
        final bindings = {
          if (reply != null && reply.index == i)
            for (final f in reply.figures)
              if (f.bindings case final data?
                  when originals.containsKey(f) && row.contains(f.dataText!))
                originals[f]!: data,
        };
        if (allOriginals.isNotEmpty || bindings.isNotEmpty) {
          final sentData = dataPair(i);
          target = FigureEditTarget(
            allOriginals.values.firstOrNull ?? '',
            () =>
                identical(session.messages.elementAtOrNull(i - 1), q) &&
                identical(session.messages.elementAtOrNull(i), a) &&
                q['sentAt'] == stamp &&
                q['content'] == input &&
                a['content'] == text &&
                a['runId'] == run &&
                a['uiLanguage'] == version &&
                (sentData ? dataPair(i) : visible(i - 1) && visible(i)),
            historyContent: row,
            bindings: Map.unmodifiable(bindings),
            originals: Map.unmodifiable(allOriginals),
            htmlKeys: Set.unmodifiable(htmlSent.keys),
          );
        }
      }
    }
    // 旧 JSONL 与空档卡同样只投影紧邻一轮，先核对原始配对，避免过滤后错位。
    if (visualization &&
        matches &&
        selected == previous &&
        clicked == null &&
        allow &&
        previousRow != null &&
        visiblePair(previous) &&
        HistoryFigure.inMessage(original[previous]).isEmpty) {
      final a = original[previous];
      final body = a['content'] as String;
      if (body.contains('```guga-ui')) {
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
      } else if (allowAvailability &&
          decision.schedule &&
          decision.readTools.contains('find_free_time') &&
          a['runId'] is String &&
          body.contains('```guga-card')) {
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
      protected,
      hasFigures,
      target,
      reading,
    );
  }
}

typedef _FigureReply = ({int index, String text, List<HistoryFigure> figures});
