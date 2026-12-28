import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final state in [
    'clean',
    'workspace',
    'old settings',
    'empty prefs',
    'memory',
    'session',
    'secure',
  ]) {
    test('M3B S1 安装首次写入与重启 $state', () async {
      final dir = await Directory.systemTemp.createTemp('m3b-install-');
      addTearDown(() => dir.delete(recursive: true));
      FlutterSecureStorage.setMockInitialValues({
        if (state == 'secure') 'ai.profiles': '[]',
      });
      final sessions = Directory('${dir.path}/ai_sessions');
      final storage = ChatStorage(root: sessions);
      switch (state) {
        case 'workspace':
          await File('${dir.path}/guga-workspaces-v1.json').writeAsString('{}');
        case 'old settings':
          await storage.savePrefs({
            'auto_memory': true,
            'memory_enabled': false,
          });
        case 'empty prefs':
          await storage.savePrefs({});
        case 'memory':
          await Directory('${dir.path}/ai_memory').create();
        case 'session':
          await sessions.create();
          await File('${sessions.path}/old.json').writeAsString('{}');
      }
      await ChatStorage.initializeMemoryDefaults(dir);
      final p = await storage.prefs();
      expect(
        p['auto_memory'] == true,
        state == 'clean' || state == 'old settings',
      );
      expect(p['reference_chats'] == true, state == 'clean');
      expect(p['memory_review_seen'], isNot(true));
      if (state == 'old settings') expect(p['memory_enabled'], isFalse);
      await storage.savePrefs({'auto_memory': false});
      await ChatStorage.initializeMemoryDefaults(dir);
      expect((await storage.prefs())['auto_memory'], isFalse);
    });
  }
}
