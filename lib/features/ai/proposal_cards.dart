part of 'assistant.dart';

extension _ProposalCards on _AssistantState {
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
}
