import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:timetable/timetable.dart';

import 'ai_endpoint.dart';
import 'ai_settings.dart';
import 'features/workspaces/workspace.dart';
import 'glass_dock.dart';
import 'ios.dart';

/// 交给任意 AI 的提示词：带上作息、教学周、今天的日期和现有课表，
/// AI 才能把钟点换成节次、把「下周三」换成具体日期，并把调课、停课对上已有的课。
/// [note] 是用户的补充说明，接在最后，格式规则不让用户改，回复才能解析。
String aiImportPrompt(LocalTerm t, [String note = '']) {
  final today = schoolToday();
  final seen = <String>{};
  final mine = [
    for (final b in t.blocks)
      if (seen.add(
        '${b.courseKey}/${b.meetingKey}/${b.weekday}/${b.startSection}',
      ))
        '${b.name}：周${timetableWeekdayNames[b.weekday - 1]} 第 ${b.startSection}–${b.endSection} 节，${weeksLabel(b.weeks)}',
  ];
  return [
    '请识别我发给你的课程安排（课表截图、照片、调课或停课通知），整理成下面格式的 JSON。只输出一个 ```json 代码块，不要任何解释。',
    '',
    '{"courses":[{"name":"高等数学","weekday":1,"start_section":1,"end_section":2,"weeks":[1,2,3,4],"date":"","teacher":"张老师","location":"一教101"}]}',
    '',
    '规则：',
    '- weekday：周一=1，周二=2，……，周日=7',
    '- start_section / end_section：第几节到第几节，从 1 开始；只有钟点时按下面的作息换算',
    '- weeks：上课的教学周，逐个列出整数，例如「1-8 周单周」写 [1,3,5,7]',
    '- 只上一次、给的是具体日期（如「12 月 10 日」「下周三」）时，date 写成 YYYY-MM-DD，weekday 和 weeks 可以不写',
    '- 同一门课的每个上课时间单独写一条',
    '- teacher、location 没有就写空字符串',
    '- 看不清的课程直接跳过，不要猜',
    '',
    '如果是调课、停课或换教室通知，针对我课表里已有的课，加 op 字段（新增课程不写 op）：',
    '- 停课：{"op":"cancel","name":"高等数学","date":"2026-12-10","start_section":1}',
    '- 调课：{"op":"move","name":"高等数学","date":"2026-12-10","start_section":1,"to_date":"2026-12-12","to_start_section":3,"to_end_section":4,"location":"二教305"}',
    '- 只换教室：{"op":"move","name":"高等数学","weekday":1,"weeks":[10,11],"start_section":1,"location":"二教305"}',
    '- 原来的课用 date，或 weekday 加 weeks 指明；同一天有两节同名课时写 start_section',
    '- 调到的时间用 to_date，或只换星期时用 to_weekday；节数不变时可以不写 to_end_section',
    '- name 写成我课表里的课程名',
    '',
    '今天是 ${calendarDate(today)}，周${timetableWeekdayNames[today.weekday - 1]}。',
    '开学第一周从 ${calendarDate(timetableWeekStartForPage(t.start, 0))} 开始，本学期共 ${t.weeks} 个教学周。',
    '我的作息：',
    for (var i = 0; i < t.starts.length; i++)
      '第 ${i + 1} 节 ${t.starts[i]}-${t.ends[i]}',
    if (mine.isNotEmpty) ...['我现在的课表：', ...mine],
    if (note.trim().isNotEmpty) ...['', '补充说明：${note.trim()}'],
  ].join('\n');
}

/// AI 识别出的一项改动：新增手动课程，或者对已有课的停课、调课、换教室。
/// 后三种直接交给 [LocalTerm.adjust]，和手动调课生成同样的调整规则。
class AiChange {
  const AiChange.add(CustomCourseDraft this.course)
    : block = null,
      type = null,
      weeks = const {},
      target = null,
      offset = 0;
  const AiChange.adjust(
    CourseBlock this.block,
    ScheduleOverrideType this.type,
    this.weeks, {
    this.target,
    this.offset = 0,
  }) : course = null;

  final CustomCourseDraft? course;
  final CourseBlock? block;
  final ScheduleOverrideType? type;
  final Set<int> weeks;
  final CourseAdjustmentTarget? target;
  final int offset;

  void applyTo(LocalTerm t) => course != null
      ? t.saveManual(course!)
      : t.adjust(block!, type!, weeks, target: target, offset: offset);
}

/// 从 AI 回复里取出改动：优先代码块，其次第一个括号到最后一个括号。
/// 新增的是手动课程，教务导入的课只通过调整规则修改，不改原始排课。
List<AiChange> parseAiReply(String reply, LocalTerm t) {
  final body =
      RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(reply)?[1] ?? reply;
  final from = body.indexOf(RegExp(r'[\[{]'));
  if (from < 0) {
    throw const FormatException('回复里没有课程 JSON，请让 AI 按提示词重新输出');
  }
  final to = math.max(body.lastIndexOf('}'), body.lastIndexOf(']'));
  final Object? data;
  try {
    // 回复被截断时没有收尾括号，整段交给解码器以报「不完整」。
    data = jsonDecode(body.substring(from, to < from ? null : to + 1));
  } on FormatException {
    throw const FormatException('AI 回复的 JSON 不完整，请让它重新输出完整代码块');
  }
  final rows = data is Map ? data['courses'] : data;
  if (rows is! List || rows.isEmpty) {
    throw const FormatException('没有识别到课程，请换一张更清晰的图或补充文字');
  }
  final firstMonday = timetableWeekStartForPage(t.start, 0);
  int? integer(Object? v) => int.tryParse(v?.toString() ?? '');
  String? optional(Object? v) =>
      v is String && v.trim().isNotEmpty ? v.trim() : null;
  // 日期换成（星期，教学周）；开学前的日期记作第 0 周，后面按超出学期报错。
  (int, int)? dated(Object? v) {
    final d = DateTime.tryParse(optional(v) ?? '');
    if (d == null) return null;
    final days = DateTime.utc(d.year, d.month, d.day)
        .difference(
          DateTime.utc(firstMonday.year, firstMonday.month, firstMonday.day),
        )
        .inDays;
    return (d.weekday, days < 0 ? 0 : days ~/ 7 + 1);
  }

  List<int> listed(Object? v) => [
    for (final w in v is List ? v : const []) ?integer(w),
  ];
  void checkWeeks(String label, Iterable<int> weeks) {
    if (weeks.any((w) => w < 1 || w > t.weeks)) {
      throw FormatException('$label的时间超出本学期 ${t.weeks} 个教学周');
    }
  }

  void checkSections(String label, int? first, int? last) {
    if (first == null ||
        last == null ||
        first < 1 ||
        last < first ||
        last > t.starts.length) {
      throw FormatException('$label的节次不在 1–${t.starts.length} 节内');
    }
  }

  final blocks = t.blocks;
  return [
    for (final (i, row) in rows.indexed)
      () {
        if (row is! Map) {
          throw FormatException('第 ${i + 1} 条不是课程，请让 AI 重新输出');
        }
        final name = optional(row['name']);
        final label = name == null ? '第 ${i + 1} 条课程' : '「$name」';
        if (name == null) throw FormatException('$label缺少名称');
        var weekday = integer(row['weekday']);
        var weeks = listed(row['weeks']);
        if (dated(row['date']) case (final day, final week)) {
          weekday = day;
          weeks = [week];
        }
        if (weekday == null || weekday < 1 || weekday > 7 || weeks.isEmpty) {
          throw FormatException('$label缺少星期和上课周，或具体日期');
        }
        checkWeeks(label, weeks);
        final op = optional(row['op']) ?? 'add';
        final first = integer(row['start_section']);
        if (op == 'add') {
          final last = integer(row['end_section']);
          checkSections(label, first, last);
          return AiChange.add((
            name: name,
            weekday: weekday,
            startSection: first!,
            endSection: last!,
            weeks: (weeks.toSet().toList()..sort()),
            teacher: optional(row['teacher']),
            location: optional(row['location']),
            note: null,
          ));
        }
        if (op != 'cancel' && op != 'move') {
          throw FormatException('$label的 op「$op」无法识别，只支持 cancel、move');
        }
        // 对上课表里的课：名字相同或互相包含，同一天，这几周都上，给了节次时节次也要对上。
        final matches = [
          for (final b in blocks)
            if ((b.name == name ||
                    b.name.contains(name) ||
                    name.contains(b.name)) &&
                b.weekday == weekday &&
                (first == null || b.startSection == first) &&
                weeks.every(b.weeks.contains))
              b,
        ];
        final when =
            '第 ${weeks.join('、')} 周周${timetableWeekdayNames[weekday - 1]}';
        if (matches.isEmpty) {
          throw FormatException('课表里$when没有$label，请核对课程名和时间');
        }
        if (matches.length > 1) {
          throw FormatException('$when有不止一节$label，请让 AI 写明 start_section');
        }
        final block = matches.single;
        if (op == 'cancel') {
          return AiChange.adjust(
            block,
            ScheduleOverrideType.cancel,
            weeks.toSet(),
          );
        }
        var toDay = integer(row['to_weekday']) ?? block.weekday;
        var offset = 0;
        if (dated(row['to_date']) case (final day, final week)) {
          if (weeks.length > 1) {
            throw FormatException('$label调到具体日期时，原来的课只能是一周');
          }
          toDay = day;
          offset = week - weeks.single;
          checkWeeks(label, [week]);
        }
        if (toDay < 1 || toDay > 7) {
          throw FormatException('$label调到的星期无效');
        }
        final toFirst = integer(row['to_start_section']) ?? block.startSection;
        final toLast =
            integer(row['to_end_section']) ??
            toFirst + block.endSection - block.startSection;
        checkSections(label, toFirst, toLast);
        final room = optional(row['location']);
        final moved =
            offset != 0 ||
            toDay != block.weekday ||
            toFirst != block.startSection ||
            toLast != block.endSection;
        if (!moved && room == null) {
          throw FormatException('$label没有写调到哪里，也没有新教室');
        }
        return AiChange.adjust(
          block,
          moved
              ? ScheduleOverrideType.reschedule
              : ScheduleOverrideType.changeRoom,
          weeks.toSet(),
          target: (
            weekday: toDay,
            startSection: toFirst,
            endSection: toLast,
            newRoom: room,
          ),
          offset: offset,
        );
      }(),
  ];
}

/// 添加课程里的 AI 识别：复制提示词交给任意 AI，粘贴回复，核对后追加为手动课程。
/// GitHub 完整版（[aiBuiltinEnabled]）另可用用户自己填的 AI 接口直接识别图片或文字。
/// 回复都在本机解析，教务导入的课不受影响。
class AiImportPage extends StatefulWidget {
  const AiImportPage(this.store, {super.key});
  final WorkspaceStore store;
  @override
  State<AiImportPage> createState() => _AiImportState();
}

class _AiImportState extends State<AiImportPage> {
  late final revision = widget.store.revision;
  final reply = TextEditingController();
  final note = TextEditingController();
  final scroll = ScrollController();
  List<AiChange>? found;
  bool saving = false;
  String? error;

  LocalTerm get term => widget.store.book.active;

  bool asking = false;
  HttpClient? http;

  /// 用户在「AI 接口」里填的服务；没填 API Key 时为 null，直接识别的两行置灰。
  AiEndpoint? endpoint;

  @override
  void initState() {
    super.initState();
    if (aiBuiltinEnabled) loadEndpoint();
  }

  Future<void> loadEndpoint() async {
    final e = await loadAiEndpoint();
    if (mounted) setState(() => endpoint = e);
  }

  Future<void> openSettings() async {
    FocusScope.of(context).unfocus();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const AiSettingsPage()),
    );
    await loadEndpoint();
  }

  @override
  void dispose() {
    http?.close(force: true);
    reply.dispose();
    note.dispose();
    scroll.dispose();
    super.dispose();
  }

  void edited() => setState(() {
    found = null;
    error = null;
  });

  Future<void> copyPrompt() async {
    await Clipboard.setData(
      ClipboardData(text: aiImportPrompt(term, note.text)),
    );
    if (mounted) showDockToast(context, '提示词已复制');
  }

  Future<void> paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return;
    if (text == null || text.trim().isEmpty) {
      showDockToast(context, '剪贴板里没有文字');
      return;
    }
    reply.text = text;
    edited();
  }

  /// 有图时发图加提示词；没图时只发提示词，补充说明里粘贴的通知文字就是内容。
  Future<void> askEndpoint({required bool withImage}) async {
    FocusScope.of(context).unfocus();
    final e = endpoint;
    if (e == null) return;
    List<int>? image;
    var mime = 'image/jpeg';
    if (withImage) {
      final path = (await FilePicker.platform.pickFiles(
        type: FileType.image,
      ))?.files.single.path;
      if (path == null || !mounted) return;
      image = await File(path).readAsBytes();
      mime = switch (path.split('.').last.toLowerCase()) {
        'png' => 'image/png',
        'webp' => 'image/webp',
        'gif' => 'image/gif',
        _ => 'image/jpeg',
      };
    }
    setState(() {
      asking = true;
      found = null;
      error = null;
    });
    try {
      final text = await askAiEndpoint(
        http ??= HttpClient()..connectionTimeout = const Duration(seconds: 15),
        e,
        aiImportPrompt(term, note.text),
        image: image,
        mime: mime,
      );
      if (!mounted) return;
      reply.text = text;
      setState(() => asking = false);
      recognize();
    } on AiEndpointException catch (e) {
      if (mounted) {
        setState(() {
          asking = false;
          error = e.message;
        });
      }
    }
  }

  void recognize() {
    FocusScope.of(context).unfocus();
    try {
      setState(() {
        found = parseAiReply(reply.text, term);
        error = null;
      });
      // 结果排在列表最后，常在屏幕外；识别后滚过去给用户核对。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) {
          scroll.animateTo(
            scroll.position.maxScrollExtent,
            duration: IosSpring.smooth.settle,
            curve: IosSpring.smooth.curve,
          );
        }
      });
    } on FormatException catch (e) {
      setState(() => error = e.message);
    }
  }

  Future<void> save() async {
    final drafts = found!;
    setState(() => saving = true);
    try {
      await widget.store.change((b) {
        for (final d in drafts) {
          d.applyTo(b.active);
        }
      }, expected: revision);
      if (!mounted) return;
      final host = Navigator.of(context).context;
      Navigator.pop(context, true);
      if (host.mounted) showDockToast(host, '已${actionLabel(drafts)}');
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          error = widget.store.revision == revision
              ? '保存失败，请重试'
              : '课表已变化，请返回重新打开 AI 识别';
        });
      }
    }
  }

  /// 全是新增课程时说「添加 N 门课程」，含停课、调课时说「修改 N 项」。
  String actionLabel(List<AiChange> changes) =>
      changes.every((c) => c.course != null)
      ? '添加 ${changes.length} 门课程'
      : '修改 ${changes.length} 项';

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context), scheme = Theme.of(context).colorScheme;
    final drafts = found;
    String slot(int weekday, int first, int last) =>
        '周${timetableWeekdayNames[weekday - 1]} 第 $first–$last 节';
    // 每项改动在结果列表里的标题、说明和右侧标签。
    (String, String, String?) describe(AiChange c) {
      if (c.course case final d?) {
        return (
          d.name,
          [
            slot(d.weekday, d.startSection, d.endSection),
            weeksLabel(d.weeks),
            ?d.location,
          ].join(' · '),
          term.overlaps(d).isEmpty ? null : '冲突',
        );
      }
      final b = c.block!, weeks = weeksLabel(c.weeks);
      final from = '$weeks${slot(b.weekday, b.startSection, b.endSection)}';
      return switch (c.type!) {
        ScheduleOverrideType.cancel => (b.name, from, '停课'),
        ScheduleOverrideType.changeRoom => (
          b.name,
          '$from · 教室改为 ${c.target!.newRoom}',
          '换教室',
        ),
        _ => (
          b.name,
          '$from → ${c.offset == 0 ? '' : weeksLabel({for (final w in c.weeks) w + c.offset})}'
              '${slot(c.target!.weekday, c.target!.startSection, c.target!.endSection)}'
              '${c.target!.newRoom == null ? '' : ' · ${c.target!.newRoom}'}',
          '调课',
        ),
      };
    }

    final clashes = [
      for (final c in drafts ?? const <AiChange>[])
        if (c.course case final d?)
          if (term.overlaps(d) case final o when o.isNotEmpty)
            '「${d.name}」${overlapText(o)}',
    ];
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        backgroundColor: ios.page,
        appBar: AppBar(
          title: const Text('AI 识别课程'),
          backgroundColor: ios.page,
          scrolledUnderElevation: 0,
        ),
        body: ListView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 16),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            IosGroup(
              header: '补充说明（可选）',
              footer: '例如「第 5 节从 14:00 开始」「只要第二页的课」，会写进提示词的最后。也可以直接粘贴调课通知的文字。',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: TextField(
                    key: const ValueKey('guga-ai-note'),
                    controller: note,
                    // 只有 GitHub 完整版的「只识别文字」要跟着输入启用。
                    onChanged: aiBuiltinEnabled ? (_) => setState(() {}) : null,
                    minLines: 2,
                    maxLines: 6,
                    style: const TextStyle(fontSize: 14, height: 1.4),
                    decoration: InputDecoration.collapsed(
                      hintText: '给 AI 的补充说明',
                      hintStyle: TextStyle(color: ios.secondary),
                    ),
                  ),
                ),
              ],
            ),
            if (aiBuiltinEnabled)
              IosGroup(
                header: 'AI 识别',
                footer: switch (endpoint) {
                  final e? =>
                    '图片和补充说明会发送到 ${chatCompletionsUri(e.url).host} 的 AI 服务，只用于这次识别。',
                  null => '先在「AI 接口」里填入你自己的 API Key，才能直接识别。',
                },
                children: [
                  IosRow(
                    key: const ValueKey('guga-ai-endpoint'),
                    icon: Icons.key_rounded,
                    tint: const Color(0xFF8E8E93),
                    title: 'AI 接口',
                    value: endpoint?.model ?? '未设置',
                    chevron: true,
                    enabled: !asking && !saving,
                    onTap: openSettings,
                  ),
                  IosRow(
                    icon: Icons.image_search_rounded,
                    tint: const Color(0xFF007AFF),
                    title: asking ? '识别中…' : '选择图片识别',
                    enabled: endpoint != null && !asking && !saving,
                    onTap: () => askEndpoint(withImage: true),
                  ),
                  IosRow(
                    icon: Icons.notes_rounded,
                    tint: const Color(0xFFFF9500),
                    title: '只识别补充说明里的文字',
                    enabled:
                        endpoint != null &&
                        !asking &&
                        !saving &&
                        note.text.trim().isNotEmpty,
                    onTap: () => askEndpoint(withImage: false),
                  ),
                ],
              ),
            IosGroup(
              header: aiBuiltinEnabled ? '或者复制提示词' : '第一步',
              footer: '把提示词和课表截图、照片或通知一起发给豆包、Kimi、DeepSeek 等任意 AI。',
              children: [
                IosRow(
                  icon: Icons.content_copy_rounded,
                  tint: const Color(0xFFAF52DE),
                  title: '复制提示词',
                  subtitle: '已带上今天的日期、作息和 ${term.weeks} 个教学周',
                  onTap: copyPrompt,
                ),
              ],
            ),
            IosGroup(
              header: aiBuiltinEnabled ? '粘贴回复' : '第二步',
              footer: '识别出的课会追加为手动课程，教务导入的课不受影响。回复只在本机解析，不会上传。',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: TextField(
                    key: const ValueKey('guga-ai-reply'),
                    controller: reply,
                    minLines: 5,
                    maxLines: 10,
                    onChanged: (_) => edited(),
                    style: const TextStyle(fontSize: 14, height: 1.4),
                    decoration: InputDecoration.collapsed(
                      hintText: '粘贴 AI 的完整回复',
                      hintStyle: TextStyle(color: ios.secondary),
                    ),
                  ),
                ),
                IosRow(
                  icon: Icons.content_paste_rounded,
                  tint: const Color(0xFF34C759),
                  title: '从剪贴板粘贴',
                  onTap: paste,
                ),
              ],
            ),
            if (drafts != null)
              IosGroup(
                header: drafts.every((c) => c.course != null)
                    ? '识别结果 · ${drafts.length} 门'
                    : '识别结果 · ${drafts.length} 项',
                footer: clashes.isEmpty
                    ? null
                    : '${clashes.join('\n')}\n冲突的课仍会添加，课表上显示为橙色冲突块，点开可以调整或删除。',
                children: [
                  for (final (title, subtitle, tag) in drafts.map(describe))
                    IosRow(
                      title: title,
                      subtitle: subtitle,
                      trailing: tag == null
                          ? null
                          : Text(
                              tag,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: tag == '停课'
                                    ? scheme.error
                                    : const Color(0xFFFF9500),
                              ),
                            ),
                    ),
                ],
              ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            // 出错提示贴着按钮：上面多了补充说明后，列表里的提示常在屏幕外。
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                    child: Text(
                      error!,
                      style: TextStyle(color: scheme.error, fontSize: 14),
                    ),
                  ),
                ListenableBuilder(
                  listenable: reply,
                  builder: (context, _) => FilledButton(
                    key: const ValueKey('guga-ai-action'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: saving || asking || reply.text.trim().isEmpty
                        ? null
                        : drafts == null
                        ? recognize
                        : save,
                    child: Text(
                      saving
                          ? '添加中…'
                          : drafts == null
                          ? '识别'
                          : actionLabel(drafts),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
