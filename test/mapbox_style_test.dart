import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:opview/selfdrive/ui/navigate/nav_map.dart';
import 'package:opview/services/nav/mapbox_style.dart';

void main() {
  group('Mapbox addresses for MapLibre', () {
    test('sources become TileJSON addresses with the token', () {
      expect(
        mapboxHttpsUrl('mapbox://mapbox.mapbox-streets-v8,mapbox.mapbox-traffic-v1', 'pk.a', 'source'),
        'https://api.mapbox.com/v4/mapbox.mapbox-streets-v8,mapbox.mapbox-traffic-v1.json?secure&access_token=pk.a',
      );
    });

    test('the sprite: MapLibre adds @2x.json / .png before the query', () {
      expect(
        mapboxHttpsUrl('mapbox://sprites/mapbox/navigation-night-v1', 'pk.a', 'sprite'),
        'https://api.mapbox.com/styles/v1/mapbox/navigation-night-v1/sprite?access_token=pk.a',
      );
    });

    test('glyphs keep their {fontstack} and {range} for MapLibre', () {
      expect(
        mapboxHttpsUrl('mapbox://fonts/mapbox/{fontstack}/{range}.pbf', 'pk.a', 'glyphs'),
        'https://api.mapbox.com/fonts/v1/mapbox/{fontstack}/{range}.pbf?access_token=pk.a',
      );
    });

    test('other addresses are left alone; the token is escaped', () {
      expect(mapboxHttpsUrl('https://example.com/t.json', 'pk.a', 'source'), 'https://example.com/t.json');
      expect(mapboxHttpsUrl('mapbox://sprites/mapbox/x', 'pk.a+b', 'sprite'), endsWith('access_token=pk.a%2Bb'));
    });

    test('the style address: Navigation Night, or Day', () {
      expect(mapboxStyleUri('pk.a').toString(), 'https://api.mapbox.com/styles/v1/mapbox/navigation-night-v1?access_token=pk.a');
      expect(mapboxStyleUri('pk.a', light: true).path, '/styles/v1/mapbox/navigation-day-v1');
    });
  });

  group('a Mapbox style made loadable by MapLibre', () {
    Map<String, Object?> mapboxStyle() => {
          'version': 8,
          'name': 'Navigation Night',
          'fog': {'range': [1, 10]},
          'projection': {'name': 'mercator'},
          'imports': <Object?>[],
          'sprite': 'mapbox://sprites/mapbox/navigation-night-v1',
          'glyphs': 'mapbox://fonts/mapbox/{fontstack}/{range}.pbf',
          'sources': {
            'composite': {'type': 'vector', 'url': 'mapbox://mapbox.mapbox-streets-v8'},
          },
          'layers': [
            {'id': 'land', 'type': 'background', 'paint': {'background-color': '#111'}},
            {
              'id': 'road',
              'type': 'line',
              'source': 'composite',
              'source-layer': 'road',
              'slot': 'middle',
              'layout': {'line-join': 'round', 'line-z-offset': 1},
              'paint': {
                'line-color': '#333',
                'line-emissive-strength': 1,
                'line-opacity': ['interpolate', ['linear'], ['measure-light', 'brightness'], 0, 1, 1, 0.5],
              },
            },
            {'id': 'sky', 'type': 'sky', 'paint': <String, Object?>{}},
            {'id': 'model', 'type': 'model', 'source': 'composite'},
            {
              'id': 'far-only',
              'type': 'fill',
              'source': 'composite',
              'source-layer': 'water',
              'filter': ['<', ['distance-from-center'], 1],
            },
            {'id': 'lost', 'type': 'fill', 'source': 'nowhere'},
            {
              'id': 'road-label',
              'type': 'symbol',
              'source': 'composite',
              'source-layer': 'road',
              'layout': {
                'text-field': ['get', 'name'],
                'text-font': ['DIN Pro Medium', 'Arial Unicode MS Regular'],
              },
            },
            {'id': 'poi-label', 'type': 'symbol', 'source': 'composite', 'source-layer': 'poi_label'},
          ],
        };

    test('Mapbox-only parts of the style go; addresses are rewritten', () {
      final (style, firstSymbol) = maplibreStyleFromMapbox(mapboxStyle(), 'pk.a');
      expect(style.keys, containsAll(['version', 'name', 'sprite', 'glyphs', 'sources', 'layers']));
      expect(style.containsKey('fog'), isFalse);
      expect(style.containsKey('projection'), isFalse);
      expect(style.containsKey('imports'), isFalse);
      expect(style['sprite'], 'https://api.mapbox.com/styles/v1/mapbox/navigation-night-v1/sprite?access_token=pk.a');
      expect(style['glyphs'], startsWith('https://api.mapbox.com/fonts/v1/mapbox/{fontstack}/{range}.pbf'));
      final composite = (style['sources'] as Map)['composite'] as Map;
      expect(composite['url'], 'https://api.mapbox.com/v4/mapbox.mapbox-streets-v8.json?secure&access_token=pk.a');
      expect(composite['type'], 'vector');
      expect(firstSymbol, 'road-label');
    });

    test('the route goes under the labels drawn last, not under a symbol layer among the roads', () {
      final style = mapboxStyle();
      final layers = List<Object?>.from(style['layers'] as List);
      // a one-way-arrow layer before the roads, as in Navigation Night
      layers.insert(1, {'id': 'oneway-arrow', 'type': 'symbol', 'source': 'composite', 'source-layer': 'road'});
      final (_, below) = maplibreStyleFromMapbox({...style, 'layers': layers}, 'pk.a');
      expect(below, 'road-label');
      final (_, none) = maplibreStyleFromMapbox({
        ...style,
        'layers': [
          {'id': 'oneway-arrow', 'type': 'symbol', 'source': 'composite', 'source-layer': 'road'},
          {'id': 'road', 'type': 'line', 'source': 'composite', 'source-layer': 'road'},
        ],
      }, 'pk.a');
      expect(none, isNull);
    });

    test('layers MapLibre has no type for, or whose filter or source it cannot use, go', () {
      final (style, _) = maplibreStyleFromMapbox(mapboxStyle(), 'pk.a');
      final ids = [for (final l in style['layers'] as List) (l as Map)['id']];
      expect(ids, ['land', 'road', 'road-label', 'poi-label']);
    });

    test('Mapbox-only properties and expressions go; the rest of the layer stays', () {
      final (style, _) = maplibreStyleFromMapbox(mapboxStyle(), 'pk.a');
      final road = (style['layers'] as List).cast<Map>().firstWhere((l) => l['id'] == 'road');
      expect(road.containsKey('slot'), isFalse);
      expect(road['layout'], {'line-join': 'round'});
      expect(road['paint'], {'line-color': '#333'});
      expect(road['source-layer'], 'road');
      final label = (style['layers'] as List).cast<Map>().firstWhere((l) => l['id'] == 'road-label');
      expect((label['layout'] as Map)['text-font'], ['DIN Pro Medium', 'Arial Unicode MS Regular']);
    });

    test('expressions only Mapbox has are found anywhere in a value, but not inside a literal', () {
      expect(usesMapboxOnlyExpression(['get', 'name']), isFalse);
      expect(usesMapboxOnlyExpression(['case', ['==', ['config', 'theme'], 'dark'], 1, 0]), isTrue);
      expect(usesMapboxOnlyExpression({'stops': [[0, 1], [10, 2]]}), isFalse);
      expect(usesMapboxOnlyExpression(['literal', ['config', 'x']]), isFalse);
      expect(usesMapboxOnlyExpression('config'), isFalse);
    });
  });

  group('the map', () {
    test('the overview box covers every point', () {
      final b = routeBounds(const [LatLng(33.7, -117.8), LatLng(33.9, -118.1), LatLng(33.8, -117.9)]);
      expect(b.southwest.latitude, 33.7);
      expect(b.southwest.longitude, -118.1);
      expect(b.northeast.latitude, 33.9);
      expect(b.northeast.longitude, -117.8);
    });

    testWidgets('RasterMapScope: maps below it draw raster tiles (Export)', (tester) async {
      late bool inside, outside;
      await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Column(children: [
        Builder(builder: (c) {
          outside = RasterMapScope.of(c);
          return const SizedBox();
        }),
        RasterMapScope(
          child: Builder(builder: (c) {
            inside = RasterMapScope.of(c);
            return const SizedBox();
          }),
        ),
      ])));
      expect(inside, isTrue);
      expect(outside, isFalse);
    });
  });
}
