part of 'assistant.dart';

extension _ChatScroll on _AssistantState {
  void _jumpTo(double target) {
    if (!mounted || !scroll.hasClients) return;
    final clamped = target.clamp(
      scroll.position.minScrollExtent,
      scroll.position.maxScrollExtent,
    );
    if ((clamped - scroll.position.pixels).abs() <= 0.5) return;
    _autoScrolling = true;
    try {
      scroll.jumpTo(clamped);
    } finally {
      _autoScrolling = false;
    }
  }

  void _releasePointer() {
    if (!_pointerDown) return;
    _pointerDown = false;
    if (_manualScrollDir > 0 &&
        scroll.hasClients &&
        scroll.position.extentAfter <= 32) {
      _userDragging = false;
      _pausedFollow = false;
      _preferBottom = true;
    }
    if (!_pausedFollow &&
        !_userDragging &&
        _turn != null &&
        scroll.hasClients &&
        scroll.position.extentAfter > 1) {
      if (_turn!.reply.hasFigureAnchor && !_preferBottom) {
        _followFigure();
      } else {
        bottom();
      }
    }
  }

  bool _onScrollMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    _edgesSoon();
    if (livePet != null &&
        composing &&
        _petOpen.value &&
        _typingAtEnd &&
        !_pointerDown &&
        !_userDragging &&
        metrics.extentAfter > 1) {
      bottom(force: true);
    }
    if (_turn != null &&
        !_pausedFollow &&
        !_pointerDown &&
        !_userDragging &&
        metrics.extentAfter > 1) {
      if (_turn!.reply.hasFigureAnchor && !_preferBottom) {
        _followFigure();
      } else {
        bottom();
      }
    }
    return false;
  }

  bool _onScrollNotification(ScrollNotification event) {
    if (event.metrics.axis != Axis.vertical) return false;
    if (event is UserScrollNotification) {
      if (event.direction == ScrollDirection.forward) {
        _pausedFollow = true;
        _typingAtEnd = false;
        _manualScrollDir = -1;
      } else if (event.direction == ScrollDirection.reverse) {
        _manualScrollDir = 1;
      }
    } else if (event is ScrollStartNotification) {
      if (event.dragDetails != null) _userDragging = true;
    } else if (event is ScrollUpdateNotification) {
      final delta = event.scrollDelta;
      if (!_autoScrolling && delta != null) {
        // 触底回弹和思考区自动收起都会产生负位移，只有用户回看才暂停。
        if (delta < -0.5 &&
            (event.dragDetails != null || _manualScrollDir < 0)) {
          _pausedFollow = true;
          _manualScrollDir = -1;
        } else if (delta > 0.5 &&
            (event.dragDetails != null ||
                _userDragging ||
                _manualScrollDir > 0)) {
          _manualScrollDir = 1;
          if (event.metrics.extentAfter <= 32) {
            _pausedFollow = false;
            _preferBottom = true;
          }
        }
      }
    } else if (event is OverscrollNotification) {
      if (!_autoScrolling &&
          event.overscroll > 0 &&
          event.metrics.extentAfter <= 32) {
        _manualScrollDir = 1;
        _pausedFollow = false;
        _preferBottom = true;
      }
    } else if (event is ScrollEndNotification) {
      _userDragging = false;
      if (_manualScrollDir > 0 && event.metrics.extentAfter <= 32) {
        _pausedFollow = false;
        _preferBottom = true;
      }
      _manualScrollDir = 0;
      if (!_pausedFollow &&
          !_pointerDown &&
          _turn != null &&
          event.metrics.extentAfter > 1) {
        if (_turn!.reply.hasFigureAnchor && !_preferBottom) {
          _followFigure();
        } else {
          bottom();
        }
      }
    }
    _edgesSoon();
    return false;
  }

  // 流式和终态用不同的锚点，避免交接帧挂载两个相同的 GlobalKey。
  // 只显示到第一张图的操作区，保留引入段。用户滚动后不再自动定位。
  void _followFigure() {
    if (_pausedFollow || _pointerDown || _userDragging || !scroll.hasClients) {
      return;
    }
    final start = _figureOffset ??= scroll.offset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _pausedFollow ||
          _pointerDown ||
          _userDragging ||
          !scroll.hasClients ||
          start != _figureOffset) {
        return;
      }
      final position = scroll.position;
      if (position.isScrollingNotifier.value) return;
      final key = _turn == null ? _finishedFigure : _streamFigure;
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final top = viewport.getOffsetToReveal(box, 0).offset;
      final end = viewport.getOffsetToReveal(box, 1).offset;
      final target = math.min(
        position.maxScrollExtent,
        math.min(top - 12, end + _dockOverlap + 28),
      );
      if (target > position.pixels + 1) _jumpTo(target);
    });
  }

  void bottom({bool force = false}) {
    if (!force && (_pausedFollow || _pointerDown || _userDragging)) {
      return;
    }
    if (!force &&
        _turn == null &&
        scroll.hasClients &&
        scroll.position.extentAfter > 120) {
      return;
    }
    if (force) _bottomForce = true;
    if (_bottomScheduled) return;
    _bottomScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final forced = _bottomForce;
      _bottomScheduled = false;
      _bottomForce = false;
      if (!mounted || !scroll.hasClients) return;
      if (!forced && (_pausedFollow || _pointerDown || _userDragging)) return;
      _jumpTo(scroll.position.maxScrollExtent);
      _updateEdges();
    });
  }

  /// 等布局和滚动都落定再看位置。列表停住后可能没有下一帧，要主动要一帧。
  void _edgesSoon() => WidgetsBinding.instance
    ..addPostFrameCallback((_) => _updateEdges())
    ..ensureVisualUpdate();

  /// 滚动位置变化后更新「跳到最新」和立绘小窗。
  void _updateEdges() {
    if (!mounted) return;
    final at = scroll.hasClients && scroll.position.hasContentDimensions
        ? scroll.position
        : null;
    _showLatest.value = at != null && at.extentAfter > 180;
  }

  void _toLatest() {
    _pausedFollow = false;
    _preferBottom = true;
    bottom(force: true);
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}
