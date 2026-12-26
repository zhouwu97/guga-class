import 'package:uuid/uuid.dart';

enum QueueState { pending, sending, uncertain }

typedef QueueOwner = ({String sessionId, String term, String version});

/// 传给界面的只读快照。按钮回调应带回整条快照，不能按屏幕行号操作。
class QueuedMessage {
  const QueuedMessage._(
    this.owner,
    this.id,
    this.order,
    this.text,
    this.revision,
    this.state,
    this.skill,
  );

  final QueueOwner owner;
  final String id, text;
  final String? skill;
  final int order, revision;
  final QueueState state;

  QueuedMessage _update({String? text, QueueState? state, QueueOwner? owner}) =>
      QueuedMessage._(
        owner ?? this.owner,
        id,
        order,
        text ?? this.text,
        revision + 1,
        state ?? this.state,
        skill,
      );

  Map<String, dynamic> _record() => {
    'id': id,
    'text': text,
    'order': order,
    'revision': revision,
    'state': state.name,
    if (skill != null) 'skill': skill,
  };
}

/// 只管理待发文字。调用方负责在每次变动后保存会话，发送前另做授权检查。
class ChatQueue {
  ChatQueue({
    required String sessionId,
    required String term,
    required this.incognito,
  }) : owner = (sessionId: sessionId, term: term, version: const Uuid().v4());

  ChatQueue._(this.owner, this.incognito);
  static const capacity = 3;
  final QueueOwner owner;
  final bool incognito;
  final _items = <QueuedMessage>[];
  final _known = <String>{};
  int _order = 0;
  bool _paused = false;
  bool get paused => _paused;
  bool get full => _items.length >= capacity;
  List<QueuedMessage> get items => List.unmodifiable(_items);

  static bool _validId(Object? value) =>
      value is String && value.trim().isNotEmpty && value.length <= 128;
  static bool _allowed(
    String text,
    bool Function(String)? containsCredential,
  ) => text.trim().isNotEmpty && containsCredential?.call(text) != true;

  /// 重复的手势可传同一个 id。按编号去重，允许用户再次输入同一句话。
  QueuedMessage? enqueue(
    String text, {
    String? id,
    String? skill,
    bool Function(String)? containsCredential,
  }) {
    if (full || !_allowed(text, containsCredential)) return null;
    final key = id ?? const Uuid().v4();
    if (!_validId(key) || !_known.add(key)) return null;
    final item = QueuedMessage._(
      owner,
      key,
      ++_order,
      text,
      0,
      QueueState.pending,
      skill,
    );
    _items.add(item);
    return item;
  }

  int _index(QueuedMessage item) => item.owner == owner
      ? _items.indexWhere(
          (e) =>
              e.id == item.id &&
              e.revision == item.revision &&
              e.state == item.state,
        )
      : -1;

  QueuedMessage? edit(
    QueuedMessage item,
    String text, {
    bool Function(String)? containsCredential,
  }) {
    final index = _index(item);
    if (index < 0 ||
        item.state != QueueState.pending ||
        !_allowed(text, containsCredential)) {
      return null;
    }
    return _items[index] = item._update(text: text);
  }

  bool withdraw(QueuedMessage item) {
    final index = _index(item);
    if (index < 0 || item.state == QueueState.sending) return false;
    _items.removeAt(index);
    if (_items.isEmpty) _paused = false;
    return true;
  }

  void pause() {
    _paused = _items.isNotEmpty;
  }

  void resume() {
    if (_items.any((item) => item.state == QueueState.uncertain)) return;
    _paused = false;
  }

  /// 取走和标为发送中在同一同步操作中完成。立即发送只改变本次选择。
  QueuedMessage? claim({
    QueuedMessage? immediate,
    String? editingId,
    bool waitingForCard = false,
  }) {
    if (_paused ||
        _items.isEmpty ||
        _items.any((e) => e.state != QueueState.pending) ||
        immediate == null && waitingForCard) {
      return null;
    }
    final index = immediate == null ? 0 : _index(immediate);
    if (index < 0 || _items[index].id == editingId) return null;
    return _items[index] = _items[index]._update(state: QueueState.sending);
  }

  /// 只在确认已发时绑定真实用户消息。与队列变更一起落盘。
  bool sent(QueuedMessage claim, Map<String, dynamic> user) {
    final index = _index(claim);
    if (index < 0 ||
        claim.state != QueueState.sending ||
        user['role'] != 'user' ||
        user.containsKey('queueId') && user['queueId'] != claim.id) {
      return false;
    }
    user['queueId'] = claim.id;
    _items.removeAt(index);
    if (_items.isEmpty) _paused = false;
    return true;
  }

  bool returnUnsent(QueuedMessage claim) => _failed(claim, QueueState.pending);
  bool markUncertain(QueuedMessage claim) =>
      _failed(claim, QueueState.uncertain);

  bool _failed(QueuedMessage claim, QueueState state) {
    final index = _index(claim);
    if (index < 0 || claim.state != QueueState.sending) return false;
    _items[index] = claim._update(state: state);
    pause();
    return true;
  }

  /// 提交点需要保留待发项，不因临时消息或内存复制而执行恢复对账。
  ChatQueue snapshot() => ChatQueue._(owner, incognito)
    .._items.addAll(_items)
    .._known.addAll(_known)
    .._order = _order
    .._paused = _paused;

  /// 原地改历史仍属同一对话，但旧按钮及正在发送的回调不再有效。
  ChatQueue newVersion() {
    final copy =
        ChatQueue(
            sessionId: owner.sessionId,
            term: owner.term,
            incognito: incognito,
          )
          .._known.addAll(_known)
          .._order = _order;
    for (final item in _items) {
      copy._items.add(
        item._update(
          owner: copy.owner,
          state: item.state == QueueState.sending
              ? QueueState.uncertain
              : item.state,
        ),
      );
    }
    copy.pause();
    return copy;
  }

  /// 仅供会话的加密存档。无痕和空队列不产生字段。
  Map<String, dynamic>? archive() => incognito || _items.isEmpty
      ? null
      : {
          'sessionId': owner.sessionId,
          'term': owner.term,
          'version': owner.version,
          'items': [for (final e in _items) e._record()],
        };

  /// 只在解密后调用。重开一律暂停，发送不明的项必须由用户先核对。
  static ChatQueue restore(
    Object? raw, {
    required String sessionId,
    required String term,
    required Set<String> sentIds,
  }) {
    ChatQueue empty() =>
        ChatQueue(sessionId: sessionId, term: term, incognito: false);
    if (raw is! Map ||
        raw['sessionId'] != sessionId ||
        raw['term'] != term ||
        !_validId(raw['version'])) {
      return empty();
    }
    final rows = raw['items'];
    if (rows is! List || rows.length > capacity) return empty();
    final owner = (
      sessionId: sessionId,
      term: term,
      version: raw['version'] as String,
    );
    final queue = ChatQueue._(owner, false).._known.addAll(sentIds);
    final orders = <int>{};
    for (final row in rows) {
      if (row is! Map) continue;
      final id = row['id'],
          text = row['text'],
          order = row['order'],
          revision = row['revision'];
      final state = QueueState.values
          .where((s) => s.name == row['state'])
          .firstOrNull;
      if (!_validId(id) ||
          text is! String ||
          text.trim().isEmpty ||
          order is! int ||
          order < 1 ||
          order > 0x1fffffffffffff ||
          revision is! int ||
          revision < 0 ||
          revision > 0x1fffffffffffff ||
          state == null ||
          !queue._known.add(id as String) ||
          !orders.add(order)) {
        continue;
      }
      if (order > queue._order) queue._order = order;
      final item = QueuedMessage._(
        owner,
        id,
        order,
        text,
        revision,
        state,
        row['skill'] == null
            ? null
            : _validId(row['skill'])
            ? row['skill'] as String
            : '',
      );
      queue._items.add(
        state == QueueState.sending
            ? item._update(state: QueueState.uncertain)
            : item,
      );
    }
    queue._items.sort((a, b) => a.order.compareTo(b.order));
    queue.pause();
    return queue;
  }
}
