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

      // 安卓节奏轻点：时间递增、越来越密，力度不减，都在保护时间结束前。
      final beats = tune.beats;
      expect(beats.length, inInclusiveRange(12, 40));
      expect(beats.first.$1, greaterThan(tune.ramp.first.$1));
      expect(beats.last.$1, lessThanOrEqualTo(chargeMs + chargeGuardMs));
      for (var k = 1; k < beats.length; k++) {
        expect(beats[k].$1, greaterThan(beats[k - 1].$1));
        expect(beats[k].$2, greaterThanOrEqualTo(beats[k - 1].$2));
        expect(beats[k].$2, inInclusiveRange(0, 1));
        if (k > 1) {
          expect(
            beats[k].$1 - beats[k - 1].$1,
            lessThanOrEqualTo(beats[k - 1].$1 - beats[k - 2].$1),
            reason: '间隔只收紧不放宽',
          );
        }
      }
      final first = beats[1].$1 - beats[0].$1;
      final tail = beats.last.$1 - beats[beats.length - 2].$1;
      expect(first, greaterThanOrEqualTo(120));
      expect(tail, lessThanOrEqualTo(40));
      expect(beats.last.$2, lessThan(tune.hit.$1), reason: '轻点要给重击留落差');

      final map = tune.toMap();
      expect(map['style'], 'rhythm');
      expect(tune.toMap(rhythm: false)['style'], 'smooth');
      expect((map['beats']! as List).length, beats.length * 3);
      expect((map['ramp']! as List).length, tune.ramp.length * 3);
      expect(map['end'], (chargeMs + chargeGuardMs).toDouble());
      for (final value in map.values) {
        if (value is List) expect(value, everyElement(isA<double>()));
      }
    });
  }
}
