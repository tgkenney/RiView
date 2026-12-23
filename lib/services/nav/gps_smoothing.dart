import 'dart:math' as math;

const _metersPerDegree = 111319.49079327358;

/// Smooths 1 Hz GPS fixes into a continuous position and heading.
///
/// Between fixes the last fix is dead-reckoned with its speed and bearing. When a new
/// fix arrives, the difference from the prediction is eased out over [correctionTau]
/// instead of snapping, and gaps or large jumps reset the correction so a reconnect
/// never slides the marker across the map.
class GpsSmoother {
  static const correctionTau = 0.35; // s to absorb a fix's prediction error
  static const bearingTau = 0.25; // s to absorb a heading correction
  static const maxExtrapolation = 2.0; // s; hold the marker during a GPS outage
  static const _snapSeconds = 2.5;
  static const _snapMetres = 25.0;

  double? _lat, _lon;
  DateTime? _at;
  double _speed = 0.0;
  double _bearing = 0.0;
  double _resLat = 0.0, _resLon = 0.0;
  double _bearingResidual = 0.0;
  bool _hasBearing = false;

  bool get hasFix => _lat != null && _at != null;

  double get speed => _speed;

  void reset() {
    _lat = _lon = null;
    _at = null;
    _speed = 0.0;
    _bearing = 0.0;
    _resLat = _resLon = 0.0;
    _bearingResidual = 0.0;
    _hasBearing = false;
  }

  /// Add the latest fix, received at [at]. [bearing] may be the held heading from
  /// UIState (it already keeps the last heading while nearly stopped).
  void addFix({
    required double lat,
    required double lon,
    required double speed,
    required double? bearing,
    required DateTime at,
  }) {
    var resLat = 0.0, resLon = 0.0, resBearing = 0.0;
    final oldLat = _lat, oldLon = _lon, oldAt = _at;
    if (oldLat != null && oldLon != null && oldAt != null) {
      final gap = at.difference(oldAt).inMicroseconds / 1e6;
      final current = positionAt(at);
      final moved = _distanceMetres(current.$1, current.$2, lat, lon);
      if (gap >= 0 && gap <= _snapSeconds && moved <= _snapMetres) {
        resLat = current.$1 - lat;
        resLon = current.$2 - lon;
        if (_hasBearing && bearing != null) {
          resBearing = _wrapDegrees(bearingAt(at) - bearing);
        }
      }
    }

    _lat = lat;
    _lon = lon;
    _at = at;
    _speed = speed.isFinite && speed > 0.0 ? speed : 0.0;
    _resLat = resLat;
    _resLon = resLon;
    if (bearing != null && bearing.isFinite) {
      _bearing = _wrapDegrees360(bearing);
      _hasBearing = true;
      _bearingResidual = resBearing;
    } else {
      _bearingResidual = 0.0;
    }
  }

  /// The smoothed (latitude, longitude) at [now]; (NaN, NaN) before the first fix.
  (double, double) positionAt(DateTime now) {
    final lat = _lat, lon = _lon, at = _at;
    if (lat == null || lon == null || at == null) return (double.nan, double.nan);
    final age = _ageSeconds(now, at);
    final predicted = _advance(lat, lon, _speed, _bearing, math.min(age, maxExtrapolation));
    final decay = math.exp(-age / correctionTau);
    return (predicted.$1 + _resLat * decay, predicted.$2 + _resLon * decay);
  }

  /// The smoothed heading at [now], degrees clockwise from north in [0, 360).
  double bearingAt(DateTime now) {
    if (!_hasBearing) return 0.0;
    final at = _at;
    if (at == null) return _wrapDegrees360(_bearing);
    final age = _ageSeconds(now, at);
    return _wrapDegrees360(_bearing + _bearingResidual * math.exp(-age / bearingTau));
  }

  static double _ageSeconds(DateTime now, DateTime at) {
    final age = now.difference(at).inMicroseconds / 1e6;
    return age.isFinite && age > 0.0 ? age : 0.0;
  }

  static double _wrapDegrees(double degrees) => ((degrees + 540.0) % 360.0) - 180.0;

  static double _wrapDegrees360(double degrees) => ((degrees % 360.0) + 360.0) % 360.0;

  static (double, double) _advance(double lat, double lon, double speed, double bearingDeg, double seconds) {
    final d = speed * seconds;
    if (d <= 0.0 || seconds <= 0.0) return (lat, lon);
    final bearing = bearingDeg * math.pi / 180.0;
    final dLat = d * math.cos(bearing) / _metersPerDegree;
    final lonScale = math.max(math.cos(lat * math.pi / 180.0).abs(), 1e-6);
    final dLon = d * math.sin(bearing) / (_metersPerDegree * lonScale);
    return (lat + dLat, lon + dLon);
  }

  static double _distanceMetres(double lat1, double lon1, double lat2, double lon2) {
    final dLat = (lat2 - lat1) * _metersPerDegree;
    final dLon = (lon2 - lon1) * _metersPerDegree * math.cos((lat1 + lat2) * 0.5 * math.pi / 180.0);
    return math.sqrt(dLat * dLat + dLon * dLon);
  }
}
