import 'package:flutter/widgets.dart';

/// 通知栏、权限框等短暂失焦仍属于前台；隐藏、暂停或退出才取消请求。
bool updatesInBackground(AppLifecycleState state) =>
    state == AppLifecycleState.paused ||
    state == AppLifecycleState.hidden ||
    state == AppLifecycleState.detached;
