import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';

import '../features/workspaces/workspace.dart';
import 'mi_band_7.dart';
import 'vela_rpk.dart';
import 'wear_devices.dart';
import 'wear_schedule.dart';

typedef WearExport = (Uint8List, String);

Uint8List _archive(Map<String, Uint8List> files) {
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile.bytes(e.key, e.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Future<Map<String, Uint8List>> velaFiles(
  LocalTerm term,
  BandModel model, {
  required bool compiled,
  bool includeSeats = false,
}) async {
  if (model.app != WristApp.vela) throw const FormatException('请选择 Vela 手环');
  final data = packWearEvents(
    wearEvents(term, includeSeats: includeSeats),
    term,
  );
  Future<String> read(String path) =>
      rootBundle.loadString('assets/vela/$path');
  final manifest = jsonDecode(await read('manifest.json'));
  final width = model.capsule ? 192 : 288;
  manifest['config']['designWidth'] = width;
  // 与设计稿使用同一单位。外环由 4 个原生圆弧和直线拼成，无需生成整屏位图。
  final shape = [
    width,
    (model.height * width / model.width).round(),
    model.capsule ? 96 : 42,
  ];
  final ext = compiled ? 'js' : 'ux';
  final source = await read('index.$ext');
  final script = compiled ? source : await withWearAgenda(source);
  const marker = '"GUGA_SCHEDULE_V1"';
  if (marker.allMatches(script).length != 1) {
    throw const FormatException('请更新手环模板');
  }
  // 工程的 UX 还要防止课名中的结束标签提前关闭 script。
  final value = jsonEncode(jsonEncode([...(jsonDecode(data) as List), shape]))
      .replaceAll('<', r'\u003c')
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
  final files = <String, Uint8List>{
    if (compiled) 'manifest-watch.json': utf8.encode(jsonEncode(manifest)),
    'manifest.json': utf8.encode(
      jsonEncode({
        ...manifest,
        if (compiled) ...{'minAPILevel': 1, 'packageInfo': _toolkit},
      }),
    ),
    'app.$ext': utf8.encode(await read('app.$ext')),
    'pages/index/index.$ext': utf8.encode(script.replaceFirst(marker, value)),
    'common/icon.png': await wearIcon(png: true),
    'common/LICENSE.txt': utf8.encode(await rootBundle.loadString('LICENSE')),
    for (final entry in (await wearPets(png: true, scale: 4)).entries)
      'common/${entry.key}': entry.value,
    if (compiled)
      'META-INF/build.txt': utf8.encode('toolkit=2.0.5\ncomponent=true'),
  };
  return files;
}

const _toolkit = {'toolkit': '2.0.5', 'component': true};

Future<Uint8List> velaPackage(
  LocalTerm term,
  BandModel model,
  VelaSigner signer, {
  bool includeSeats = false,
}) async {
  final files = await velaFiles(
    term,
    model,
    compiled: true,
    includeSeats: includeSeats,
  );
  return buildVelaRpk(files, signer, jsonEncode(_toolkit));
}

Future<WearExport> velaExport(
  LocalTerm term,
  BandModel model, {
  bool project = false,
  bool includeSeats = false,
}) async {
  final suffix = 'vela-${model.width}x${model.height}';
  if (Platform.isAndroid && !project) {
    final key = await VelaSigner.android();
    return (
      await velaPackage(term, model, key, includeSeats: includeSeats),
      '$suffix.rpk',
    );
  }
  final files = await velaFiles(
    term,
    model,
    compiled: false,
    includeSeats: includeSeats,
  );
  return (
    _archive({
      'package.json': utf8.encode(
        jsonEncode({
          'name': 'guga-wrist',
          'private': true,
          'scripts': {'build': 'aiot build'},
          'devDependencies': {'aiot-toolkit': '2.0.5'},
        }),
      ),
      'LICENSE': utf8.encode(await rootBundle.loadString('LICENSE')),
      'README.txt': utf8.encode(
        '解压后在工程目录执行 npm install 和 npm run build。安装包在 dist 目录。请避免在名为 build 的目录中编译。',
      ),
      for (final entry in files.entries) 'src/${entry.key}': entry.value,
    }),
    '$suffix.zip',
  );
}

/// 将页面交给 Zeus 的 Page 注册器。Zeus 负责编译和目标机图片转换。
Future<WearExport> zeppExport(
  LocalTerm term, {
  bool includeSeats = false,
}) async {
  final data = packWearEvents(
    wearEvents(term, includeSeats: includeSeats),
    term,
  );
  Future<String> read(String path) =>
      rootBundle.loadString('assets/mi_band_7/$path');
  final base = jsonDecode(await read('app.json'));
  final script = (await withWearAgenda(await read('index.js')))
      .replaceFirst('/* GUGA_AMAZFIT */false', 'true')
      .replaceFirst(
        r'__$$hmAppManager$$__.currentApp.current.module = DeviceRuntimeCore.Page(',
        'Page(',
      )
      .replaceFirst('/* GUGA_DATA */null', data);
  final manifest = {
    'configVersion': 'v2',
    'app': base['app'],
    'runtime': base['runtime'],
    'targets': {
      'band': {
        'module': base['module'],
        'designWidth': 194,
        'platforms': [
          for (final id in [252, 253, 254])
            {'name': 'amazfit-band-7', 'deviceSource': id},
        ],
      },
    },
    'permissions': [],
    'i18n': base['i18n'],
    'defaultLanguage': base['defaultLanguage'],
  };
  return (
    _archive({
      'app.json': utf8.encode(jsonEncode(manifest)),
      'app.js': utf8.encode('App({globalData:{},onCreate(){},onDestroy(){}})'),
      'page/index.js': utf8.encode(script),
      'assets/band/icon.png': await wearIcon(png: true),
      'assets/band/raw/LICENSE.txt': utf8.encode(
        await rootBundle.loadString('LICENSE'),
      ),
      for (final entry in (await wearPets(png: true)).entries)
        'assets/band/${entry.key}': entry.value,
      'LICENSE': utf8.encode(await rootBundle.loadString('LICENSE')),
      'README.txt': utf8.encode(
        '需要 Zepp 开发者模式。用你在 Zepp 开放平台申请的 appId 替换 app.json 的示例值，再运行 zeus build 或 zeus preview。',
      ),
    }),
    'amazfit-band7.zip',
  );
}
