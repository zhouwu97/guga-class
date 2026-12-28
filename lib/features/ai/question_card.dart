import 'dart:async';

import 'package:flutter/material.dart';

import '../../ui.dart';
import 'ask_user.dart';
import 'glass.dart';

/// 宿主持有本次调用与绝对截止时间。重建页面时传入原对象和原截止时间。
class QuestionCard extends StatefulWidget {
  const QuestionCard({
    super.key,
    required this.request,
    required DateTime this.expiresAt,
    required ValueChanged<AskResult> this.onResult,
    this.draft,
    this.canSubmit,
    this.containsCredential,
    this.now,
  }) : history = null,
       stopped = false;

  QuestionCard.history(AskResult result, {super.key, this.stopped = false})
    : request = result.request,
      draft = null,
      canSubmit = null,
      history = result,
      expiresAt = null,
      onResult = null,
      containsCredential = null,
      now = null;

  static const lifetime = Duration(minutes: 5);
  final QuestionDraft? draft;
  final bool Function()? canSubmit;
  final AskRequest request;
  final DateTime? expiresAt;
  final ValueChanged<AskResult>? onResult;
  final AskResult? history;
  final bool stopped;
  final bool Function(String)? containsCredential;
  final DateTime Function()? now;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

/// 随原调用留在内存，滚出列表、切对话都不会丢掉没交的内容。
class QuestionDraft {
  QuestionDraft(this.request)
    : _answers = [for (final q in request.questions) _Draft(q)];
  final AskRequest request;
  final List<_Draft> _answers;
  int _page = 0;
}

class _Draft {
  _Draft(AskQuestion q) : writing = q.options.isEmpty;
  final selected = <String>{};
  String text = '';
  bool writing, skipped = false;

  bool get filled => selected.isNotEmpty || writing && text.trim().isNotEmpty;
  AskAnswer answer(AskQuestion q) => skipped
      ? AskAnswer.skip(q.id)
      : AskAnswer(
          q.id,
          selected: selected.toList(),
          custom: writing && text.trim().isNotEmpty ? text : null,
        );
}

class _QuestionCardState extends State<QuestionCard>
    with WidgetsBindingObserver {
  late List<_Draft> _drafts;
  int _page = 0;
  Timer? _timer;
  AskResult? _result;
  bool _closing = false;
  String? _error;

  Duration get _left =>
      widget.expiresAt!.difference(widget.now?.call() ?? DateTime.now());
  AskQuestion get _question => widget.request.questions[_page];
  _Draft get _draft => _drafts[_page];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reset();
  }

  @override
  void didUpdateWidget(QuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.request != oldWidget.request ||
        widget.history != oldWidget.history ||
        widget.expiresAt != oldWidget.expiresAt) {
      _reset();
    }
  }

  void _reset() {
    _timer?.cancel();
    _page = widget.draft?._page ?? 0;
    _closing = false;
    _error = null;
    _result = widget.history;
    assert(
      widget.draft == null || identical(widget.draft!.request, widget.request),
    );
    _drafts =
        widget.draft?._answers ??
        [for (final q in widget.request.questions) _Draft(q)];
    if (_result == null) {
      _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _result == null) {
      _tick();
    }
  }

  // 前四分钟无需每秒刷新。恢复、点击、定时唤醒都用同一个截止点。
  void _schedule() {
    _timer?.cancel();
    final left = _left;
    const minute = Duration(minutes: 1);
    final wait = left > minute
        ? left - minute
        : Duration(microseconds: (left.inMicroseconds - 1) % 1000000 + 1);
    _timer = Timer(left <= Duration.zero ? Duration.zero : wait, _tick);
  }

  void _tick() {
    if (!_active()) return;
    setState(_schedule);
  }

  bool _active() {
    if (_result != null) return false;
    if (_left > Duration.zero) return true;
    _finish(widget.request.end(AskStatus.expired));
    return false;
  }

  void _finish(AskResult result) {
    if (_result != null ||
        result.status != AskStatus.expired &&
            widget.canSubmit?.call() == false) {
      return;
    }
    _timer?.cancel();
    setState(() {
      _drafts.clear();
      _result = result;
    });
    widget.onResult!(result);
  }

  void _move(int next) {
    setState(() {
      widget.draft?._page = next;
      _page = next;
      _error = null;
    });
  }

  void _advance() {
    try {
      final q = _question;
      q.validate(
        _draft.answer(q),
        containsCredential: widget.containsCredential,
      );
      if (_page + 1 < _drafts.length) {
        _move(_page + 1);
        return;
      }
      final result = widget.request.submit([
        for (final (i, question) in widget.request.questions.indexed)
          _drafts[i].answer(question),
      ], containsCredential: widget.containsCredential);
      _finish(result);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  void _choose(String option) {
    final draft = _draft;
    setState(() {
      _error = null;
      draft.skipped = false;
      if (_question.multiple) {
        if (!draft.selected.remove(option)) draft.selected.add(option);
      } else {
        draft.selected
          ..clear()
          ..add(option);
        draft.writing = false;
      }
    });
    if (!_question.multiple &&
        (_drafts.length == 1 || _page + 1 < _drafts.length)) {
      _advance();
    }
  }

  void _skip() {
    setState(() {
      _error = null;
      _drafts[_page] = _Draft(_question)..skipped = true;
    });
    if (_drafts.length == 1 || _page + 1 < _drafts.length) _advance();
  }

  void _close() {
    if (!_closing && _drafts.any((d) => d.filled || d.text.isNotEmpty)) {
      setState(() => _closing = true);
      return;
    }
    _finish(widget.request.end(AskStatus.dismissed));
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final result = _result;
    final body = result == null ? _form(ios) : _summary(result, ios);
    return Material(
      type: MaterialType.transparency,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: ios.cell,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: ios.separator, width: .5),
        ),
        child: MediaQuery.disableAnimationsOf(context)
            ? body
            : AnimatedSize(
                alignment: Alignment.topCenter,
                duration: const Duration(milliseconds: 150),
                curve: Curves.easeOut,
                child: body,
              ),
      ),
    );
  }

  Widget _summary(AskResult result, IosColors ios) {
    final answered = result.status == AskStatus.answered;
    final heading = switch (result.status) {
      AskStatus.answered =>
        result.answers.length == 1 ? '已回答' : '已回答 · ${result.answers.length} 题',
      AskStatus.dismissed when widget.stopped => '已关闭',
      AskStatus.skipped || AskStatus.dismissed => '已跳过',
      AskStatus.expired => '已过期',
      AskStatus.unavailable => '暂时无法回答',
    };
    final secondary = TextStyle(
      fontSize: 13.5,
      height: 1.5,
      color: ios.secondary,
    );
    final ink = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(
              switch (result.status) {
                AskStatus.answered => Icons.check_circle_outline,
                AskStatus.skipped ||
                AskStatus.dismissed => Icons.arrow_forward_rounded,
                _ => Icons.schedule_outlined,
              },
              size: 16,
              color: answered
                  ? Theme.of(context).colorScheme.primary
                  : ios.secondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                heading,
                style: secondary.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        for (final (i, q) in widget.request.questions.indexed) ...[
          const SizedBox(height: 8),
          Text(q.question, style: secondary),
          if (answered)
            Text(
              _value(result.answers[i]),
              style: TextStyle(
                fontSize: 15,
                height: 1.5,
                fontWeight: FontWeight.w600,
                color: ink,
              ),
            ),
        ],
      ],
    );
  }

  String _value(AskAnswer answer) => answer.skipped
      ? '已跳过'
      : [
          if (answer.selected.isNotEmpty) answer.selected.join('、'),
          ?answer.custom,
        ].join('\n');

  Widget _form(IosColors ios) {
    final q = _question;
    final d = _draft;
    final page = _page;
    final closing = _closing;
    final last = page + 1 == _drafts.length;
    final group = _drafts.length > 1;
    final instant = !q.multiple && !d.writing;
    final ink = Theme.of(context).colorScheme.onSurface;
    final accent = Theme.of(context).colorScheme.primary;
    final seconds = (_left.inMicroseconds / 1000000).ceil();
    // 页面已切换但上一帧的控件尚未卸载时，不能再提交旧题的点击。
    VoidCallback guard(VoidCallback action) => () {
      if (_page == page &&
          _closing == closing &&
          _result == null &&
          identical(d, _draft) &&
          _active()) {
        action();
      }
    };
    final close = AiPressable(
      tooltip: '关闭问题',
      onTap: guard(_close),
      child: SizedBox.square(
        dimension: 40,
        child: Icon(Icons.close_rounded, color: ios.secondary, size: 18),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_closing) ...[
          const Text(
            '放弃还没提交的回答？',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          _buttons(
            '返回填写',
            guard(() => setState(() => _closing = false)),
            '放弃回答',
            guard(_close),
          ),
        ] else ...[
          if (group)
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: page == 0
                        ? null
                        : AiPressable(
                            onTap: guard(() => _move(page - 1)),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.chevron_left_rounded,
                                    size: 16,
                                    color: accent,
                                  ),
                                  Flexible(
                                    child: Text(
                                      '上一题',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: accent,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
                Text(
                  '${page + 1}/${_drafts.length}',
                  semanticsLabel: '第 ${page + 1} 题，共 ${_drafts.length} 题',
                  style: TextStyle(fontSize: 13.5, color: ios.secondary),
                ),
                Expanded(
                  child: Align(alignment: Alignment.centerRight, child: close),
                ),
              ],
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      q.question,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                        color: ink,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  q.options.isEmpty
                      ? '填写'
                      : q.multiple
                      ? '可多选'
                      : '单选',
                  style: TextStyle(color: ios.secondary, fontSize: 12),
                ),
                if (!group && !instant) close,
              ],
            ),
          ),
          for (final option in q.options)
            _option(
              option,
              d.selected.contains(option),
              guard(() => _choose(option)),
            ),
          if (q.options.isNotEmpty)
            _option(
              '自己填写',
              d.writing,
              guard(
                () => setState(() {
                  if (!q.multiple) d.selected.clear();
                  d.writing = !d.writing;
                  d.skipped = false;
                  _error = null;
                }),
              ),
              own: true,
            ),
          if (d.writing)
            TextFormField(
              key: ObjectKey(d),
              initialValue: d.text,
              autofocus: q.options.isNotEmpty,
              minLines: 1,
              maxLines: 4,
              style: TextStyle(fontSize: 15, height: 1.55, color: ink),
              onChanged: (text) {
                if (_result != null || !identical(d, _draft)) return;
                setState(() {
                  d.text = text;
                  d.skipped = false;
                  _error = null;
                });
              },
              decoration: InputDecoration(
                hintText: '填写回答',
                filled: true,
                fillColor: ios.fill,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  vertical: 10,
                  horizontal: 12,
                ),
                counterText:
                    '${d.text.characters.length} / ${AskQuestion.customLimit}',
              ),
            ),
          if (_error case final message?)
            Text(message, style: TextStyle(fontSize: 13, color: ios.secondary)),
          const SizedBox(height: 10),
          _buttons(
            d.skipped ? '已跳过' : '跳过',
            guard(_skip),
            instant && (!last || !group)
                ? null
                : last
                ? '提交回答'
                : '下一题',
            d.filled || d.skipped ? guard(_advance) : null,
          ),
        ],
        if (seconds > 0 && seconds <= 60)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '还剩 $seconds 秒',
              style: TextStyle(fontSize: 12.5, color: ios.secondary),
            ),
          ),
      ],
    );
  }

  Widget _option(
    String label,
    bool picked,
    VoidCallback onTap, {
    bool own = false,
  }) {
    final ios = IosColors.of(context);
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: picked,
      child: AiPressable(
        onTap: onTap,
        scale: 1,
        radius: 10,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(width: .5, color: ios.separator)),
          ),
          child: Row(
            children: [
              if (own && !picked)
                AiIcon(AiIcons.pencil, size: 21, color: ios.secondary)
              else
                Container(
                  width: 21,
                  height: 21,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: picked ? colors.primary : null,
                    border: picked
                        ? null
                        : Border.all(color: ios.chevron, width: 1.6),
                  ),
                  child: picked
                      ? Icon(
                          Icons.check_rounded,
                          size: 15,
                          color: colors.onPrimary,
                        )
                      : null,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: own && !picked ? ios.secondary : colors.onSurface,
                    fontWeight: picked ? FontWeight.w600 : FontWeight.w500,
                    fontSize: 14.5,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buttons(
    String secondary,
    VoidCallback onSecondary,
    String? primary,
    VoidCallback? onPrimary,
  ) {
    final ios = IosColors.of(context);
    final colors = Theme.of(context).colorScheme;
    Widget button(String label, VoidCallback? onTap, {bool filled = false}) =>
        AiPressable(
          onTap: onTap,
          scale: .98,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(99),
              color: filled && onTap != null ? colors.onSurface : ios.fill,
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: filled && onTap != null
                    ? colors.surface
                    : colors.onSurface,
              ),
            ),
          ),
        );
    if (primary == null) {
      return button(secondary, onSecondary);
    }
    return Row(
      children: [
        Expanded(flex: _closing ? 1 : 2, child: button(secondary, onSecondary)),
        const SizedBox(width: 8),
        Expanded(
          flex: _closing ? 1 : 4,
          child: button(primary, onPrimary, filled: true),
        ),
      ],
    );
  }
}
