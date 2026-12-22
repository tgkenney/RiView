// The Mapbox map style for MapLibre (Gerry 2026-12-19: labels that stay upright as the map turns).
//
// The map is drawn on the device by MapLibre (maplibre_gl) from Mapbox's vector tiles, in Mapbox's
// Navigation Night / Day styles, with the driver's own token. MapLibre does not understand Mapbox's
// mapbox:// addresses, so the style is fetched here and its addresses rewritten to the HTTPS ones
// Mapbox documents for MapLibre:
//   sources  mapbox://<tilesets>            → https://api.mapbox.com/v4/<tilesets>.json?secure&access_token=
//   sprite   mapbox://sprites/<user>/<id>   → https://api.mapbox.com/styles/v1/<user>/<id>/sprite?access_token=
//   glyphs   mapbox://fonts/<user>/{…}      → https://api.mapbox.com/fonts/v1/<user>/{…}?access_token=
// MapLibre adds @2x.json / .png to the sprite address before its query string, on Android, iOS and
// the web alike.
//
// The web's MapLibre refuses a whole style over a single property or expression it does not know,
// so whatever is Mapbox's own (fog, projection, Mapbox-only properties and expressions) is dropped.
// Android and iOS skip such things by themselves; the same cleaned style goes to all three.
//
// Billing: MapLibre fetches each vector tile itself, and Mapbox bills vector tiles per request.

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:opview/services/nav/mapbox.dart';
import 'package:opview/services/nav/maplibre_style_spec.dart';

/// a style MapLibre can load, with the layer the route goes under: the first of the labels drawn
/// over everything else, so street names stay readable on top of the blue line, as in Mapbox's own
/// navigation
class MapboxStyle {
  final String json;
  final String? firstSymbolLayer;
  const MapboxStyle(this.json, this.firstSymbolLayer);
}

/// the style's address at Mapbox, night or [light] (day)
Uri mapboxStyleUri(String token, {bool light = false}) => Uri.parse(
    'https://api.mapbox.com/styles/v1/${light ? mapboxDayStyle : mapboxNightStyle}'
    '?access_token=${Uri.encodeQueryComponent(token)}');

/// [url] with its mapbox:// address turned into Mapbox's HTTPS one; any other address as it was.
/// [kind] is 'source', 'sprite' or 'glyphs'
String mapboxHttpsUrl(String url, String token, String kind) {
  const scheme = 'mapbox://';
  if (!url.startsWith(scheme)) return url;
  final t = Uri.encodeQueryComponent(token);
  final rest = url.substring(scheme.length);
  switch (kind) {
    case 'sprite':
      // mapbox://sprites/mapbox/navigation-night-v1 (sometimes with a revision after it)
      final path = rest.startsWith('sprites/') ? rest.substring('sprites/'.length) : rest;
      return 'https://api.mapbox.com/styles/v1/$path/sprite?access_token=$t';
    case 'glyphs':
      // mapbox://fonts/mapbox/{fontstack}/{range}.pbf: the {…} stay as they are, for MapLibre
      final path = rest.startsWith('fonts/') ? rest.substring('fonts/'.length) : rest;
      return 'https://api.mapbox.com/fonts/v1/$path?access_token=$t';
    default:
      // mapbox://mapbox.mapbox-streets-v8,mapbox.mapbox-traffic-v1: a TileJSON, whose tile
      // addresses carry the token
      return 'https://api.mapbox.com/v4/$rest.json?secure&access_token=$t';
  }
}

/// the parts of a style MapLibre knows; Mapbox's fog, projection, terrain, imports and the like go
const _rootKeys = {
  'version', 'name', 'metadata', 'center', 'zoom', 'bearing', 'pitch', 'light', 'sources', 'sprite', 'glyphs',
  'transition', 'layers',
};

/// the parts of a layer MapLibre knows (Mapbox adds slot and others)
const _layerKeys = {'id', 'type', 'metadata', 'source', 'source-layer', 'minzoom', 'maxzoom', 'filter', 'layout', 'paint'};

/// expressions only Mapbox has: a property using one is dropped, a layer filtering with one is dropped
const mapboxOnlyExpressions = {
  'config', 'distance-from-center', 'measure-light', 'random', 'raster-value', 'raster-particle-speed',
  'sky-radial-progress', 'worldview', 'is-active-floor', 'hsl', 'hsla', 'to-hsla', 'at-interpolated',
};

/// whether [v] (a property value or filter) uses an expression only Mapbox has
bool usesMapboxOnlyExpression(Object? v) {
  if (v is List) {
    if (v.isNotEmpty && v.first is String && mapboxOnlyExpressions.contains(v.first)) return true;
    // a literal is data, not expressions: ["literal", ["hsl", …]] is a plain array
    if (v.isNotEmpty && v.first == 'literal') return false;
    return v.any(usesMapboxOnlyExpression);
  }
  if (v is Map) return v.values.any(usesMapboxOnlyExpression);
  return false;
}

Map<String, Object?>? _cleanProperties(Object? props, Set<String> known) {
  if (props is! Map) return null;
  final out = <String, Object?>{};
  props.forEach((k, v) {
    if (k is String && known.contains(k) && !usesMapboxOnlyExpression(v)) out[k] = v;
  });
  return out;
}

/// [style] (a Mapbox style, decoded) made loadable by MapLibre with [token]: addresses rewritten,
/// Mapbox's own parts dropped. Returns the style and the first layer of the labels drawn last (the
/// route goes under it), null if the style ends with no labels
(Map<String, Object?>, String?) maplibreStyleFromMapbox(Map<String, Object?> style, String token) {
  final out = <String, Object?>{};
  for (final k in _rootKeys) {
    if (style.containsKey(k)) out[k] = style[k];
  }
  out['version'] = 8;

  final sources = <String, Object?>{};
  final src = style['sources'];
  if (src is Map) {
    src.forEach((id, s) {
      if (id is! String || s is! Map) return;
      final copy = Map<String, Object?>.from(s.cast<String, Object?>());
      final url = copy['url'];
      if (url is String) copy['url'] = mapboxHttpsUrl(url, token, 'source');
      final tiles = copy['tiles'];
      if (tiles is List) copy['tiles'] = [for (final t in tiles) t is String ? mapboxHttpsUrl(t, token, 'source') : t];
      sources[id] = copy;
    });
  }
  out['sources'] = sources;

  final sprite = style['sprite'];
  if (sprite is String) {
    out['sprite'] = mapboxHttpsUrl(sprite, token, 'sprite');
  } else if (sprite is List) {
    // several sprites: [{"id": …, "url": …}]
    out['sprite'] = [
      for (final s in sprite)
        if (s is Map && s['url'] is String) {...s.cast<String, Object?>(), 'url': mapboxHttpsUrl(s['url'] as String, token, 'sprite')},
    ];
  }
  final glyphs = style['glyphs'];
  if (glyphs is String) out['glyphs'] = mapboxHttpsUrl(glyphs, token, 'glyphs');

  final layers = <Map<String, Object?>>[];
  String? firstSymbol;
  final ls = style['layers'];
  if (ls is List) {
    for (final l in ls) {
      if (l is! Map) continue;
      final type = l['type'];
      final known = type is String ? maplibreLayerProperties[type] : null;
      if (known == null || l['id'] is! String) continue;  // a layer type MapLibre does not have
      if (l.containsKey('source') && !sources.containsKey(l['source'])) continue;
      if (usesMapboxOnlyExpression(l['filter'])) continue;
      final layer = <String, Object?>{};
      for (final k in _layerKeys) {
        if (l.containsKey(k)) layer[k] = l[k];
      }
      final layout = _cleanProperties(l['layout'], known);
      final paint = _cleanProperties(l['paint'], known);
      if (layout == null) {
        layer.remove('layout');
      } else {
        layer['layout'] = layout;
      }
      if (paint == null) {
        layer.remove('paint');
      } else {
        layer['paint'] = paint;
      }
      // the labels on top of the map: Mapbox's styles also have a few symbol layers among the roads
      // (turning circles, one-way arrows), and a route under those would be under the roads too
      // (Gerry 2026-12-20: no route on the Navigate map)
      if (type == 'symbol') {
        firstSymbol ??= l['id'] as String;
      } else {
        firstSymbol = null;
      }
      layers.add(layer);
    }
  }
  out['layers'] = layers;
  return (out, firstSymbol);
}

/// styles already fetched, by day/night and token: each map (Navigate's, the mini map) would
/// otherwise fetch its own
final _styles = <String, Future<MapboxStyle>>{};

/// the Mapbox style for MapLibre, night or [light] (day), fetched once per token
Future<MapboxStyle> loadMapboxStyle(String token, {bool light = false, http.Client? client}) {
  final key = '${light ? 'day' : 'night'} $token';
  final cached = _styles[key];
  if (cached != null) return cached;
  final f = _fetch(token, light, client);
  _styles[key] = f;
  // a bad connection must not stick: the next map tries again
  f.then((_) {}, onError: (Object e) {
    if (identical(_styles[key], f)) _styles.remove(key);
  });
  return f;
}

Future<MapboxStyle> _fetch(String token, bool light, http.Client? client) async {
  final c = client ?? http.Client();
  try {
    final r = await c.get(mapboxStyleUri(token, light: light), headers: mapboxHeaders).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw StateError('Mapbox style: HTTP ${r.statusCode}');
    final decoded = jsonDecode(r.body);
    if (decoded is! Map) throw const FormatException('Mapbox style: not a style');
    final (style, firstSymbol) = maplibreStyleFromMapbox(decoded.cast<String, Object?>(), token);
    return MapboxStyle(jsonEncode(style), firstSymbol);
  } finally {
    if (client == null) c.close();
  }
}
