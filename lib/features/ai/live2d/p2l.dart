// p2l 运行库绑定和绘制：每帧取顶点、透明度、颜色，用 Canvas.drawVertices 画。
// 运行库版本、编译方法和贴图的处理见 docs/live2d.md。
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'body.dart';
import 'motion.dart';

typedef _P = Pointer<Void>;

/// 能设参数、推进和绘制的模型，测试时可以换成不依赖原生库的替身。
abstract class LiveRig implements ParamSink {
  void update(double dt);
  void draw(ui.Canvas canvas);
  void dispose();
}

class _Mesh {
  _Mesh(this.id, this.n, this.idx, this.uv, this.masks, this.inverted);
  final String id;
  int page = 0;
  final int n;
  final Uint16List idx;
  final Float32List uv;
  final List<int> masks;
  final bool inverted;
}

class Rig implements LiveRig {
  /// 带了运行库的平台：64 位安卓和 iOS。
  static bool get supported => switch (Abi.current()) {
    Abi.androidArm64 || Abi.iosArm64 || Abi.iosX64 => true,
    _ => false,
  };

  static String get _library => Platform.isIOS
      ? 'p2l_runtime.framework/p2l_runtime'
      : 'libp2l_runtime.so';

  static const _dir = 'assets/live2d/';

  static Future<Rig> load() async {
    final bytes = await rootBundle.load('${_dir}rig.p2lrt');
    final rig = Rig(_library, bytes.buffer.asUint8List());
    try {
      final map = jsonDecode(
        await rootBundle.loadString('${_dir}tex.json', cache: false),
      );
      rig.textures(
        await Future.wait([
          for (var i = 0; i < map['pages']; i++) _image('${_dir}tex$i.webp'),
        ]),
        map['mesh'],
      );
      return rig;
    } catch (_) {
      rig.dispose();
      rethrow;
    }
  }

  static Future<ui.Image> _image(String path) async {
    final codec = await ui.instantiateImageCodec(
      (await rootBundle.load(path)).buffer.asUint8List(),
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  Rig(String library, Uint8List bytes) : _l = DynamicLibrary.open(library) {
    final b = calloc<Uint8>(bytes.length)
          ..asTypedList(bytes.length).setAll(0, bytes),
        e = calloc<Uint8>(512);
    _r = _l
        .lookupFunction<
          _P Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size),
          _P Function(Pointer<Uint8>, int, Pointer<Uint8>, int)
        >('p2l_rig_load')(b, bytes.length, e, 512);
    final message = _r == nullptr ? e.cast<Utf8>().toDartString() : '';
    calloc.free(b);
    calloc.free(e);
    if (_r == nullptr) throw StateError('模型加载失败：$message');
    _l.lookupFunction<Void Function(_P, Uint32), void Function(_P, int)>(
      'p2l_behaviors',
    )(_r, 0);
    int count(String s) =>
        _l.lookupFunction<Uint32 Function(_P), int Function(_P)>(s)(_r);
    final paramId = _l
        .lookupFunction<
          Pointer<Utf8> Function(_P, Uint32),
          Pointer<Utf8> Function(_P, int)
        >('p2l_parameter_id');
    for (var i = 0; i < count('p2l_parameter_count'); i++) {
      params[paramId(_r, i).toDartString()] = i;
    }
    final vertexCount = _l
        .lookupFunction<Uint32 Function(_P, Uint32), int Function(_P, int)>(
          'p2l_mesh_vertex_count',
        );
    final uvs = _l
        .lookupFunction<
          Pointer<Float> Function(_P, Uint32),
          Pointer<Float> Function(_P, int)
        >('p2l_mesh_uvs');
    final indices = _l
        .lookupFunction<
          Pointer<Uint32> Function(_P, Uint32, Pointer<Uint32>),
          Pointer<Uint32> Function(_P, int, Pointer<Uint32>)
        >('p2l_mesh_indices');
    final maskOf = _l
        .lookupFunction<
          Uint32 Function(_P, Uint32, Pointer<Uint32>, Uint32, Pointer<Bool>),
          int Function(_P, int, Pointer<Uint32>, int, Pointer<Bool>)
        >('p2l_mesh_masks');
    final meshId = _l
        .lookupFunction<
          Pointer<Utf8> Function(_P, Uint32),
          Pointer<Utf8> Function(_P, int)
        >('p2l_mesh_id');
    final n = calloc<Uint32>(64), f = calloc<Bool>();
    for (var i = 0; i < count('p2l_mesh_count'); i++) {
      final v = vertexCount(_r, i),
          uv = Float32List.fromList(uvs(_r, i).asTypedList(v * 2));
      for (var k = 0; k < uv.length; k++) {
        uv[k] *= 4096;
      } // 原贴图 4096 见方；裁掉的是下面的空白，坐标不变
      final ip = indices(_r, i, n),
          idx = Uint16List.fromList(ip.asTypedList(n.value)),
          k = maskOf(_r, i, n, 64, f);
      _meshes.add(
        _Mesh(
          meshId(_r, i).toDartString(),
          v,
          idx,
          uv,
          n.asTypedList(k).toList(),
          f.value,
        ),
      );
    }
    calloc.free(n);
    calloc.free(f);
    // 绑定必须早于第一次 set，不能把首帧动作烘进静姿。
    for (final id in [...Body.controls, ...Body.ears]) {
      final i = params[id];
      if (i != null) _set(_r, i, 0);
    }
    _update(_r, 0);
    _body = Body(params, [for (final m in _meshes) m.id], _raw);
    if (_neck >= 0 && _face >= 0) {
      _neckRest = Float32List.fromList(_at(_neck));
      _faceRest = Float32List.fromList(_at(_face));
      _corners = _pick(_faceRest);
      _neckWeight = Float32List(_neckRest.length ~/ 2);
      for (var i = 0; i < _neckWeight.length; i++) {
        final t = ((_collar - _neckRest[2 * i + 1]) / (_collar - _nape)).clamp(
          0.0,
          1.0,
        );
        _neckWeight[i] = t * t * (3 - 2 * t);
      }
    }
  }
  late final Body _body;
  final DynamicLibrary _l;
  late final _P _r;
  @override
  final Map<String, int> params = {};
  final List<_Mesh> _meshes = [];
  final _cmd = calloc<Int32>(256);
  final _col = calloc<Float>(6);
  final _images = <ui.Image>[];
  final _shaders = <ui.ImageShader>[];

  late final _set = _l
      .lookupFunction<
        Void Function(_P, Uint32, Float),
        void Function(_P, int, double)
      >('p2l_set_parameter', isLeaf: true);
  late final _update = _l
      .lookupFunction<Void Function(_P, Float), void Function(_P, double)>(
        'p2l_update',
        isLeaf: true,
      );
  late final _verts = _l
      .lookupFunction<
        Pointer<Float> Function(_P, Uint32),
        Pointer<Float> Function(_P, int)
      >('p2l_mesh_vertices', isLeaf: true);
  late final _opacity = _l
      .lookupFunction<Float Function(_P, Uint32), double Function(_P, int)>(
        'p2l_mesh_opacity',
        isLeaf: true,
      );
  late final _colors = _l
      .lookupFunction<
        Void Function(_P, Uint32, Pointer<Float>, Pointer<Float>),
        void Function(_P, int, Pointer<Float>, Pointer<Float>)
      >('p2l_mesh_colors', isLeaf: true);
  late final _commands = _l
      .lookupFunction<
        Uint32 Function(_P, Pointer<Int32>, Uint32),
        int Function(_P, Pointer<Int32>, int)
      >('p2l_render_commands', isLeaf: true);

  /// 小贴图各自按宽高平移了一半，配合平铺，坐标落在 -0.5～0.5。
  /// 手机引擎画三角形时贴图坐标只有半精度，一张 4096 宽的图会出锯齿台阶。
  void textures(List<ui.Image> pages, Map<String, dynamic> mesh) {
    _images.addAll(pages);
    _shaders.addAll([
      for (final p in pages)
        ui.ImageShader(
          p,
          ui.TileMode.repeated,
          ui.TileMode.repeated,
          Float64List.fromList([
            1,
            0,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            0,
            1,
          ]),
          filterQuality: ui.FilterQuality.low,
        ),
    ]);
    for (final m in _meshes) {
      final [page as int, dx as int, dy as int] = mesh[m.id] as List;
      m.page = page;
      final w = pages[page].width / 2, h = pages[page].height / 2;
      for (var i = 0; i < m.uv.length; i += 2) {
        m.uv[i] += dx - w;
        m.uv[i + 1] += dy - h;
      }
    }
  }

  @override
  void set(int index, double value) {
    if (!_body.set(index, value)) _set(_r, index, value);
  }

  @override
  void update(double dt) {
    _update(_r, dt);
    _body.update(dt);
    _bendNeck();
  }

  // ───────── 脖子 ─────────
  // 绑定里的脖子跟着身体走，头一歪就像另插了一根柱子。这里让上端跟住后脑勺，
  // 下端留在领口，再用脸的轮廓往脖子上投一道影子。

  late final int _neck = _meshes.indexWhere((m) => m.id == 'ArtMeshNeck'),
      _face = _meshes.indexWhere((m) => m.id == 'ArtMeshFace');

  /// 静止姿势下的顶点，以及脸上相距最远的三个点，用来推算头的位移和倾斜。
  late final Float32List _neckRest, _faceRest, _neckWeight;
  late final List<int> _corners;

  Float32List _raw(int i) => _verts(_r, i).asTypedList(_meshes[i].n * 2);

  static List<int> _pick(Float32List p) {
    var l = 0, r = 0, b = 0;
    for (var i = 0; i < p.length ~/ 2; i++) {
      if (p[i * 2] < p[l * 2]) l = i;
      if (p[i * 2] > p[r * 2]) r = i;
      if (p[i * 2 + 1] > p[b * 2 + 1]) b = i;
    }
    return [l, r, b];
  }

  // 让整段脖子分担弯曲，否则仰头时下颌旁会露出一个折角。
  static const _skull = (530.0, 650.0), _collar = 754.0, _nape = 640.0;

  void _bendNeck() {
    if (_neck < 0 || _face < 0) return;
    final face = _at(_face), now = _at(_neck), rest = _neckRest;
    final [a, b, c] = _corners;
    // 三点定出头的仿射变换，再看后脑勺那一点去了哪里。
    final ux = _faceRest[b * 2] - _faceRest[a * 2],
        uy = _faceRest[b * 2 + 1] - _faceRest[a * 2 + 1],
        vx = _faceRest[c * 2] - _faceRest[a * 2],
        vy = _faceRest[c * 2 + 1] - _faceRest[a * 2 + 1],
        det = ux * vy - uy * vx;
    if (det.abs() < 1) return;
    final px = _skull.$1 - _faceRest[a * 2],
        py = _skull.$2 - _faceRest[a * 2 + 1];
    final s = (px * vy - py * vx) / det, t = (ux * py - uy * px) / det;
    double head(int k) =>
        face[a * 2 + k] +
        s * (face[b * 2 + k] - face[a * 2 + k]) +
        t * (face[c * 2 + k] - face[a * 2 + k]);
    // 脖子自己已经跟着身体动了多少，用上端几个点的平均。
    var dx = 0.0, dy = 0.0, n = 0;
    for (var i = 0; i < rest.length; i += 2) {
      if (rest[i + 1] > _nape + 20) continue;
      dx += now[i] - rest[i];
      dy += now[i + 1] - rest[i + 1];
      n++;
    }
    if (n == 0) return;
    dx = head(0) - _skull.$1 - dx / n;
    dy = head(1) - _skull.$2 - dy / n;
    // 大角度回头时，下颌可以越过领口，颈根不能一起拧过去。
    dx /= math.sqrt(1 + dx * dx / (40 * 40));
    dy /= math.sqrt(1 + dy * dy / (30 * 30));
    for (var i = 0; i < rest.length; i += 2) {
      final w = _neckWeight[i ~/ 2];
      now[i] += dx * w;
      now[i + 1] += dy * w * .5;
    }
  }

  Float32List _at(int i) => _body.points(i);

  /// 手机引擎画网格时会忽略颜色滤镜，套一层图层也一样，所以用纯色按形状盖住。
  static final _shade = ui.Paint()
    ..color = const ui.Color(0x9ec98d98)
    ..blendMode = ui.BlendMode.srcIn;

  /// 影子落在下巴下面多远。
  static const _cast = 24.0;

  void _neckShadow(ui.Canvas c) {
    final box = _bounds(_neck).intersect(_bounds(_face).translate(0, _cast));
    if (box.width <= 0 || box.height <= 0) return;
    _layer(
      c,
      box,
      () {
        c
          ..save()
          ..translate(0, _cast);
        _mesh(c, _face, 1, null);
        c
          ..restore()
          ..drawRect(box, _shade);
      },
      [_neck],
      _in,
    );
  }

  /// 脸红和黑脸时的正片叠底颜色，没有变色时为空。这个模型不用滤色。
  int? _tint(int i) {
    _colors(_r, i, _col, _col + 3);
    final rgb = [
      for (var q = 0; q < 3; q++) (_col[q] * 255).round().clamp(0, 255),
    ];
    return rgb.every((v) => v == 255)
        ? null
        : 0xff000000 | rgb[0] << 16 | rgb[1] << 8 | rgb[2];
  }

  /// 变色写在顶点上，和贴图相乘。手机引擎画网格时会忽略颜色滤镜。
  void _mesh(ui.Canvas c, int i, double a, int? tint) {
    final m = _meshes[i],
        v = ui.Vertices.raw(
          ui.VertexMode.triangles,
          _at(i),
          textureCoordinates: m.uv,
          indices: m.idx,
          colors: tint == null
              ? null
              : (Int32List(m.n)..fillRange(0, m.n, tint)),
        );
    final paint = ui.Paint()
      ..shader = _shaders[m.page]
      ..color = ui.Color.fromRGBO(0, 0, 0, a);
    c.drawVertices(
      v,
      tint == null ? ui.BlendMode.srcOver : ui.BlendMode.modulate,
      paint,
    );
    v.dispose();
  }

  ui.Rect _bounds(int i) {
    final p = _at(i);
    var l = p[0], t = p[1], r = l, b = t;
    for (var k = 2; k < p.length; k += 2) {
      if (p[k] < l) l = p[k];
      if (p[k] > r) r = p[k];
      if (p[k + 1] < t) t = p[k + 1];
      if (p[k + 1] > b) b = p[k + 1];
    }
    return ui.Rect.fromLTRB(l, t, r, b).inflate(2);
  }

  static final _in = ui.Paint()..blendMode = ui.BlendMode.dstIn,
      _out = ui.Paint()..blendMode = ui.BlendMode.dstOut,
      _plain = ui.Paint();
  final _batches = <String, (Float32List, Float32List, Uint16List)>{};

  /// 连着画、不带遮罩、不调色的部件共用一张贴图，拼成一次绘制。
  void _batch(ui.Canvas c, List<int> ids, [double a = 1]) {
    if (ids.isEmpty) return;
    // 同一张贴图的才能拼；换图就分段，保持先后顺序
    final cut = ids.indexWhere(
      (i) => _meshes[i].page != _meshes[ids.first].page,
    );
    if (cut > 0) {
      _batch(c, ids.sublist(0, cut), a);
      return _batch(c, ids.sublist(cut), a);
    }
    if (ids.length == 1) return _mesh(c, ids.first, a, null);
    final (pos, uv, idx) = _batches[ids.join(',')] ??= () {
      final n = ids.fold(0, (s, i) => s + _meshes[i].n),
          uv = Float32List(n * 2),
          idx = Uint16List(ids.fold(0, (s, i) => s + _meshes[i].idx.length));
      var v = 0, k = 0;
      for (final i in ids) {
        final m = _meshes[i];
        uv.setAll(v * 2, m.uv);
        for (final q in m.idx) {
          idx[k++] = q + v;
        }
        v += m.n;
      }
      return (Float32List(n * 2), uv, idx);
    }();
    var at = 0;
    for (final i in ids) {
      final n = _meshes[i].n * 2;
      pos.setRange(at, at + n, _at(i));
      at += n;
    }
    final v = ui.Vertices.raw(
      ui.VertexMode.triangles,
      pos,
      textureCoordinates: uv,
      indices: idx,
    );
    c.drawVertices(
      v,
      ui.BlendMode.srcOver,
      ui.Paint()
        ..shader = _shaders[_meshes[ids.first].page]
        ..color = ui.Color.fromRGBO(0, 0, 0, a),
    );
    v.dispose();
  }

  void _layer(
    ui.Canvas c,
    ui.Rect box,
    void Function() body,
    List<int> masks,
    ui.Paint how, [
    double strength = 1,
  ]) {
    c.save();
    c.clipRect(box, doAntiAlias: false);
    c.saveLayer(box, _plain);
    body();
    c.saveLayer(box, how);
    _batch(c, masks, strength);
    c.restore();
    c.restore();
    c.restore();
  }

  ui.Rect _all(Iterable<int> ids) =>
      ids.map(_bounds).reduce((a, b) => a.expandToInclude(b));

  @override
  void draw(ui.Canvas canvas) {
    final c = canvas;
    if (_shaders.isEmpty) return;
    final n = _commands(_r, _cmd, 256), run = <int>[];
    // 看得见的部件；这个模型没有隔离分组，负数命令跳过
    final list = [
      for (var q = 0; q < n; q++)
        if (_cmd[q] >= 0 && _opacity(_r, _cmd[q]) > .002) _cmd[q],
    ];
    void flush() {
      _batch(c, run);
      run.clear();
    }

    void one(int i) {
      _mesh(c, i, _opacity(_r, i), _tint(i));
    }

    for (var q = 0; q < list.length; q++) {
      final i = list[q], m = _meshes[i];
      if (i == _neck && _face >= 0) {
        flush();
        one(i);
        _neckShadow(c);
        continue;
      }
      if (m.masks.isEmpty) {
        if (_opacity(_r, i) > .998 && _tint(i) == null) {
          run.add(i);
        } else {
          flush();
          one(i);
        }
        continue;
      }
      flush();
      if (m.inverted) {
        // 刘海：眼睛以外直接画；眼睛那一小块按“透过刘海”的透明度减淡，和后面那份半透明刘海合成一次
        var rest = 0.0;
        if (q + 1 < list.length) {
          final t = _meshes[list[q + 1]];
          if (!t.inverted &&
              t.idx.length == m.idx.length &&
              t.masks.join() == m.masks.join()) {
            rest = _opacity(_r, list[q + 1]);
            q++;
          }
        }
        // 内外两份在边界上重叠一点：两种裁剪的取整方式不同，严丝合缝会漏出一行像素。
        final lap = 1 / math.max(.05, c.getTransform()[0]),
            box = _all(m.masks).inflate(lap * 2);
        c.save();
        c.clipRect(
          box.deflate(lap),
          clipOp: ui.ClipOp.difference,
          doAntiAlias: false,
        );
        one(i);
        c.restore();
        _layer(c, box, () => one(i), m.masks, _out, 1 - rest);
        continue;
      }
      // 相邻的带遮罩部件：遮罩相同，或彼此不挨着，就共用一层
      final group = [i], masks = {...m.masks};
      while (q + 1 < list.length) {
        final k = list[q + 1], t = _meshes[k];
        if (t.masks.isEmpty || t.inverted) break;
        final same =
            t.masks.toSet().difference(masks).isEmpty &&
            t.masks.length == masks.length;
        if (!same &&
            (_all(masks).overlaps(_bounds(k)) ||
                _all(t.masks).overlaps(_all(group)))) {
          break;
        }
        group.add(k);
        masks.addAll(t.masks);
        q++;
      }
      final box = _all(group).intersect(_all(masks));
      if (box.width <= 0 || box.height <= 0) continue;
      _layer(c, box, () => group.forEach(one), masks.toList(), _in);
    }
    flush();
  }

  @override
  void dispose() {
    for (final s in _shaders) {
      s.dispose();
    }
    for (final i in _images) {
      i.dispose();
    }
    _l.lookupFunction<Void Function(_P), void Function(_P)>('p2l_rig_free')(_r);
    calloc.free(_cmd);
    calloc.free(_col);
  }
}
