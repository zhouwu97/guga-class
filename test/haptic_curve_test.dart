import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/haptic_curve.dart';

void main() {
  for (final tune in [chargeTuneStrong, chargeTuneSoft]) {
    test('蓄力震动参数「${tune.label}」合法', () {
      // iOS 一条参数曲线最多 16 个点。
      expect(tune.ramp.length, inInclusiveRange(1, 16));
      var last = -1;
      for (final (ms, i, s) in tune.ramp) {
        expect(ms, greaterThan(last), reason: '关键帧时间要递增');
        expect(ms, lessThan(chargeMs), reason: '蓄力曲线要在走满之前');
        expect(i, inInclusiveRange(0, 1));
        expect(s, inInclusiveRange(0, 1));
        last = ms;
      }
      final peak = tune.ramp.map((k) => k.$2).reduce((a, b) => a > b ? a : b);
      expect(peak, lessThan(tune.hit.$1), reason: '蓄力峰值要给重击留落差');

      final map = tune.toMap();
      expect((map['ramp']! as List).length, tune.ramp.length * 3);
      expect(map['end'], (chargeMs + chargeGuardMs).toDouble());
      for (final value in map.values) {
        if (value is List) expect(value, everyElement(isA<double>()));
      }
    });
  }
}
