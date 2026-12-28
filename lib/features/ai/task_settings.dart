import 'package:flutter/material.dart';

import '../../ai_settings.dart';
import '../../ui.dart';
import 'agent_budget.dart';

class TaskSettingsPage extends StatefulWidget {
  const TaskSettingsPage({
    super.key,
    required this.initial,
    required this.model,
    required this.window,
    this.feedbackWindow = 0,
    this.onWindowRechecked,
  });
  final TaskLimits initial;
  final String model;
  final int window;
  final int feedbackWindow;
  final VoidCallback? onWindowRechecked;
  @override
  State<TaskSettingsPage> createState() => _TaskSettingsState();
}

class _TaskSettingsState extends State<TaskSettingsPage> {
  static const _decimal = {'inputPrice', 'outputPrice', 'cost'};
  late final _values = widget.initial.toJson();
  late final _fields = {
    for (final key in ['window', 'input', 'output', ..._decimal])
      key: TextEditingController(
        text: _values[key] == 0 ? '' : '${_values[key]}',
      ),
  };
  final _errors = <String, String>{};
  bool _editedWindow = false;

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  String? _read(String key) {
    final text = _fields[key]!.text.trim();
    final n = text.isEmpty
        ? 0
        : _decimal.contains(key)
        ? double.tryParse(text)
        : int.tryParse(text);
    if (n == null || !n.isFinite || n < 0 || n > 100000000) {
      return '请填写有效非负数';
    }
    if (key == 'window' && n > 0 && (n < 1024 || n > 10000000)) {
      return '请输入 1024 至 10000000';
    }
    _values[key] = n;
    return null;
  }

  void _save() {
    final errors = {for (final key in _fields.keys) key: ?_read(key)};
    setState(
      () => _errors
        ..clear()
        ..addAll(errors),
    );
    // 出错的那行可能滑出了屏幕，再用提示条说一遍。
    if (errors.isNotEmpty) return showDockToast(context, errors.values.first);
    final v = TaskLimits.read(_values);
    if (v.cost > 0 && (v.inputPrice <= 0 || v.outputPrice <= 0)) {
      return showDockToast(context, '请同时填写输入和输出单价');
    }
    if (_editedWindow && v.window > 0) widget.onWindowRechecked?.call();
    Navigator.pop(context, v);
  }

  Widget _field(String key, String label) => IosFieldRow(
    key: ValueKey('budget-$key'),
    label: label,
    hint: '未设置',
    labelWidth: .58,
    controller: _fields[key]!,
    error: _errors[key],
    keyboardType: TextInputType.numberWithOptions(
      decimal: _decimal.contains(key),
    ),
    onChanged: (_) {
      if (key == 'window') _editedWindow = true;
      if (_errors.containsKey(key)) setState(() => _errors.remove(key));
    },
  );

  @override
  Widget build(BuildContext context) => IosGroupedPage(
    title: '任务预算与恢复',
    actions: [IosTextButton('保存', bold: true, onPressed: _save)],
    // 不用按需构建的列表：输入框滑出屏幕也要留着内容和焦点。
    body: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 32),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IosGroup(
            header: '当前模型',
            footer:
                '${AiProfiles.windowSummary(widget.window, widget.initial.window, feedback: widget.feedbackWindow)}。',
            children: [IosRow(title: widget.model)],
          ),
          IosGroup(
            header: '用量上限',
            footer: '仅用于当前接口和模型。留空或填 0 表示不另设限。',
            children: [
              _field('window', '已核对的接口上下文上限'),
              _field('input', '整轮输入 Token'),
              _field('output', '整轮输出 Token'),
            ],
          ),
          IosGroup(
            header: '费用估算',
            footer: '按预估输入和预留输出控制新请求，有分项用量时重新结算。图片、推理、缓存和工具服务可能另行计费，请以服务商账单为准。',
            children: [
              _field('inputPrice', '每百万输入 Token 单价'),
              _field('outputPrice', '每百万输出 Token 单价'),
              _field('cost', '每轮预算（同一币种）'),
            ],
          ),
          IosGroup(
            header: '恢复',
            footer:
                '加密保存普通文字任务的问题、进度和已用预算。意外中断后，可从对话列表主动继续，沿用剩余额度并重新核对权限和资料，可能再次计费。临时对话、附件和可能已写入的操作不恢复。达到上限后点「继续」会开启新一轮，不受此开关影响。',
            children: [
              IosRow(
                title: '保留安全恢复点',
                trailing: IosSwitch(
                  value: _values['recovery'] == true,
                  onChanged: (v) => setState(() => _values['recovery'] = v),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
