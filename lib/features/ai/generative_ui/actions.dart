import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../glass_dock.dart';
import '../../../ios.dart';
import 'protocol.dart';
import 'schema.dart' show isDraftQuestion;
import 'state.dart';

class StudyPlanDraft {
  const StudyPlanDraft(this.title, this.days, this.tasks);
  final String title;
  final int days;
  final List<({String subject, String title, int minutes})> tasks;
  String get preview => [
    '$days 天',
    for (final task in tasks)
      '${task.subject} · ${task.title} · ${task.minutes} 分钟',
  ].join('\n');

  factory StudyPlanDraft.parse(Object? data, GugaUiController controller) {
    const bad = FormatException('复习计划格式错误，请明确列出科目、任务和分钟数');
    String label(Object? v) {
      if (v is! String || v.trim().isEmpty || v.length > 80) throw bad;
      return v.trim();
    }

    if (data is! Map || data.length != 3) throw bad;
    final days = data['days'], tasks = data['tasks'];
    if (days is! int ||
        days < 1 ||
        days > 90 ||
        tasks is! List ||
        tasks.isEmpty ||
        tasks.length > 32) {
      throw bad;
    }
    final parsed = <({String subject, String title, int minutes})>[];
    for (final entry in tasks) {
      if (entry is! Map || entry.length != 3 || !entry.containsKey('minutes')) {
        throw bad;
      }
      final raw = entry['minutes'];
      final value = raw is Map ? controller.evaluate(raw) : raw;
      if (value is! num ||
          !value.isFinite ||
          value < 5 ||
          value > 720 ||
          value != value.round()) {
        throw bad;
      }
      parsed.add((
        subject: label(entry['subject']),
        title: label(entry['title']),
        minutes: value.round(),
      ));
    }
    return StudyPlanDraft(
      label(data['title']),
      days,
      List.unmodifiable(parsed),
    );
  }
}

/// 白名单受控动作回调集合：所有副作用动作均需真实用户交互触发，
/// 渲染与表达式求值期间绝不调用，流未完成（partial）时自动禁止副作用动作。
class GugaActionCallbacks {
  const GugaActionCallbacks({
    this.onDraftPrompt,
    this.onSendPrompt,
    this.onOpenSchedule,
    this.onOpenExam,
    this.onPreviewPlan,
    this.onSavePlan,
    this.onCopyOverride,
    this.onStatus,
  });

  final bool Function(String question)? onDraftPrompt;
  final Future<bool> Function(String prompt)? onSendPrompt;
  final Future<bool> Function(String? date)? onOpenSchedule;
  final Future<bool> Function(String? examId)? onOpenExam;
  final Future<void> Function(StudyPlanDraft draft)? onPreviewPlan;
  final Future<bool> Function(StudyPlanDraft draft)? onSavePlan;
  final Future<void> Function(String formattedText)? onCopyOverride;
  final void Function(String message)? onStatus;
}

class GugaActionResult {
  const GugaActionResult({required this.ok, required this.message});
  final bool ok;
  final String message;
}

class GugaActionDispatcher {
  const GugaActionDispatcher({this.callbacks = const GugaActionCallbacks()});

  final GugaActionCallbacks callbacks;

  Future<GugaActionResult> dispatch({
    required BuildContext? context,
    required GugaUiController controller,
    required Map<String, dynamic> action,
    bool userTriggered = true,
  }) async {
    GugaActionResult result;
    try {
      result = await _execute(context, controller, action, userTriggered);
    } on FormatException {
      result = const GugaActionResult(
        ok: false,
        message: '计划格式无效，请列出科目、任务和分钟数',
      );
    } catch (_) {
      result = const GugaActionResult(ok: false, message: '动作执行失败，请重试');
    }
    if (!result.ok) {
      if (context == null) {
        callbacks.onStatus?.call(result.message);
      } else if (context.mounted) {
        _notify(context, result.message);
      }
    }
    return result;
  }

  // 两代图解共用的唯一草稿入口，不能从表达式或事件抽样调用。
  GugaActionResult draft(
    BuildContext? context,
    Object? text, {
    required bool userTriggered,
  }) {
    if (!userTriggered ||
        context == null ||
        !context.mounted ||
        !isDraftQuestion(text) ||
        callbacks.onDraftPrompt == null) {
      return const GugaActionResult(ok: false, message: '当前不能填写追问');
    }
    return callbacks.onDraftPrompt!(text as String)
        ? const GugaActionResult(ok: true, message: '已填入输入框')
        : const GugaActionResult(ok: false, message: '请先处理当前草稿或等待回复完成');
  }

  Future<GugaActionResult> _execute(
    BuildContext? context,
    GugaUiController controller,
    Map<String, dynamic> action,
    bool userTriggered,
  ) async {
    if (!userTriggered) {
      return const GugaActionResult(ok: false, message: '动作只能由真实用户交互触发');
    }
    final type = action['type'];
    if (type is! String) {
      return const GugaActionResult(ok: false, message: '缺少动作类型');
    }

    // 未完成流仅允许查看，禁止触发副作用动作（本地状态修改除外）
    final isLocalOnly = type == 'set_state' || type == 'reset_state';
    if (!controller.ended && !isLocalOnly) {
      return const GugaActionResult(ok: false, message: '组件尚未生成完毕，暂不可执行该动作');
    }

    switch (type) {
      case 'set_state':
        final bind = action['bind'];
        if (!isSafeGugaId(bind)) {
          return const GugaActionResult(ok: false, message: '非法状态绑定');
        }
        try {
          controller.set(bind as String, action['value'] as Object);
          return const GugaActionResult(ok: true, message: '已更新状态');
        } catch (e) {
          return GugaActionResult(ok: false, message: '无法更新状态：$e');
        }

      case 'reset_state':
        controller.resetState();
        _notify(context, '已重置参数');
        return const GugaActionResult(ok: true, message: '已重置参数');

      case 'copy':
        final fields = action['fields'];
        if (fields is! List || fields.isEmpty) {
          return const GugaActionResult(ok: false, message: '未声明可复制字段');
        }
        final map = <String, Object>{};
        for (final f in fields) {
          if (!isSafeGugaId(f)) {
            return const GugaActionResult(ok: false, message: '包含非法字段名');
          }
          try {
            map[f as String] = controller.get(f);
          } catch (_) {
            return GugaActionResult(ok: false, message: '字段 $f 不存在');
          }
        }
        final formatted = const JsonEncoder.withIndent('  ').convert(map);
        if (callbacks.onCopyOverride != null) {
          await callbacks.onCopyOverride!(formatted);
          if (context != null && context.mounted) {
            _notify(context, '已复制当前参数');
          } else {
            callbacks.onStatus?.call('已复制当前参数');
          }
          return const GugaActionResult(ok: true, message: '已复制当前参数');
        }
        try {
          await Clipboard.setData(ClipboardData(text: formatted));
          if (context != null && context.mounted) {
            _notify(context, '已复制当前参数');
          } else {
            callbacks.onStatus?.call('已复制当前参数');
          }
          return const GugaActionResult(ok: true, message: '已复制当前参数');
        } catch (_) {
          if (context != null && context.mounted) {
            await _showManualCopySheet(context, formatted);
          }
          return const GugaActionResult(ok: false, message: '请手动复制参数');
        }

      case 'draft_prompt':
        return draft(
          context,
          action.length == 2 ? action['text'] : null,
          userTriggered: userTriggered,
        );
      case 'send_prompt':
        if (callbacks.onSendPrompt == null) {
          return const GugaActionResult(ok: false, message: '当前环境未启用对话发送');
        }
        final template = action['template'];
        if (template is! String || template.trim().isEmpty) {
          return const GugaActionResult(ok: false, message: '缺少提示词模板');
        }
        final fields = action['fields'] is List
            ? (action['fields'] as List).whereType<String>().toList()
            : const <String>[];
        final params = <String, Object>{};
        var rendered = template.trim();
        for (final f in fields) {
          if (!isSafeGugaId(f)) continue;
          final v = controller.get(f);
          params[f] = v;
          rendered = rendered.replaceAll('{{$f}}', '$v');
        }
        if (params.isNotEmpty && !template.contains('{{')) {
          rendered = '$rendered\n参数：${jsonEncode(params)}';
        }
        if (context != null && context.mounted) {
          final ok = await showIosDialog<bool>(
            context: context,
            builder: (ctx) => CupertinoAlertDialog(
              title: const Text('确认发送以下参数给 AI？'),
              content: Text(rendered),
              actions: [
                CupertinoDialogAction(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                CupertinoDialogAction(
                  isDefaultAction: true,
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('发送'),
                ),
              ],
            ),
          );
          if (ok != true) {
            return const GugaActionResult(ok: false, message: '已取消发送');
          }
        }
        if (context == null ||
            !context.mounted ||
            !await callbacks.onSendPrompt!(rendered)) {
          return const GugaActionResult(ok: false, message: '请求未完成');
        }
        return const GugaActionResult(ok: true, message: '已发送请求');

      case 'open_schedule':
        final date = action['date'] is String ? action['date'] as String : null;
        if (callbacks.onOpenSchedule == null) {
          return const GugaActionResult(ok: false, message: '当前环境不支持跳转课表');
        }
        if (!await callbacks.onOpenSchedule!(date)) {
          return const GugaActionResult(ok: false, message: '无法打开课表');
        }
        return const GugaActionResult(ok: true, message: '已打开课表');

      case 'open_exam':
        final examId = action['examId'] is String
            ? action['examId'] as String
            : null;
        if (callbacks.onOpenExam == null) {
          return const GugaActionResult(ok: false, message: '当前环境不支持打开考试');
        }
        if (!await callbacks.onOpenExam!(examId)) {
          return const GugaActionResult(ok: false, message: '无法打开考试详情');
        }
        return const GugaActionResult(ok: true, message: '已打开考试详情');

      case 'preview_plan':
      case 'save_plan':
        final draft = StudyPlanDraft.parse(action['plan'], controller);
        if (type == 'preview_plan' && callbacks.onPreviewPlan != null) {
          await callbacks.onPreviewPlan!(draft);
          return const GugaActionResult(ok: true, message: '已打开计划预览');
        }
        if (type == 'save_plan' && callbacks.onSavePlan != null) {
          final saved = await callbacks.onSavePlan!(draft);
          return GugaActionResult(
            ok: saved,
            message: saved ? '已保存复习计划' : '未保存复习计划',
          );
        }
        return const GugaActionResult(ok: false, message: '当前环境未连接计划服务');

      default:
        return GugaActionResult(ok: false, message: '动作未授权：$type');
    }
  }

  void _notify(BuildContext? context, String message) {
    if (callbacks.onStatus != null) {
      callbacks.onStatus!(message);
      return;
    }
    if (context != null && context.mounted) {
      showDockToast(context, message);
    }
  }

  Future<void> _showManualCopySheet(BuildContext context, String text) =>
      showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        backgroundColor: IosColors.of(context).page,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (ctx) => Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '当前系统未允许自动剪贴板，请手动复制：',
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: IosColors.of(ctx).cell,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: SelectableText(
                  text,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
      );
}
