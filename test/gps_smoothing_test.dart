import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/nav/gps_smoothing.dart';

const _m = 111319.49079327358; // metres per degree latitude

void main() {
  group('GpsSmoother', () {
    test('dead-reckons position and heading between fixes', () {
      final g = GpsSmoother();
      final t0 = DateTime(2026, 1, 1, 12);
      g.addFix(lat: 0.0, lon: 0.0, speed: 20.0, bearing: 90.0, at: t0);
      final (lat, lon) = g.positionAt(t0.add(const Duration(milliseconds: 500)));
      expect(lat, closeTo(0.0, 1e-9));
      expect(lon, closeTo(10.0 / _m, 1e-7)); // east at 20 m/s for 0.5 s
      expect(g.bearingAt(t0.add(const Duration(milliseconds: 500))), closeTo(90.0, 1e-6));
    });

    test('a new fix eases out its correction instead of jumping', () {
      final g = GpsSmoother();
      final t0 = DateTime(2026, 1, 1, 12);
      g.addFix(lat: 0.0, lon: 0.0, speed: 10.0, bearing: 0.0, at: t0);
      final t1 = t0.add(const Duration(seconds: 1));
      final before = g.positionAt(t1);
      expect(before.$1, closeTo(10.0 / _m, 1e-7));

      // The next fix is 11 m north: the displayed position continues from 10 m, then catches up.
      g.addFix(lat: 11.0 / _m, lon: 0.0, speed: 0.0, bearing: 0.0, at: t1);
      expect(g.positionAt(t1).$1, closeTo(before.$1, 1e-9));
      final settled = g.positionAt(t1.add(const Duration(seconds: 1))).$1 * _m;
      expect(settled, greaterThan(10.5));
      expect(settled, lessThan(11.0));
    });

    test('large gaps snap instead of sliding across the map', () {
      final g = GpsSmoother();
      final t0 = DateTime(2026, 1, 1, 12);
      g.addFix(lat: 0.0, lon: 0.0, speed: 10.0, bearing: 0.0, at: t0);
      final later = t0.add(const Duration(seconds: 5));
      g.addFix(lat: 200.0 / _m, lon: 0.0, speed: 0.0, bearing: 0.0, at: later);
      expect(g.positionAt(later).$1, closeTo(200.0 / _m, 1e-9));
    });

    test('heading correction is smoothed and wraps the short way', () {
      final g = GpsSmoother();
      final t0 = DateTime(2026, 1, 1, 12);
      g.addFix(lat: 0.0, lon: 0.0, speed: 5.0, bearing: 350.0, at: t0);
      final t1 = t0.add(const Duration(seconds: 1));
      g.addFix(lat: 0.0, lon: 0.0, speed: 5.0, bearing: 10.0, at: t1);
      expect(g.bearingAt(t1), closeTo(350.0, 1e-6)); // continuous
      final settled = g.bearingAt(t1.add(const Duration(seconds: 1)));
      expect(settled, closeTo(10.0, 0.5)); // not 350 -> 10 the long way
    });

    test('outage extrapolation is capped and reset clears the fix', () {
      final g = GpsSmoother();
      final t0 = DateTime(2026, 1, 1, 12);
      g.addFix(lat: 0.0, lon: 0.0, speed: 30.0, bearing: 0.0, at: t0);
      final far = g.positionAt(t0.add(const Duration(seconds: 10)));
      expect(far.$1 * _m, closeTo(30.0 * GpsSmoother.maxExtrapolation, 1e-5));
      g.reset();
      expect(g.hasFix, isFalse);
      expect(g.positionAt(t0).$1.isNaN, isTrue);
    });
  });
}
