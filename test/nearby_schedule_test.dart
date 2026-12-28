import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/workspaces/transfer.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/platform/nearby_schedule.dart';
import 'package:timetable/timetable.dart';

LocalTerm _sample() {
  final t = LocalTerm.create('春季高数')
    ..school = 'secret-campus'
    ..schoolConfig = {'account': 'secret-id'}
    ..sourceTerm = 'secret-term'
    ..appearance = {'background': 'secret-file'}
    ..wristMode = true
    ..reminders = true;
  t.courses.add(
    Course(
      courseKey: 'c1',
      semesterId: t.id,
      source: CourseSource.manual,
      name: '高等数学',
      meetings: const [
        Meeting(
          meetingKey: 'm1',
          weekday: 1,
          startSection: 1,
          endSection: 2,
          weeks: {1, 2},
          room: 'A301',
          note: 'secret-meeting',
        ),
      ],
    ),
  );
  t.exams.add(
    LocalExam(
      id: 'exam1',
      name: '期中',
      date: '2027-04-12',
      start: '09:00',
      end: '11:00',
      seat: 'secret-seat',
      note: 'secret-note',
    ),
  );
  return t;
}

Future<Uint8List> _deliver(
  NearbyInbox box,
  Uint8List request,
  int length,
  int mtu,
) async {
  Uint8List? response;
  for (var start = 0; start < request.length; start += mtu) {
    response = await box.add(
      Uint8List.sublistView(request, start, min(start + mtu, request.length)),
    );
  }
  expect(response, hasLength(length));
  return response!;
}

void main() {
  for (final size in [20, 36, 182, 512]) {
    test('分片 $size 字节，只有确认导入后才会新增课表', () async {
      final dir = await Directory.systemTemp.createTemp('guga-nearby');
      addTearDown(() => dir.delete(recursive: true));
      final store = WorkspaceStore(File('${dir.path}/book.json'));
      await store.load();
      final active = store.book.activeId;
      final t = _sample();
      const code = '00345678';
      final box = NearbyInbox(code);
      await sendNearbySchedule(t, code, (request, length) {
        expect(
          utf8.decode(request, allowMalformed: true),
          isNot(contains('高等数学')),
        );
        return _deliver(box, request, length, size);
      });
      expect(box.archive, isNot(contains('secret-')));
      expect(box.archive, isNot(contains(t.workspace)));
      expect(t.exams.single.seat, 'secret-seat');
      final draft = parseScheduleFile(
        'received.guga.json',
        box.archive!,
        store.book.active,
      );
      expect(store.book.tables, hasLength(1));
      expect(store.book.activeId, active);
      await draft.commit(
        store,
        store.revision,
        newTable: true,
        startDate: draft.start!,
      );
      final copy = store.book.active;
      expect(store.book.tables, hasLength(2));
      expect(copy.id, isNot(anyOf(active, t.id)));
      expect(copy.courses.single.meetings.single.room, 'A301');
      expect(copy.exams.single.name, '期中');
      expect(copy.reminders || copy.wristMode, isFalse);
      expect(copy.school, isNull);
      await expectLater(box.add(Uint8List(1)), throwsFormatException);
    });
  }
  test('接收码错误时只交换配对信息，课表不离开发送端', () async {
    var requests = 0;
    final box = NearbyInbox('99123456');
    await expectLater(
      sendNearbySchedule(_sample(), '99123457', (bytes, n) {
        requests++;
        return _deliver(box, bytes, n, 20);
      }),
      throwsFormatException,
    );
    expect(requests, 1);
    expect(box.archive, isNull);
    expect(validNearbyCode(newNearbyCode()), isTrue);
    expect(validNearbyCode('123 4567'), isFalse);
  });
  test('拒收损坏的密文、超长分片和超大文件', () async {
    final code = newNearbyCode();
    final box = NearbyInbox(code);
    var request = 0;
    await expectLater(
      sendNearbySchedule(_sample(), code, (bytes, n) {
        if (++request == 2) bytes.last ^= 1;
        return _deliver(box, bytes, n, 64);
      }),
      throwsA(anything),
    );
    expect(request, 2);
    expect(box.archive, isNull);
    await expectLater(box.add(Uint8List(12)), throwsFormatException);
    await expectLater(
      NearbyInbox(code).add(Uint8List(513)),
      throwsFormatException,
    );
    final large = _sample()..name = '课' * 200000;
    await expectLater(
      sendNearbySchedule(large, code, (_, _) => fail('不应建立连接')),
      throwsFormatException,
    );
  });
}
