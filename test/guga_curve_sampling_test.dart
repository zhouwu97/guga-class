import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';

typedef _Wave = double Function(double);

List<List<double>> _continuous(dynamic curve) =>
    ((curve['paths'] as List).single as List)
        .map((p) => (p as List).cast<double>())
        .toList();

int _crossings(List<List<double>> points) {
  var count = 0, previous = 0.0;
  for (final p in points) {
    if (p[1].abs() < 1e-8) continue;
    if (previous * p[1] < 0) count++;
    previous = p[1];
  }
  return count;
}

double _maxError(List<List<double>> points, _Wave fn) {
  var error = 0.0;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    for (final t in const [0.0, .25, .5, .75, 1.0]) {
      final x = a[0] + (b[0] - a[0]) * t;
      final y = a[1] + (b[1] - a[1]) * t;
      error = math.max(error, (y - fn(x)).abs());
    }
  }
  return error;
}

void main() {
  test('滑动时三条连续曲线共用原有求值预算，保留波峰和过零点', () {
    const source = '''{@state k=0.4}
<slider min={0} max={1.5} step={0.1} bind:value={k}/>
<plot x={[0,1]} y={[-2.5,2.5]} curves={[
  t=>(1+k*Math.sin(4*Math.PI*t))*Math.sin(91*Math.PI*t),
  t=>1+k*Math.sin(4*Math.PI*t), t=>-1-k*Math.sin(4*Math.PI*t)
]}/>''';
    expect(inspectGuga(source).error, isNull);
    final first = GugaParser().parse(source).evaluate();
    for (final k in [0.0, .4, .8, 1.3]) {
      final result = first.nodes.first.events['onChange']!(k);
      final curves = result.nodes.last.props['curves'] as List;
      expect(curves, hasLength(3));
      double upper(double x) => 1 + k * math.sin(4 * math.pi * x);
      final expected = <_Wave>[
        (x) => upper(x) * math.sin(91 * math.pi * x),
        upper,
        (x) => -upper(x),
      ];
      for (final (i, fn) in expected.indexed) {
        final points = _continuous(curves[i]);
        expect(points.first[0], 0);
        expect(points.last[0], 1);
        expect(_maxError(points, fn) / 5, lessThan(.01));
        if (i == 0 && k < 1) expect(_crossings(points), 90);
      }
    }
  });

  test('周期函数与等距采样网格同相时也能分辨完整波形', () {
    for (final cycles in [32.0, 64.0, 65.25, 96.0, 128.0]) {
      for (final cosine in [false, true]) {
        final name = cosine ? 'cos' : 'sin';
        final fn = cosine ? math.cos : math.sin;
        final source =
            '<plot x={[0,1]} y={[-1.2,1.2]} curves={[t=>Math.$name(2*Math.PI*$cycles*t)]}/>';
        final result = GugaParser().parse(source).evaluate();
        final points = _continuous(
          (result.nodes.single.props['curves'] as List).single,
        );
        expect(
          _crossings(points),
          cosine ? (2 * cycles).floor() : (2 * cycles).ceil() - 1,
        );
        expect(
          _maxError(points, (x) => fn(2 * math.pi * cycles * x)),
          lessThan(.02),
        );
      }
    }
  });

  test('平滑窄峰保留，斜坡上的小跳变也不跨越连线', () {
    const source = '''<plot x={[0,1]} y={[0,2]} curves={[
      t=>1/(1+100000*(t-0.371)*(t-0.371)),
      t=>t+(t<0.5109?0:0.03)
    ]}/>''';
    final result = GugaParser().parse(source).evaluate();
    final curves = result.nodes.single.props['curves'] as List;
    final peak = _continuous(curves.first);
    expect(
      _maxError(peak, (x) => 1 / (1 + 100000 * math.pow(x - .371, 2))),
      lessThan(.02),
    );
    final parts = curves.last['paths'] as List;
    expect(parts, hasLength(2));
    expect(parts.first.last[0], lessThan(.5109));
    expect(parts.last.first[0], greaterThanOrEqualTo(.5109));
  });

  test('常数和直线不增加采样点，超预算的函数仍拒绝求值', () {
    const flat = '<plot x={[0,1]} y={[0,1]} curves={[t=>0.2,t=>t]}/>';
    final result = GugaParser().parse(flat).evaluate();
    for (final curve in result.nodes.single.props['curves'] as List) {
      expect(_continuous(curve), hasLength(129));
    }
    const expensive =
        '<plot x={[0,1]} y={[0,1]} curves={[t=>Array.from({length:500},()=>t).length]}/>';
    expect(inspectGuga(expensive).summary, contains('步数'));
  });
}
