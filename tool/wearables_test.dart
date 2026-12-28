// 只生成演示数据，不读取用户的本地课表。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/workspaces/transfer.dart'
    show backupSchedule;
import 'package:guga_schedule/platform/wear_devices.dart';
import 'package:guga_schedule/platform/wear_image.dart';
import 'package:guga_schedule/platform/wear_packages.dart';
import 'package:guga_schedule/platform/wear_schedule.dart';
import 'package:guga_schedule/platform/vela_rpk.dart';

import 'mi_band_7_test.dart' show demo;

Future<Uint8List> _node(String program, [String? arg]) async {
  final r = await Process.run('node', ['-e', program, if (arg != null) arg]);
  if (r.exitCode != 0) throw StateError(r.stderr.toString());
  return base64Decode(r.stdout.toString().trim());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('生成多设备演示包与手环日历', () async {
    final term = demo();
    final list = wearEvents(term);
    final out = await Directory('output/wrist-demo').create(recursive: true);
    Future<File> write(String name, List<int> data) =>
        File('${out.path}/$name').writeAsBytes(data, flush: true);
    await write('demo.guga.json', utf8.encode(backupSchedule(term)));
    await write('demo.ics', utf8.encode(wearCalendar(list, term.advance)));
    await write('amazfit-band7.zip', (await zeppExport(term)).$1);
    const cert =
        "const cert=new (require('crypto').X509Certificate)(require('fs').readFileSync('output/vela-tool/sign/certificate.pem'));";
    final sign = VelaSigner(
      await _node("${cert}console.log(cert.raw.toString('base64'))"),
      await _node(
        "${cert}console.log(cert.publicKey.export({format:'der',type:'spki'}).toString('base64'))",
      ),
      (b) => _node(
        "console.log(require('crypto').sign('sha256',Buffer.from(process.argv[1],'base64'),require('fs').readFileSync('output/vela-tool/sign/private.pem')).toString('base64'))",
        base64Encode(b),
      ),
    );
    final screens = <String>{};
    for (final model in bandFamilies.first.models) {
      if (model.app != WristApp.vela || !screens.add(model.size)) continue;
      final file = 'vela-${model.width}x${model.height}';
      await write('$file.rpk', await velaPackage(term, model, sign));
      await write(
        '$file.zip',
        (await velaExport(term, model, project: true)).$1,
      );
    }
    const font = String.fromEnvironment('GUGA_DEMO_FONT');
    if (font.isNotEmpty) {
      final loader = FontLoader('Roboto')
        ..addFont(File(font).readAsBytes().then(ByteData.sublistView));
      await loader.load();
      final seen = <String>{};
      final lessons = list.where((e) => e.date == list.first.date).toList();
      for (final model in bandFamilies.expand((e) => e.models)) {
        if (!model.supportsImage || !seen.add(model.size)) continue;
        final painter = WearImage(model, lessons, ClockSpace.top, 0);
        await write(
          'screen-${model.width}x${model.height}.png',
          await painter.png(),
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
