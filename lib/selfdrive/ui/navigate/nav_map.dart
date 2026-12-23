// the map for Navigate and the mini map while driving: navd's route, the truck (comma GPS) and the
// destination on Mapbox's map. Heading up while it follows the truck (Gerry 2026-11-05); dragging
// stops following until the recentre button.
//
// Two ways to draw it:
//   vector  MapLibre (maplibre_gl) draws Mapbox's vector tiles on the device, on Android, iOS and
//           the web; the labels stay upright as the map turns (Gerry 2026-12-19)
//   raster  flutter_map turns Mapbox's raster tiles, labels and all: in tests, in a frame rendered
//           offscreen (Export, under RasterMapScope: a native map view cannot draw there), and if
//           the Mapbox style cannot be loaded

import 'dart:async' show unawaited;
import 'dart:math' show cos, max, min;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'package:opview/selfdrive/ui/shell/app_shell.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/nav/gps_smoothing.dart';
import 'package:opview/services/nav/mapbox.dart';
import 'package:opview/services/nav/mapbox_style.dart';

const navRouteColor = Color(0xFF3D8BFF);
const navPinColor = Color(0xFFFF4D4D);

/// where the map starts before any GPS fix: the middle of the US
const _fallbackCenter = LatLng(39.8, -98.6);

/// how far in the map sits while following, and in the mini map
const navFollowZoom = 16.0;
const navMiniZoom = 15.0;

/// the map's rotation for heading up: the map turns against the truck's heading
double headingUpRotation(double bearingDeg) => -bearingDeg;

/// maps below it draw Mapbox's raster tiles in Flutter instead of MapLibre's native map view: for a
/// frame rendered offscreen (Export), where a native view cannot draw
class RasterMapScope extends InheritedWidget {
  const RasterMapScope({super.key, required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<RasterMapScope>() != null;

  @override
  bool updateShouldNotify(RasterMapScope oldWidget) => false;
}

/// the box around [points] (at least one), for the route overview
ml.LatLngBounds routeBounds(List<LatLng> points) {
  var s = points.first.latitude, n = s, w = points.first.longitude, e = w;
  for (final p in points) {
    s = min(s, p.latitude);
    n = max(n, p.latitude);
    w = min(w, p.longitude);
    e = max(e, p.longitude);
  }
  return ml.LatLngBounds(southwest: ml.LatLng(s, w), northeast: ml.LatLng(n, e));
}

/// [c] as MapLibre's #rrggbb
String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

// MapLibre's sources, layers and images for the route, the truck and the pin
const _routeSource = 'riview-route', _meSource = 'riview-me', _destSource = 'riview-dest';
const _meImage = 'riview-me', _pinImage = 'riview-pin';
const _noFeatures = <String, dynamic>{'type': 'FeatureCollection', 'features': <dynamic>[]};

Map<String, dynamic> _point(double lat, double lon, [Map<String, dynamic> props = const {}]) => {
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'properties': props,
          'geometry': {
            'type': 'Point',
            'coordinates': [lon, lat],
          },
        },
      ],
    };

/// [icon] drawn into a PNG for MapLibre, [side] logical pixels square at 3 pixels each, on a
/// [disc] when given
Future<Uint8List> _iconPng(IconData icon, Color color, double side, double glyph, {Color? disc}) async {
  const scale = 3.0;
  final px = (side * scale).ceil().clamp(12, 600).toInt();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  if (disc != null) canvas.drawCircle(Offset(px / 2, px / 2), px / 2, Paint()..color = disc);
  final tp = TextPainter(
    textDirection: TextDirection.ltr,
    text: TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(fontFamily: icon.fontFamily, package: icon.fontPackage, fontSize: glyph * scale, color: color, height: 1),
    ),
  )..layout();
  tp.paint(canvas, Offset((px - tp.width) / 2, (px - tp.height) / 2));
  tp.dispose();
  final picture = rec.endRecording();
  final img = await picture.toImage(px, px);
  picture.dispose();
  try {
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    img.dispose();
  }
}

class NavMap extends StatefulWidget {
  final UIState uiState;
  final double unit;

  /// drag and zoom, with the zoom and recentre buttons
  final bool interactive;

  /// a destination picked but not yet routed by the comma (shown as the pin until navd's own)
  final (double, double)? destination;

  /// show the whole route instead of following the truck (the route preview)
  final bool overview;

  final double zoom;

  /// Mapbox's Navigation Day map instead of Navigation Night (Settings > Navigation)
  final bool light;

  /// the driver's Mapbox token for the tiles; none (or in tests) draws the map without them
  final String? mapKey;

  /// the Night/Day button above the zoom buttons (Gerry 2026-12-11): switches [light]
  final VoidCallback? onToggleStyle;

  const NavMap({
    super.key,
    required this.uiState,
    required this.unit,
    this.interactive = true,
    this.destination,
    this.overview = false,
    this.zoom = navFollowZoom,
    this.light = false,
    this.mapKey,
    this.onToggleStyle,
  });

  bool get tiles => mapKey != null;

  @override
  State<NavMap> createState() => NavMapState();
}

class NavMapState extends State<NavMap> {
  final controller = MapController();

  // one tile provider for the map's life (it holds the HTTP client); the headers must be a map
  // flutter_map can add to
  late final _tileProvider = NetworkTileProvider(headers: {...mapboxHeaders});
  bool _ready = false;
  bool following = true;
  final _gps = GpsSmoother();
  DateTime? _lastFixAt;
  (double, double, double, double)? _lastGpsFix;
  (double, double, double)? _lastGps;
  int _lastRouteLength = -1;
  bool _fitted = false;

  // the vector map (MapLibre): the style for the token and day/night it was loaded for, the
  // controller once the map exists, and whether the route, truck and pin layers are on it
  String? _styleFor;
  MapboxStyle? _style;
  bool _styleFailed = false;
  ml.MapLibreMapController? _ml;
  bool _mlReady = false;
  int _mlRouteLength = -1;
  int _styleRuns = 0;
  DateTime? _lastMove;
  (double, double, double)? _lastTarget;
  // the zoom while following, kept here: the camera's own is mid-way through any animation
  double? _mlZoom;

  UIState get st => widget.uiState;

  /// the vector map's zoom: half a level in from [NavMap.zoom]. MapLibre draws a vector map from
  /// the tiles of the whole zoom at or below the camera's, so at exactly 16 a camera wobbling a hair
  /// under 16 swaps between the z16 tiles and the z15 ones, whose road labels leave out the
  /// streets: the street names flickered, and went while the map was dragged (Gerry 2026-12-20).
  /// Off the whole number it stays on one set
  double get _vectorZoom => widget.zoom + 0.5;

  /// MapLibre draws the map, rather than flutter_map
  bool _vector(BuildContext context) => widget.tiles && !_styleFailed && !RasterMapScope.of(context);

  @override
  void initState() {
    super.initState();
    st.addListener(_changed);
    _syncGps();
  }

  @override
  void didUpdateWidget(NavMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uiState != st) {
      oldWidget.uiState.removeListener(_changed);
      st.addListener(_changed);
      _gps.reset();
      _lastFixAt = null;
      _lastGpsFix = null;
      _lastGps = null;
      _syncGps();
    }
    if (oldWidget.overview != widget.overview) {
      _fitted = false;
      following = !widget.overview;
      _lastTarget = null;  // back to the truck even when it has not moved
      WidgetsBinding.instance.addPostFrameCallback((_) => _place());
    }
    if (oldWidget.destination != widget.destination) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncLayers());
    }
  }

  @override
  void dispose() {
    st.removeListener(_changed);
    controller.dispose();
    super.dispose();
  }

  /// Feed new raw fixes (arriving at ~1 Hz) into the dead-reckoning smoother.
  void _syncGps() {
    if (!st.gpsFix) {
      _gps.reset();
      _lastFixAt = null;
      _lastGpsFix = null;
      return;
    }
    final fixAt = st.gpsFixAt ?? st.clock();
    final fix = (st.gpsLat, st.gpsLon, st.gpsSpeed, st.gpsBearing);
    if (_lastGpsFix != fix || _lastFixAt != fixAt) {
      _gps.addFix(lat: st.gpsLat, lon: st.gpsLon, speed: st.gpsSpeed, bearing: st.gpsBearing, at: fixAt);
      _lastGpsFix = fix;
      _lastFixAt = fixAt;
    }
  }

  /// The smoothed position and heading at the current UIState clock.
  (double, double, double)? _displayGps() {
    if (!st.gpsFix || !_gps.hasFix) return null;
    final now = st.clock();
    final p = _gps.positionAt(now);
    if (!p.$1.isFinite || !p.$2.isFinite) return null;
    return (p.$1, p.$2, _gps.bearingAt(now));
  }

  LatLng? get _me {
    final g = _displayGps();
    return g == null ? null : LatLng(g.$1, g.$2);
  }

  double get _bearingNow => _displayGps()?.$3 ?? st.gpsBearing;

  // UIState changes 20 times a second; while following, the smoothed GPS advances between fixes
  void _changed() {
    _syncGps();
    final gps = _displayGps();
    final routeChanged = st.navRoute.length != _lastRouteLength;
    if (gps == _lastGps && !routeChanged) return;
    _lastGps = gps;
    if (routeChanged) {
      _lastRouteLength = st.navRoute.length;
      _fitted = false;
    }
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncLayers();
      _place();
    });
  }

  /// move the camera: onto the truck while following, or around the route in the overview
  void _place() {
    if (_ml != null) {
      _placeVector();
      return;
    }
    if (!_ready || !mounted) return;
    try {
      if (widget.overview) {
        if (_fitted) return;
        final pts = [
          for (final (lat, lon) in st.navRoute) LatLng(lat, lon),
          if (_me != null) _me!,
          if (_dest != null) _dest!,
        ];
        if (pts.length >= 2) {
          controller.fitCamera(CameraFit.coordinates(coordinates: pts, padding: EdgeInsets.all(60 * widget.unit), maxZoom: 17));
          controller.rotate(0);
          _fitted = true;
        } else if (pts.length == 1) {
          controller.move(pts.first, widget.zoom);
        }
        return;
      }
      final me = _me;
      if (following && me != null) {
        controller.moveAndRotate(me, controller.camera.zoom < 3 ? widget.zoom : controller.camera.zoom, headingUpRotation(_bearingNow));
      }
    } catch (_) {
      // the map is not laid out yet
    }
  }

  LatLng? get _dest {
    final d = widget.destination ?? st.navDestination;
    return d == null ? null : LatLng(d.$1, d.$2);
  }

  void recentre() {
    final z = _ml?.cameraPosition?.zoom;
    if (!following && z != null && z >= 3) _mlZoom = z;  // keep the zoom the driver pinched to
    setState(() => following = true);
    _lastMove = null;  // straight there, not eased from far away
    _lastTarget = null;
    _place();
  }

  void zoomBy(double d) {
    final m = _ml;
    if (m != null) {
      if (!_mlReady) return;
      final from = following ? (_mlZoom ?? _vectorZoom) : (m.cameraPosition?.zoom ?? _mlZoom ?? _vectorZoom);
      final z = (from + d).clamp(3.0, 19.0).toDouble();
      _mlZoom = z;
      unawaited(_quietly(m.animateCamera(ml.CameraUpdate.zoomTo(z), duration: const Duration(milliseconds: 250))));
      return;
    }
    if (!_ready) return;
    final cam = controller.camera;
    controller.move(cam.center, (cam.zoom + d).clamp(3.0, 19.0));
  }

  // --- the vector map (MapLibre) ---

  /// fetch the Mapbox style for this token and day/night, once
  void _loadStyle() {
    final token = widget.mapKey!;
    final key = '${widget.light ? 'day' : 'night'} $token';
    if (_styleFor == key) return;
    _styleFor = key;
    _style = null;  // the new map waits for its own style
    _ml = null;  // the old map goes with its style
    _mlReady = false;
    loadMapboxStyle(token, light: widget.light).then((style) {
      if (!mounted || _styleFor != key) return;
      setState(() => _style = style);
    }, onError: (Object e) {
      if (!mounted || _styleFor != key) return;
      debugPrint('NavMap: no Mapbox style ($e): the raster map instead');
      setState(() => _styleFailed = true);
    });
  }

  Future<void> _styleLoaded() async {
    final m = _ml;
    if (m == null || !mounted) return;
    final u = widget.unit;
    _mlReady = false;
    // a newer style load (another style, another map) takes over from this one
    final run = ++_styleRuns;
    bool stale() => !mounted || run != _styleRuns || !identical(_ml, m);
    // what an earlier, unfinished run left on this style
    for (final l in ['riview-me', 'riview-dest', 'riview-route', 'riview-route-casing']) {
      try {
        await m.removeLayer(l);
      } catch (_) {
        // not there: a fresh style
      }
    }
    for (final src in [_meSource, _destSource, _routeSource]) {
      try {
        await m.removeSource(src);
      } catch (_) {
        // not there: a fresh style
      }
    }
    if (stale()) return;
    try {
      // the truck turns with the map (pointing along the heading, so up while heading up); the pin
      // stays upright
      await m.addImage(_meImage, await _iconPng(Icons.navigation, Colors.white, 64 * u, 36 * u, disc: const Color(0x553D8BFF)), false, 3);
      await m.addImage(_pinImage, await _iconPng(Icons.location_on, navPinColor, 56 * u, 56 * u), false, 3);
      await m.addGeoJsonSource(_routeSource, _noFeatures);
      await m.addGeoJsonSource(_destSource, _noFeatures);
      await m.addGeoJsonSource(_meSource, _noFeatures);
      // the route under the street names, as in Mapbox's own navigation
      final below = _style?.firstSymbolLayer;
      await m.addLineLayer(
        _routeSource,
        'riview-route-casing',
        ml.LineLayerProperties(lineColor: _hex(const Color(0xFF0B3C8C)), lineWidth: 15 * u, lineJoin: 'round', lineCap: 'round'),
        belowLayerId: below,
        enableInteraction: false,
      );
      await m.addLineLayer(
        _routeSource,
        'riview-route',
        ml.LineLayerProperties(lineColor: _hex(navRouteColor), lineWidth: 9 * u, lineJoin: 'round', lineCap: 'round'),
        belowLayerId: below,
        enableInteraction: false,
      );
      await m.addSymbolLayer(
        _destSource,
        'riview-dest',
        const ml.SymbolLayerProperties(
          iconImage: _pinImage,
          iconAnchor: 'bottom',
          iconRotationAlignment: 'viewport',
          iconAllowOverlap: true,
          iconIgnorePlacement: true,
        ),
        enableInteraction: false,
      );
      await m.addSymbolLayer(
        _meSource,
        'riview-me',
        const ml.SymbolLayerProperties(
          iconImage: _meImage,
          iconRotate: ['get', 'bearing'],
          iconRotationAlignment: 'map',
          iconAllowOverlap: true,
          iconIgnorePlacement: true,
        ),
        enableInteraction: false,
      );
    } catch (e) {
      if (!stale()) debugPrint('NavMap: MapLibre layers: $e');
      return;
    }
    if (stale()) return;
    _mlReady = true;
    _mlRouteLength = -1;
    _lastMove = null;
    _lastTarget = null;
    _syncLayers();
    _place();
  }

  /// the route, the truck and the pin onto the vector map
  void _syncLayers() {
    final m = _ml;
    if (m == null || !_mlReady || !mounted) return;
    final me = _me;
    final dest = _dest;
    unawaited(_quietly(m.setGeoJsonSource(_meSource, me == null ? _noFeatures : _point(me.latitude, me.longitude, {'bearing': _bearingNow}))));
    unawaited(_quietly(m.setGeoJsonSource(_destSource, dest == null ? _noFeatures : _point(dest.latitude, dest.longitude))));
    if (st.navRoute.length != _mlRouteLength) {
      _mlRouteLength = st.navRoute.length;
      unawaited(_quietly(m.setGeoJsonSource(
        _routeSource,
        st.navRoute.length < 2
            ? _noFeatures
            : {
                'type': 'FeatureCollection',
                'features': [
                  {
                    'type': 'Feature',
                    'properties': <String, dynamic>{},
                    'geometry': {
                      'type': 'LineString',
                      'coordinates': [for (final (lat, lon) in st.navRoute) [lon, lat]],
                    },
                  },
                ],
              },
      )));
    }
  }

  /// a map call whose failure (the map closing under it) needs no more than a note
  Future<void> _quietly(Future<void> f) async {
    try {
      await f;
    } catch (e) {
      debugPrint('NavMap: $e');
    }
  }

  void _placeVector() {
    final m = _ml;
    if (m == null || !_mlReady || !mounted) return;
    if (widget.overview) {
      if (_fitted) return;
      final pts = [
        for (final (lat, lon) in st.navRoute) LatLng(lat, lon),
        if (_me != null) _me!,
        if (_dest != null) _dest!,
      ];
      if (pts.isEmpty) return;
      final b = routeBounds(pts);
      final p = 60 * widget.unit;
      final spread = b.northeast.latitude - b.southwest.latitude + b.northeast.longitude - b.southwest.longitude;
      _fitted = true;
      unawaited(_quietly(() async {
        // north up first: a box is fitted at the map's current bearing
        await m.moveCamera(ml.CameraUpdate.bearingTo(0));
        if (spread < 0.0005) {
          await m.animateCamera(ml.CameraUpdate.newLatLngZoom(ml.LatLng(pts.first.latitude, pts.first.longitude), _vectorZoom));
        } else {
          await m.animateCamera(ml.CameraUpdate.newLatLngBounds(b, left: p, top: p, right: p, bottom: p));
        }
      }()));
      return;
    }
    final me = _me;
    if (!following || me == null) return;
    final bearing = _bearingNow;
    // standing still or creeping: leave the camera be, so MapLibre can settle its labels
    final target = (me.latitude, me.longitude, bearing);
    final prev = _lastTarget;
    var dx = 0.0, dy = 0.0, turn = 0.0;
    if (prev != null) {
      dy = (target.$1 - prev.$1) * 111320;
      dx = (target.$2 - prev.$2) * 111320 * cos(target.$1 * 3.141592653589793 / 180);
      turn = ((target.$3 - prev.$3 + 540) % 360 - 180).abs();
      if (dx * dx + dy * dy < 0.01 && turn < 0.2) return;  // under 10 cm and 0.2°
    }
    _lastTarget = target;
    // The smoother advances every UIState tick (~20 Hz). Move directly for those small steps;
    // only ease a large jump (first fix, reconnect, recentre).
    final now = DateTime.now();
    final last = _lastMove;
    _lastMove = now;
    final jumped = prev == null || dx * dx + dy * dy > 25 * 25 || turn > 45 ||
        (last != null && now.difference(last).inMilliseconds > 1200);
    final camera = ml.CameraUpdate.newCameraPosition(ml.CameraPosition(
      target: ml.LatLng(me.latitude, me.longitude),
      zoom: _mlZoom ?? _vectorZoom,
      bearing: bearing,
    ));
    unawaited(_quietly(jumped
        ? m.animateCamera(camera, duration: const Duration(milliseconds: 300)).then((_) {})
        : m.moveCamera(camera).then((_) {})));
  }

  Widget _vectorMap(LatLng? me) {
    _loadStyle();
    final style = _style;
    if (style == null) return const SizedBox.expand();  // the background shows until the style is here
    final interactive = widget.interactive;
    return IgnorePointer(
      // the mini map: taps go to the drive view under it
      ignoring: !interactive,
      child: ml.MapLibreMap(
        // a new map for a new style (day/night, another token): it then sets itself up again
        key: ValueKey(_styleFor),
        styleString: style.json,
        initialCameraPosition: ml.CameraPosition(
          target: ml.LatLng((me ?? _fallbackCenter).latitude, (me ?? _fallbackCenter).longitude),
          zoom: me == null ? 3 : _vectorZoom,
          bearing: me == null || widget.overview ? 0 : _bearingNow,
        ),
        onMapCreated: (c) {
          _ml = c;
          _mlReady = false;
        },
        onStyleLoadedCallback: _styleLoaded,
        onCameraMoveStarted: (reason) {
          // the driver moved the map: stop following until Recentre
          if (reason == ml.CameraMoveReason.gesture && following && mounted) setState(() => following = false);
        },
        trackCameraPosition: true,
        // the truck moves ten times a second: without the fade, labels show at once rather than
        // fading in again after every move
        symbolPlacementTransitionsEnabled: false,
        minMaxZoomPreference: const ml.MinMaxZoomPreference(3, 19),
        compassEnabled: false,
        rotateGesturesEnabled: false,
        tiltGesturesEnabled: false,
        scrollGesturesEnabled: interactive,
        zoomGesturesEnabled: interactive,
        doubleClickZoomEnabled: interactive,
        dragEnabled: interactive,
        // credited by our own line, as before
        attributionEnabled: false,
        logoEnabled: false,
        foregroundLoadColor: const Color(0xFF1B1D20),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.unit;
    final me = _me;
    final dest = _dest;
    final route = [for (final (lat, lon) in st.navRoute) LatLng(lat, lon)];
    // a short map (a phone held upright, while searching): only Recentre, as in Apple Maps;
    // pinching zooms
    return LayoutBuilder(
        builder: (context, c) {
      final phone = isPhoneScreen(MediaQuery.sizeOf(context));
      return _stack(u, me, dest, route, short: c.maxHeight < 300, land: c.maxWidth > c.maxHeight && phone, phone: phone);
    });
  }

  Widget _stack(double u, LatLng? me, LatLng? dest, List<LatLng> route, {required bool short, required bool land, required bool phone}) {
    // the mockup's size scaled by `unit` on a head unit, fixed iOS points on a phone
    double s(double mockup, double onPhone) => phone ? onPhone : mockup * u;
    final vector = _vector(context);
    if (!vector && _ml != null) {
      // back to the raster map (the style failed): the MapLibre map is gone
      _ml = null;
      _mlReady = false;
    }
    return Stack(fit: StackFit.expand, children: [
      ColoredBox(
        color: const Color(0xFF1B1D20),
        child: vector ? _vectorMap(me) : FlutterMap(
          mapController: controller,
          options: MapOptions(
            initialCenter: me ?? _fallbackCenter,
            initialZoom: me == null ? 3 : widget.zoom,
            initialRotation: me == null || widget.overview ? 0 : headingUpRotation(_bearingNow),
            backgroundColor: const Color(0xFF1B1D20),
            interactionOptions: InteractionOptions(flags: widget.interactive ? InteractiveFlag.all & ~InteractiveFlag.rotate : InteractiveFlag.none),
            onMapReady: () {
              _ready = true;
              _place();
            },
            onPositionChanged: (camera, hasGesture) {
              // the driver moved the map: stop following until Recentre
              if (hasGesture && following) setState(() => following = false);
            },
          ),
          children: [
            if (widget.tiles)
              TileLayer(
                urlTemplate: mapTileUrl(widget.mapKey!, light: widget.light),
                userAgentPackageName: 'RiView',
                tileProvider: _tileProvider,
                maxZoom: 19,
              ),
            if (route.length >= 2)
              PolylineLayer(polylines: [
                Polyline(points: route, strokeWidth: 9 * u, color: navRouteColor, borderStrokeWidth: 3 * u, borderColor: const Color(0xFF0B3C8C)),
              ]),
            MarkerLayer(markers: [
              if (dest != null)
                Marker(
                  point: dest,
                  width: 44 * u,
                  height: 56 * u,
                  alignment: Alignment.topCenter,
                  rotate: true,  // the pin stays upright as the map turns
                  child: Icon(Icons.location_on, key: const ValueKey('navPin'), color: navPinColor, size: 56 * u),
                ),
              if (me != null)
                Marker(
                  point: me,
                  width: 64 * u,
                  height: 64 * u,
                  child: Transform.rotate(
                    // turns with the map; pointing along the heading it ends up pointing up while heading up
                    angle: _bearingNow * pi / 180,
                    child: Container(
                      key: const ValueKey('navMe'),
                      decoration: const BoxDecoration(color: Color(0x553D8BFF), shape: BoxShape.circle),
                      child: Icon(Icons.navigation, color: Colors.white, size: 36 * u),
                    ),
                  ),
                ),
            ]),
          ],
        ),
      ),
      // Mapbox and OpenStreetMap must be credited on the map
      Positioned(
        right: 8 * u,
        bottom: 6 * u,
        child: Text(mapAttribution, style: TextStyle(color: const Color(0xB3FFFFFF), fontSize: (widget.interactive ? 14 : 10) * u)),
      ),
      if (!widget.tiles)
        Center(
          child: Padding(
            // clear of the buttons down the right
            padding: EdgeInsets.symmetric(horizontal: max(72 * u, 44) + 32),
            child: Text(
              'No map: add a Mapbox token in Settings › Navigation',
              key: const ValueKey('navNoKey'),
              textAlign: TextAlign.center,
              style: TextStyle(color: const Color(0x99FFFFFF), fontSize: s(20, 15)),
            ),
          ),
        ),
      if (me == null)
        Positioned(
          top: s(12, 12),
          right: s(12, 12),
          child: Container(
            key: const ValueKey('navNoGps'),
            padding: EdgeInsets.symmetric(horizontal: s(14, 12), vertical: s(8, 6)),
            decoration: BoxDecoration(color: const Color(0xCC16171A), borderRadius: BorderRadius.circular(s(10, 8))),
            child: Text('Waiting for the comma\'s GPS', style: TextStyle(color: Colors.white70, fontSize: s(18, 13))),
          ),
        ),
      if (widget.interactive)
        Positioned(
          right: land ? 16 : (short ? 12 : 20 * u),
          bottom: land ? 16 : (short ? 28 : 40 * u),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // Night/Day: on the night map a sun and Day, on the day map a moon and Night; a wider
            // gap so it is not hit while zooming
            if (widget.onToggleStyle != null && !short) ...[
              _button(widget.light ? Icons.dark_mode : Icons.light_mode, widget.onToggleStyle!, 'navMapStyle', phone,
                  label: widget.light ? 'Night' : 'Day'),
              SizedBox(height: s(18, 12)),
            ],
            if (!short) ...[
              _button(Icons.add, () => zoomBy(1), 'navZoomIn', phone),
              SizedBox(height: s(12, 8)),
              _button(Icons.remove, () => zoomBy(-1), 'navZoomOut', phone),
              SizedBox(height: s(12, 8)),
            ],
            _button(following ? Icons.navigation : Icons.my_location, recentre, 'navRecentre', phone),
          ]),
        ),
    ]);
  }

  Widget _button(IconData icon, VoidCallback onTap, String key, bool phone, {String? label}) {
    final u = widget.unit;
    // a phone: Apple Maps' 48 pt; never under the 44 pt a finger needs
    final side = phone ? 48.0 : max(72 * u, 44.0);
    final iconSize = phone ? 24.0 : max(38 * u, 24.0);
    // light buttons on the day map, dark on the night one
    final fg = widget.light ? const Color(0xFF1B1D20) : Colors.white;
    return Material(
      color: widget.light ? const Color(0xF2F4F5F7) : const Color(0xE616171A),
      borderRadius: BorderRadius.circular(16 * u),
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16 * u),
        child: SizedBox(
          width: side,
          height: side,
          child: label == null
              ? Icon(icon, color: fg, size: iconSize)
              : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon, color: fg, size: iconSize * 0.75),
                  Text(label, style: TextStyle(color: fg, fontSize: phone ? 11 : max(14 * u, 10), fontWeight: FontWeight.w600, height: 1.1)),
                ]),
        ),
      ),
    );
  }
}
