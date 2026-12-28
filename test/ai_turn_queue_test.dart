import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/chat_queue.dart';
import 'package:guga_schedule/features/ai/session.dart';

void main() {
  late ChatSession session;
  late ChatQueue queue;
  setUp(() {
    session = ChatSession('学期一');
    queue = session.queueFor(incognito: false);
  });

  test('三条上限，按编号去重，同样的文字可以由用户另发一次', () {
    final first = queue.enqueue('先看课表', id: '1')!;
    expect(first.owner.sessionId, session.id);
    expect(first.owner.term, session.term);
    expect(queue.enqueue('先看课表', id: '1'), isNull);
    expect(queue.enqueue('改过的文字', id: '1'), isNull);
    expect(queue.enqueue('   '), isNull);
    expect(queue.enqueue('密钥', containsCredential: (s) => s == '密钥'), isNull);
    queue.enqueue('先看课表');
    queue.enqueue('最后一条');
    expect(queue.full, isTrue);
    expect(queue.enqueue('多一条'), isNull);
    expect(queue.items.map((e) => e.order), [1, 2, 3]);
    expect(() => queue.items.clear(), throwsUnsupportedError);
  });

  test('只改原位置，旧修订、其他对话和已取走条目都不能改撤', () {
    final first = queue.enqueue('第一条')!;
    final second = queue.enqueue('第二条')!;
    final other = ChatSession('学期一').queueFor(incognito: false);
    expect(other.withdraw(second), isFalse);
    final changed = queue.edit(second, '换个说法')!;
    expect(changed.revision, greaterThan(second.revision));
    expect(changed.order, second.order);
    expect(queue.edit(second, '旧编辑'), isNull);
    expect(queue.edit(changed, ' '), isNull);
    expect(queue.withdraw(second), isFalse);
    expect(queue.claim(immediate: second), isNull);
    expect(queue.claim(editingId: first.id), isNull);
    expect(queue.claim(waitingForCard: true), isNull);
    final claim = queue.claim()!;
    expect(queue.withdraw(first), isFalse);
    expect(queue.edit(claim, '改'), isNull);
    expect(queue.claim(), isNull);
    expect(queue.withdraw(changed), isTrue);
    expect(queue.returnUnsent(claim), isTrue);
    expect(queue.paused, isTrue);
    expect(queue.claim(), isNull);
    queue.resume();
    expect(queue.claim()!.id, first.id);
    expect(queue.returnUnsent(claim), isFalse);
  });

  test('立即取第二条，其余保持顺序，按停止才暂停', () {
    final a = queue.enqueue('甲')!,
        b = queue.enqueue('乙')!,
        c = queue.enqueue('丙')!;
    final claim = queue.claim(immediate: b, waitingForCard: true)!;
    expect(claim.state, QueueState.sending);
    expect(queue.claim(immediate: b), isNull);
    expect(queue.sent(claim, session.record('user', claim.text)), isTrue);
    expect(queue.paused, isFalse);
    expect(queue.items, [a, c]);
    final next = queue.claim()!;
    expect(next.id, a.id);
    queue.pause();
    expect(queue.sent(next, session.record('user', next.text)), isTrue);
    expect(queue.claim(), isNull);
    queue.resume();
    expect(queue.claim()!.id, c.id);
  });

  test('分支不继承，原地编辑后保留文字，旧会话版本失效', () {
    session.record('user', '原问');
    final item = queue.enqueue('私有草稿')!;
    expect(session.forkBefore(0).queueFor(incognito: false).items, isEmpty);
    final replaced = session
        .forkBefore(0, inPlace: true)
        .queueFor(incognito: false);
    expect(replaced.paused, isTrue);
    expect(replaced.items.single.text, item.text);
    expect(replaced.withdraw(item), isFalse);
    session.reset();
    expect(session.queueFor(incognito: false).withdraw(item), isFalse);
    expect(session.queueFor(incognito: false).paused, isTrue);
  });

  test('加密存档外没有待发内容，重开只读回原对话，删除一并清除', () async {
    final root = await Directory.systemTemp.createTemp('guga-queue-');
    addTearDown(() => root.delete(recursive: true));
    ChatStorage disk() =>
        ChatStorage(root: root, keyProvider: () async => List.filled(32, 97));
    session.record('user', '现有问题');
    final a = queue.enqueue('待发甲')!;
    final b = queue.enqueue('待发乙', skill: 'adjust')!;
    final edited = queue.edit(b, '待发乙修改后')!;
    expect(jsonEncode(session.toJson()), isNot(contains('待发')));
    expect(session.messages, hasLength(1));
    final saved = disk().save(session);
    queue.withdraw(a);
    await saved;
    final file = File('${root.path}/${session.id}.json');
    final raw = await file.readAsString();
    expect(jsonDecode(raw)['enc'], 'aes-256-gcm');
    expect(raw, isNot(contains('待发')));
    final restored = (await disk().list('学期一')).single;
    final copy = restored.queueFor(incognito: false);
    expect(copy.paused, isTrue);
    expect(copy.claim(), isNull);
    expect(copy.items.map((e) => e.text), ['待发甲', '待发乙修改后']);
    expect(copy.items.last.revision, edited.revision);
    expect(copy.items.last.skill, 'adjust');
    copy.resume();
    expect(copy.claim(immediate: copy.items.last)!.skill, 'adjust');
    expect(copy.items.first.owner, a.owner);
    await disk().save(restored, delete: true);
    expect(await disk().list(null), isEmpty);
  });

  test('无痕队列永不写盘，旧明文也不能注入待发消息', () async {
    final root = await Directory.systemTemp.createTemp('guga-queue-');
    addTearDown(() => root.delete(recursive: true));
    final disk = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 102),
    );
    final temp = ChatSession('临时');
    final memory = temp.queueFor(incognito: true);
    memory.enqueue('内存文字');
    expect(memory.archive(), isNull);
    expect(() => temp.queueFor(incognito: false), throwsStateError);
    await disk.save(temp);
    expect(
      (await disk.list('临时')).single.queueFor(incognito: false).items,
      isEmpty,
    );
    queue.enqueue('伪造文字');
    final file = File('${root.path}/${session.id}.json');
    await file.writeAsString(
      jsonEncode({...session.toJson(), 'messageQueue': queue.archive()}),
    );
    expect(
      (await disk.list(session.term)).single.queueFor(incognito: false).items,
      isEmpty,
    );
  });

  test('恢复按用户消息编号对账，发送不明的条目不能自动重试', () async {
    final root = await Directory.systemTemp.createTemp('guga-queue-');
    addTearDown(() => root.delete(recursive: true));
    final disk = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 99),
    );
    final a = queue.enqueue('甲')!;
    final b = queue.enqueue('乙')!;
    final c = queue.enqueue('丙')!;
    final claimed = queue.claim(immediate: b)!;
    final checkpoint = ChatCheckpoint(session);
    session.record('user', '甲')['queueId'] = a.id;
    session.record('assistant', '回执')['queueId'] = b.id;
    await disk.save(checkpoint.committedCopy());
    Future<ChatQueue> reopen() async =>
        (await disk.list(session.term)).single.queueFor(incognito: false);
    expect((await reopen()).items, hasLength(3));
    await disk.save(session);
    final recovered = await reopen();
    expect(recovered.items.map((e) => e.id), [b.id, c.id]);
    final unknown = recovered.items.first;
    expect(unknown.state, QueueState.uncertain);
    expect(recovered.returnUnsent(claimed), isFalse);
    recovered.resume();
    expect(recovered.claim(), isNull);
    expect(recovered.claim(immediate: unknown), isNull);
    expect(recovered.withdraw(unknown), isTrue);
    recovered.resume();
    expect(recovered.claim()!.id, c.id);
  });

  test('损坏记录、重复编号及错会话不会串进队列', () {
    queue.enqueue('一');
    queue.enqueue('二');
    final data = queue.archive()!;
    final rows = data['items'] as List;
    ChatQueue read(Object? raw) => ChatQueue.restore(
      raw,
      sessionId: session.id,
      term: session.term,
      sentIds: {},
    );
    for (final bad in [
      null,
      {...data, 'sessionId': '其他'},
      {...data, 'term': '别的学期'},
      {
        ...data,
        'items': [
          {'text': '只有文字'},
        ],
      },
      {...data, 'items': List.filled(4, rows.first)},
    ]) {
      expect(read(bad).items, isEmpty);
    }
    expect(
      read({
        ...data,
        'items': [rows[1], rows[0], rows[0]],
      }).items.map((e) => e.text),
      ['一', '二'],
    );
  });
}
