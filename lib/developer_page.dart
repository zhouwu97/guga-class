import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'features/workspaces/workspace.dart';
import 'glass_dock.dart';
import 'ios.dart';

/// 开发者模式里的「本机数据」：只读查看课表文件的 JSON，可整段复制。
class DeveloperDataPage extends StatelessWidget {
  const DeveloperDataPage(this.data, {super.key});
  final Json data;

  @override
  Widget build(BuildContext context) {
    final text = const JsonEncoder.withIndent('  ').convert(data);
    final ios = IosColors.of(context);
    return Scaffold(
      backgroundColor: ios.page,
      appBar: AppBar(
        title: const Text('本机数据'),
        backgroundColor: ios.page,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            tooltip: '复制',
            icon: const Icon(Icons.copy_rounded),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) showDockToast(context, '已复制');
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: ios.cell,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: SizedBox(
              width: double.infinity,
              child: SelectableText(
                text,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
