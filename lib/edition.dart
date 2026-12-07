import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'app_info.dart';

/// 用编译期常量隔离发行版，商店版移除更新代码路径。
const fullEdition = String.fromEnvironment('GUGA_EDITION') == 'full';

// iOS 新能力在设备验收完成前保持关闭。
const remoteUpdatesEnabled =
    fullEdition &&
    bool.fromEnvironment('GUGA_UPDATES', defaultValue: true) &&
    bool.fromEnvironment('dart.library.io');

/// 商店版也记录发行版转换，切回完整版时按首次启动处理。
Future<String> recordInstalledEdition() async {
  final file = File(
    '${(await getApplicationSupportDirectory()).path}/installed-edition.json',
  );
  Map<String, dynamic> data;
  try {
    data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  } catch (_) {
    data = {};
  }
  const edition = fullEdition ? 'full' : 'store';
  var transition = data['transition'] as int? ?? 0;
  if (data['edition'] != edition || data['build'] != appBuild) {
    transition++;
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'edition': edition,
        'build': appBuild,
        'transition': transition,
      }),
      flush: true,
    );
    await temp.rename(file.path);
  }
  return '$edition-$appBuild-$transition';
}
