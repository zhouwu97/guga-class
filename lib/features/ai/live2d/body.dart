import 'dart:math' as math;
import 'dart:typed_data';

import 'motion.dart';

double _smooth(double lo, double hi, double v) {
  final t = ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

// 每根骨只允许旋转、平移和等比缩放。
class _Bone {
  double c = 1, s = 0, dx = 0, dy = 0;
  double x(double x, double y) => c * x - s * y + dx;
  double y(double x, double y) => s * x + c * y + dy;

  void place(double x, double y, double u, double v, double cos, double sin) {
    c = cos;
    s = sin;
    dx = u - c * x + s * y;
    dy = v - s * x - c * y;
  }

  void align(
    double x,
    double y,
    double u,
    double v,
    double ax,
    double ay,
    double bx,
    double by,
  ) {
    final d = ax * ax + ay * ay;
    place(x, y, u, v, (ax * bx + ay * by) / d, (ax * by - ay * bx) / d);
  }
}

class _Arm {
  _Arm(this.side);
  final double side;
  final upper = _Bone(), fore = _Bone();
  late final sx = 517 - side * 187, ex = 517 - side * 262, wx = 517 - side * 92;
  static const sy = 850.0, ey = 1130.0, wy = 1330.0;
  late final upper2 = (sx - ex) * (sx - ex) + (sy - ey) * (sy - ey),
      fore2 = (wx - ex) * (wx - ex) + (wy - ey) * (wy - ey);

  void solve(_Bone chest, _Bone hip) {
    final x = chest.x(sx, sy),
        y = chest.y(sx, sy),
        u = hip.x(wx, wy),
        v = hip.y(wx, wy),
        dx = u - x,
        dy = v - y,
        d = dx * dx + dy * dy;
    // 两个定长圆的外侧交点。手腕固定，肘始终朝外。
    final scale2 = hip.c * hip.c,
        a = upper2 * scale2,
        b = fore2 * scale2,
        t = .5 + (a - b) / (2 * d),
        h = side * math.sqrt(math.max(0, a / d - t * t)),
        elbowX = x + t * dx - h * dy,
        elbowY = y + t * dy + h * dx;
    upper.align(sx, sy, x, y, ex - sx, ey - sy, elbowX - x, elbowY - y);
    fore.align(wx, wy, u, v, ex - wx, ey - wy, elbowX - u, elbowY - v);
  }
}

class _Skin {
  _Skin(this.bone, Float32List rest, {this.hip, this.arm})
    : points = Float32List(rest.length) {
    if (hip == null) return;
    final a = arm;
    if (a == null) {
      weights = Float32List(rest.length ~/ 2);
      for (var i = 0; i < rest.length; i += 2) {
        weights[i ~/ 2] = _smooth(1005, 1215, rest[i + 1]);
      }
      return;
    }
    // 原生 ArmL 会把手带离裙面，叠手的三片袖子统一从静姿解算。
    sleeve = Float32List.fromList(rest);
    weights = Float32List(rest.length * 2);
    for (var i = 0; i < rest.length; i += 2) {
      final x = rest[i],
          y = rest[i + 1],
          shoulder = _smooth(700, 1020, y),
          elbow = _smooth(930, 1300, y),
          wrist = _smooth(-220, 50, y - _Arm.wy + 1.2 * a.side * (x - a.wx));
      final k = i * 2;
      weights[k] = (1 - shoulder) * (1 - elbow) * (1 - wrist);
      weights[k + 1] = shoulder * (1 - elbow) * (1 - wrist);
      weights[k + 2] = elbow * (1 - wrist);
      weights[k + 3] = wrist;
    }
  }

  final _Bone bone;
  final _Bone? hip;
  final _Arm? arm;
  final Float32List points;
  late final Float32List sleeve, weights;

  void apply(Float32List p) {
    final b = bone, h = hip, a = arm, q = points;
    if (h == null) {
      for (var i = 0; i < q.length; i += 2) {
        final x = p[i], y = p[i + 1];
        q[i] = b.x(x, y);
        q[i + 1] = b.y(x, y);
      }
    } else if (a == null) {
      final w = weights;
      for (var i = 0; i < q.length; i += 2) {
        final x = p[i], y = p[i + 1], t = w[i ~/ 2];
        q[i] = (1 - t) * b.x(x, y) + t * h.x(x, y);
        q[i + 1] = (1 - t) * b.y(x, y) + t * h.y(x, y);
      }
    } else {
      final w = weights, r = sleeve, u = a.upper, f = a.fore;
      for (var i = 0; i < q.length; i += 2) {
        final x = r[i], y = r[i + 1], k = i * 2;
        q[i] =
            w[k] * b.x(x, y) +
            w[k + 1] * u.x(x, y) +
            w[k + 2] * f.x(x, y) +
            w[k + 3] * h.x(x, y);
        q[i + 1] =
            w[k] * b.y(x, y) +
            w[k + 1] * u.y(x, y) +
            w[k + 2] * f.y(x, y) +
            w[k + 3] * h.y(x, y);
      }
    }
  }
}

/// 转头时各层跟着头骨走多少：朝向的一侧、背向的一侧、上下。
/// 绑定里发箍移 46、耳朵只移 11、后发几乎不动，耳根会和头脱开。
/// 发箍两端收回来一点，耳朵、蝴蝶结和后发顶部跟上去。
class _Follow {
  _Follow((double, double, double) k, Float32List rest, String id)
    : even = Float32List(rest.length ~/ 2),
      side = Float32List(rest.length ~/ 2),
      down = Float32List(rest.length ~/ 2),
      points = Float32List(rest.length) {
    final (near, far, v) = k;
    for (var i = 0; i < even.length; i++) {
      final s = ((rest[2 * i] - 525) / 215).clamp(-1.0, 1.0),
          w = switch (id) {
            'ArtMeshHeadwear' || 'ArtMeshHeadwear2' => s * s,
            'ArtMeshBackHair' => 1 - _smooth(430, 680, rest[2 * i + 1]),
            _ => 1.0,
          };
      even[i] = w * (near + far) / 2;
      side[i] = w * s * (near - far) / 2;
      down[i] = w * v;
    }
  }

  static const parts = {
    'ArtMeshHeadwear': (-.65, -.25, 0.0),
    'ArtMeshHeadwear2': (-.65, -.25, 0.0),
    'ArtMeshLayerL2': (.2, .5, .4),
    'ArtMeshLayerR2': (.2, .5, .4),
    'ArtMeshLayerL': (.15, .4, .2),
    'ArtMeshLayerR': (.15, .4, .2),
    'ArtMeshBackHair': (.95, .6, .8),
  };
  final Float32List even, side, down, points;
}

/// 猫耳整只绕耳根转。绑定是拽着耳尖拉长的，所以不交给它。
/// 往外压时转轴靠上，下缘收进头发里；竖起时转轴靠下。
class _Ear {
  _Ear(this.side, Float32List p)
    : rest = Float32List.fromList(p),
      points = Float32List(p.length),
      _far = Float32List(p.length ~/ 2) {
    final (tx, ty) = side > 0 ? (808.0, 199.0) : (231.0, 179.0);
    final x = (_lo.$1 + _hi.$1) / 2,
        y = (_lo.$2 + _hi.$2) / 2,
        d = math.sqrt((tx - x) * (tx - x) + (ty - y) * (ty - y));
    _ax = (tx - x) / d;
    _ay = (ty - y) / d;
    for (var i = 0; i < _far.length; i++) {
      _far[i] = (((rest[2 * i] - x) * _ax + (rest[2 * i + 1] - y) * _ay) / d)
          .clamp(0.0, 1.0);
    }
  }

  /// 画面右边那只是 1，左边那只是 -1。
  final double side;
  final Float32List rest, points, _far;
  late final _lo = side > 0 ? (718.0, 376.0) : (318.0, 356.0),
      _hi = side > 0 ? (660.0, 296.0) : (372.0, 276.0);
  late final double _ax, _ay;
  double up = 0, flick = 0;

  void pose() {
    // 已经压低时抖得轻一点，免得耳朵外侧挤成一团。
    final down = math.max(0.0, -up),
        f = flick * (1 - .4 * down),
        turn = .3 * up - .13 * up * up,
        t = _smooth(-.5, .5, f - up),
        px = _lo.$1 + (_hi.$1 - _lo.$1) * t,
        py = _lo.$2 + (_hi.$2 - _lo.$2) * t,
        long = 1 - .1 * down,
        wide = 1 + .03 * down;
    for (var i = 0; i < points.length; i += 2) {
      // 耳尖比耳根多转一点，抖耳时更明显。
      final k = _far[i ~/ 2],
          a = -side * (turn * (.94 + .1 * k) - .26 * f * (.75 + .35 * k)),
          c = math.cos(a),
          s = math.sin(a),
          x = rest[i] - px,
          y = rest[i + 1] - py,
          u = (x * _ax + y * _ay) * long,
          v = (y * _ax - x * _ay) * wide,
          m = u * _ax - v * _ay,
          n = u * _ay + v * _ax;
      points[i] = px + c * m - s * n;
      points[i + 1] = py + s * m + c * n;
    }
  }
}

class Body {
  Body(Map<String, int> params, List<String> ids, this._raw) {
    for (final (i, name) in controls.indexed) {
      final k = params[name];
      if (k != null) _index[k] = i;
    }
    for (final (i, id) in ids.indexed) {
      final p = _raw(i);
      _skins.add(switch (id) {
        'ArtMeshTail' => _Skin(_hip, p),
        'ArtMeshTopwear3' || 'ArtMeshTopwear2' => _Skin(_chest, p, hip: _hip),
        'ArtMeshTopwear' => _Skin(_bow, p),
        'ArtMeshHandwearR3' ||
        'ArtMeshHandwearR4' => _Skin(_chest, p, hip: _hip, arm: _right),
        'ArtMeshHandwearL' => _Skin(_chest, p, hip: _hip, arm: _left),
        'ArtMeshNeck' ||
        'ArtMeshHandwearR' ||
        'ArtMeshHandwearR2' => _Skin(_chest, p),
        'ArtMeshBackHair' => _Skin(_back, p),
        _ => _Skin(_head, p),
      });
      _skins.last.points.setAll(0, p);
    }
    final l = ids.indexOf('ArtMeshLayerL2'),
        r = ids.indexOf('ArtMeshLayerR2'),
        band = ids.indexOf('ArtMeshHeadwear2');
    if (l < 0 || r < 0 || band < 0) return;
    for (final (i, name) in ears.indexed) {
      final k = params[name];
      if (k != null) _earIndex[k] = i;
    }
    _ears = {l: _Ear(1, _raw(l)), r: _Ear(-1, _raw(r))};
    _band = band;
    _bandRest = _middle(_raw(band));
    for (final (i, id) in ids.indexed) {
      final k = _Follow.parts[id];
      if (k != null) _follow[i] = _Follow(k, _raw(i), id);
    }
  }

  static const controls = [
    'ParamBodyAngleX',
    'ParamBodyAngleY',
    'ParamBodyAngleZ',
    'ParamBodyLean',
    'ParamBreath',
  ];

  /// 猫耳也不交给绑定，见 [_Ear]。
  static const ears = [
    'ParamCatEarL',
    'ParamCatEarR',
    'ParamEarFlickL',
    'ParamEarFlickR',
  ];
  final _index = <int, int>{}, _earIndex = <int, int>{};
  Map<int, _Ear> _ears = const {};
  final _follow = <int, _Follow>{};
  final _skull = _Bone();
  int _band = -1;
  (double, double) _bandRest = (0, 0);
  double _u = 0, _v = 0, _wide = 0;
  final _target = Float64List(controls.length),
      _pose = Float64List(controls.length);
  final Float32List Function(int) _raw;
  final _skins = <_Skin>[];
  final _hip = _Bone(),
      _chest = _Bone(),
      _head = _Bone(),
      _bow = _Bone(),
      _back = _Bone();
  final _left = _Arm(-1), _right = _Arm(1);
  bool _first = true;
  double _tilt = 0, _reach = 0;

  Float32List points(int i) => _skins[i].points;

  bool set(int index, double value) {
    final e = _earIndex[index];
    if (e != null) {
      final ear = _ears.values.elementAt(e & 1);
      if (e < 2) {
        ear.up = value.clamp(-1.0, 1.0);
      } else {
        ear.flick = value.clamp(0.0, 1.0);
      }
      return true;
    }
    final i = _index[index];
    if (i == null) return false;
    _target[i] = i == 4 ? value.clamp(0.0, 1.0) : value.clamp(-10.0, 10.0);
    return true;
  }

  static (double, double) _middle(Float32List p) {
    var x = 0.0, y = 0.0;
    for (var i = 0; i < p.length; i += 2) {
      x += p[i];
      y += p[i + 1];
    }
    return (2 * x / p.length, 2 * y / p.length);
  }

  /// 两只耳朵在绑定里只剩刚性移动，拿它们当头骨的坐标系，再量发箍比它多走了多少。
  void _settle() {
    final [l, r] = _ears.keys.toList();
    final a = _ears[r]!.rest,
        b = _ears[l]!.rest,
        p = _raw(r),
        q = _raw(l),
        k = _skull;
    k.align(
      a[0],
      a[1],
      p[0],
      p[1],
      b[0] - a[0],
      b[1] - a[1],
      q[0] - p[0],
      q[1] - p[1],
    );
    final (mx, my) = _middle(_raw(_band));
    final d = k.c * k.c + k.s * k.s, x = mx - k.dx, y = my - k.dy;
    _u = (k.c * x + k.s * y) / d - _bandRest.$1;
    _v = (k.c * y - k.s * x) / d - _bandRest.$2;
    _wide = math.sqrt(_u * _u + 16) - 4;
  }

  Float32List _shape(int i) {
    final f = _follow[i], p = _raw(i);
    if (f == null) return p;
    final ear = _ears[i]?..pose(), k = _skull, q = f.points;
    for (var j = 0; j < q.length; j += 2) {
      final n = j ~/ 2,
          dx = _u * f.even[n] + _wide * f.side[n],
          dy = _v * f.down[n];
      if (ear == null) {
        q[j] = p[j] + k.c * dx - k.s * dy;
        q[j + 1] = p[j + 1] + k.s * dx + k.c * dy;
      } else {
        final x = ear.points[j] + dx, y = ear.points[j + 1] + dy;
        q[j] = k.x(x, y);
        q[j + 1] = k.y(x, y);
      }
    }
    return q;
  }

  void update(double dt) {
    // 胯先到，胸、头逐级跟进。首帧和直接摆姿势时不用追赶上一帧。
    final snap = _first || dt <= 0,
        k = snap ? 1.0 : 1 - math.exp(-dt / .045),
        lag = snap ? 1.0 : 1 - math.exp(-dt / .065);
    _first = false;
    for (var i = 0; i < _pose.length; i++) {
      _pose[i] += (_target[i] - _pose[i]) * k;
    }
    final x = _pose[0],
        y = _pose[1],
        z = _pose[2],
        lean = _pose[3],
        breath = _pose[4];
    _tilt += (z - _tilt) * lag;
    _reach += (lean - _reach) * lag;
    final shift = Motion.hipShift(_target[0], _target[2]),
        scale = 1 + .0007 * lean;
    _hip.place(525, 1180, 525 + shift, 1180, scale, 0);

    // 腰带是转轴，接近活动极限时逐渐减速，避免俯身与侧弯叠加扯开腰线。
    final bend = .14 * z,
        angle = .0075 * z / math.sqrt(1 + bend * bend),
        pitch = .4 * lean - .36 * y,
        c = math.cos(angle),
        s = math.sin(angle),
        size = scale * (1 + .009 * breath + .0004 * lean),
        cx = _hip.x(525, 1110) + .6 * x + 180 * s * scale,
        cy =
            _hip.y(525, 1110) -
            180 * c * scale -
            2.5 * breath +
            pitch / math.sqrt(1 + pitch * pitch / 16);
    _chest.place(525, 930, cx, cy, size * c, size * s);
    _bow.place(525, 930, cx + .32 * x, cy, size * c, size * s);
    _right.solve(_chest, _hip);
    _left.solve(_chest, _hip);

    // 额外偏转绕颈根，避免头滞后时拉开领口。
    final hx = _chest.x(530, 700),
        hy = _chest.y(530, 700) + 1.9 * breath + .7 * _reach,
        headSize = scale * (1 + .0019 * _reach),
        hc = headSize * math.cos(Motion.headRoll * _tilt),
        hs = headSize * math.sin(Motion.headRoll * _tilt);
    _head.place(530, 700, hx, hy, hc, hs);
    _back.place(530, 700, hx - .32 * x, hy, hc, hs);
    if (_ears.isNotEmpty) _settle();
    for (var i = 0; i < _skins.length; i++) {
      _skins[i].apply(_shape(i));
    }
  }
}
