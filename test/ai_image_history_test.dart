import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';

import 'fake_photo_library.dart';

const _image = (
  id: '751c0682-3c1a-4614-ad1b-e8db3ad46ab2',
  width: 1,
  height: 1,
);

void main() {
  late Directory root;
  setUp(
    () async => root = await Directory.systemTemp.createTemp('guga-history-'),
  );
  tearDown(() => root.delete(recursive: true));

  ChatStorage open({int key = 8}) =>
      ChatStorage(root: root, keyProvider: () async => List.filled(32, key));

  ChatTurn sendPhoto(ChatSession target) {
    final turn = ChatTurn(
      target: target,
      budget: AgentBudget(),
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () => fail('unexpected timeout'),
    );
    addTearDown(turn.stop);
    TurnInput.prepare(
      session: target,
      input: '',
      profiles: AiProfiles([]),
      files: [
        (
          name: 'a.png',
          image: tinyPng,
          mime: 'png',
          content: null,
          view: _image,
        ),
      ],
      disabled: {},
      notice: fail,
    )!.recordQuestion(reviewOrigin: null);
    return turn;
  }

  test('带图中断：只沿用已发送给同域的原图，助手原件仍不可引用', () {
    const origin = 'https://api.example.com';
    final session = ChatSession('term')..provider = origin;
    final turn = sendPhoto(session);
    expect(carriedImages(turn.interruptedCopy()!, origin), isEmpty);
    turn.markSent();
    final copy = ChatSession.read(
      turn.interruptedCopy(reason: '已停止')!.toJson(),
    );
    expect(carriedImages(copy, origin), [_image]);
    expect(carriedImages(copy, 'https://other.example.com'), isEmpty);
    expect(carriedImages(copy, null), isEmpty);
    expect(copy.inHistory(1), isFalse);
    expect(copy.canRecallPair(0), isFalse);
    copy.messages.first['fromCard'] = true;
    expect(carriedImages(copy, origin), isEmpty);
    copy.messages.first.remove('fromCard');
    copy.reset();
    expect(carriedImages(copy, origin), isEmpty);
  });

  test('首轮只发图片，后台中断后重开仍能读回加密的会话和原图', () async {
    final store = open();
    final session = ChatSession('term');
    final turn = sendPhoto(session);
    final imageWrite = store.saveImage(_image.id, tinyPng);
    session.record('assistant', '尚未确认的回复');
    await store.save(turn.interruptedCopy()!);
    await imageWrite;
    final raw = await File('${root.path}/${session.id}.json').readAsString();
    expect(raw, contains('"enc":"aes-256-gcm"'));
    expect(raw, isNot(contains(_image.id)));
    final reopened = open();
    final restored = (await reopened.list('term')).single;
    expect(restored.title, '图片');
    expect(restored.messages, hasLength(2));
    expect(restored.messages.every((m) => m['failed'] == true), isTrue);
    expect(restored.messages.last['error'], contains('重新发送'));
    expect(restored.context, isEmpty);
    expect(messageImages(restored.messages.first), [_image]);
    expect(await reopened.readImage(_image.id), tinyPng);
  });

  test('后台回复完成后覆盖中断快照，重开保留原有问答与图片且不重复', () async {
    final store = open();
    final session = ChatSession('term')
      ..record('user', '上一轮')
      ..record('assistant', '上一轮回答');
    await store.save(session);
    final turn = sendPhoto(session);
    await store.saveImage(_image.id, tinyPng);
    final backup = store.save(turn.interruptedCopy()!);
    session.record('assistant', '图片已收到');
    expect(turn.finish(success: true), isTrue);
    await Future.wait([backup, store.save(session)]);
    final restored = (await open().list(null)).single;
    expect(restored.messages, session.messages);
    expect(restored.context.map((m) => m['content']), [
      '上一轮',
      '上一轮回答',
      startsWith('[图片：仅随该轮发送'),
      '图片已收到',
    ]);
    expect(messageImages(restored.messages[2]), [_image]);
  });

  test('有会话暂时无法解密时清理不得误删其中的历史图片', () async {
    final store = open();
    final session = ChatSession('term');
    final turn = sendPhoto(session);
    await store.saveImage(_image.id, tinyPng);
    await store.save(turn.interruptedCopy()!);
    await File(
      '${root.path}/media/${_image.id}.img',
    ).setLastModified(DateTime.now().subtract(const Duration(hours: 2)));

    final other = open(key: 9);
    final another = ChatSession('other')..record('user', '可正常读取');
    await other.save(another);
    expect((await other.list(null)).single.id, another.id);
    expect(await other.pruneImages(), 0);
    expect(await open().readImage(_image.id), tinyPng);
  });

  test('删除原对话仍能从编辑分支读图，最后一个引用删除后才清理', () async {
    final store = open();
    final session = ChatSession('term');
    final turn = sendPhoto(session);
    session.record('assistant', '已收到');
    expect(turn.finish(success: true), isTrue);
    await store.saveImage(_image.id, tinyPng);
    await store.save(session);
    final branch = session.forkBefore(2)..record('user', '继续分析');
    await store.save(branch);
    await File(
      '${root.path}/media/${_image.id}.img',
    ).setLastModified(DateTime.now().subtract(const Duration(hours: 2)));
    await store.save(session, delete: true);
    final reopened = open();
    expect(await reopened.pruneImages(), 0);
    final restored = (await reopened.list(null)).single;
    expect(restored.id, branch.id);
    final ref = messageImages(restored.messages.first).single;
    expect(await reopened.readImage(ref.id), tinyPng);
    await reopened.save(restored, delete: true);
    expect(await reopened.pruneImages(), 1);
    expect(await reopened.readImage(ref.id), isNull);
  });

  test('原地编辑沿用会话编号，保存后替换原对话而不是新建', () async {
    final store = open();
    final session = ChatSession('term')
      ..record('user', '导入考试')
      ..record('assistant', '答非所问')
      ..pinned = true;
    await store.save(session);
    final edited = session.forkBefore(0, inPlace: true)
      ..record('user', '导入考试。')
      ..record('assistant', '已识别 4 门考试');
    expect(edited.id, session.id);
    expect(edited.title, session.title);
    await store.save(edited);
    final restored = (await open().list(null)).single;
    expect(restored.id, session.id);
    expect(restored.pinned, isTrue);
    expect(restored.messages.map((m) => m['content']), ['导入考试。', '已识别 4 门考试']);
    expect(session.forkBefore(0).id, isNot(session.id));
  });

  test('只带图片的消息编辑或重发时保留用户原话', () {
    final photo = {
      'role': 'user',
      'content': '导入考试。',
      'hasAttachments': true,
      'hasImages': true,
      'hasFiles': false,
    };
    final edit = MessageEdit.fromMessage(ChatSession('term'), photo);
    expect(edit.attached, isFalse);
    // 旧记录没有 hasFiles：正文没有附件行即视为纯图片。
    expect(mergedAttachments({...photo}..remove('hasFiles')), isFalse);
    expect(
      mergedAttachments(
        {...photo, 'content': '看看\n[课表.pdf]第一周'}..remove('hasFiles'),
      ),
      isTrue,
    );
    expect(mergedAttachments({...photo, 'hasFiles': true}), isTrue);
  });

  test('追问沿用上一轮原图：仅同一服务商、最近一条带图，本条不重复记图', () {
    const origin = 'https://api.example.com';
    final session = ChatSession('term')..provider = origin;
    final turn = sendPhoto(session);
    session.record('assistant', '收到两张图');
    expect(turn.finish(success: true), isTrue);
    expect(carriedImages(session, origin), [_image]);
    expect(carriedImages(session, 'https://other.example.com'), isEmpty);

    final carried = (
      name: 'IMG_1.jpg',
      image: tinyPng,
      mime: 'png',
      content: null,
      view: _image,
    );
    final follow = TurnInput.prepare(
      session: session,
      input: '导入啊',
      profiles: AiProfiles([]),
      files: const [],
      disabled: {},
      notice: fail,
      carried: [carried],
    )!;
    expect(follow.contextual, isTrue);
    final content = follow.content as List;
    expect(content.first['text'], contains('导入啊'));
    expect(content.first['text'], contains('再次附上'));
    expect(content.where((p) => p['type'] == 'image_url'), hasLength(1));
    follow.recordQuestion(reviewOrigin: null);
    final row = session.messages.last;
    expect(row['hasImages'], isNull);
    expect(row['carriedImages'], 1);
    expect(row['excludeFromReview'], isTrue);
    expect(mergedAttachments(row), isFalse);
    session.record('assistant', '已导入');
    // 只看最近一条用户消息：它没带图，就不再往前找。
    expect(carriedImages(session, origin), isEmpty);

    // 编辑不沿用上一轮的图。
    final edited = TurnInput.prepare(
      session: session,
      input: '',
      profiles: AiProfiles([]),
      files: const [],
      disabled: {},
      notice: fail,
      edit: MessageEdit.fromMessage(session.forkBefore(2), {'content': '再试'}),
      carried: [carried],
    )!;
    expect(edited.content, isA<String>());
  });
}
