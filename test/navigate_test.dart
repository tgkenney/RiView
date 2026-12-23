// Navigate: Mapbox search, the comma's GPS / route / next turn, the Navigate screen, and the
// turn banner and mini map on the driving view

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' show MarkerLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/selfdrive/ui/navigate/nav_map.dart';
import 'package:opview/selfdrive/ui/navigate/navigate_view.dart';
import 'package:opview/selfdrive/ui/navigate/turn_banner.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/enhanced/enhanced_layout.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/app_settings.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/services/nav/mapbox.dart';
import 'package:opview/services/nav/places.dart';
import 'package:opview/services/nav/shared_place.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'golden/mock_ui_state.dart';

const _costco = Place(name: 'Costco Wholesale', address: '2655 El Camino Real, Tustin, CA', lat: 33.7341, lon: -117.8143);
const _gas = Place(name: 'Costco Gasoline', address: '2655 El Camino Real, Tustin, CA', lat: 33.7337, lon: -117.8131);

void _screen(WidgetTester tester, double w, double h) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// a truck on the 5 in Tustin, routing to Costco
UIState _routing() {
  final st = createMockUIState()..isMetric = false;
  st.applyGps({'latitude': 33.7175, 'longitude': -117.8311, 'bearingDeg': 45.0, 'speed': 20.0, 'hasFix': true});
  st.applyOpviewParams({'NavigationEnabled': true, 'NavDestination': {'latitude': _costco.lat, 'longitude': _costco.lon}});
  st.applyNavInstruction({
    'maneuverPrimaryText': 'Red Hill Ave',
    'maneuverType': 'turn',
    'maneuverModifier': 'right',
    'maneuverDistance': 480.0,
    'distanceRemaining': 19950.0,
    'timeRemaining': 1140.0,
  }, valid: true);
  st.applyNavRoute({
    'coordinates': [
      [33.7175, -117.8311],
      [33.7250, -117.8250],
      [33.7341, -117.8143],
    ]
  });
  return st;
}

void main() {
  group('Mapbox', () {
    test('the search request', () {
      final u = geocodingUri(' costco tus ', lat: 33.7, lon: -117.8, token: 'pk.a.b');
      expect(u.host, 'api.mapbox.com');
      expect(u.path, '/search/searchbox/v1/forward');
      expect(u.queryParameters['q'], 'costco tus');
      expect(u.queryParameters['access_token'], 'pk.a.b');
      expect(u.queryParameters['proximity'], '-117.8,33.7');
      expect(u.queryParameters['auto_complete'], 'true');
      expect(u.queryParameters['limit'], '6');
      expect(geocodingUri('x', token: 'pk.a.b').queryParameters.containsKey('proximity'), isFalse);
      expect(geocodingUri('x', token: 'pk.a.b', limit: 50).queryParameters['limit'], '10');  // Mapbox's most
    });

    test('the answer', () {
      final places = parseGeocoding("""{"type":"FeatureCollection","features":[
        {"type":"Feature","geometry":{"type":"Point","coordinates":[-117.8143,33.7341]},
         "properties":{"name":"Costco","full_address":"2655 El Camino Real, Tustin, California 92782, United States","place_formatted":"Tustin, California 92782, United States"}},
        {"type":"Feature","geometry":{"type":"Point","coordinates":[-117.0,33.0]},
         "properties":{"name":"12 Somewhere Rd","full_address":"12 Somewhere Rd, Irvine, California"}},
        {"type":"Feature","properties":{"name":"From properties","place_formatted":"Anaheim, California","coordinates":{"latitude":33.8,"longitude":-117.9}}},
        {"type":"Feature","geometry":{"coordinates":[1]},"properties":{"name":"Broken"}}
      ]}""");
      expect(places.length, 3);
      expect(places[0].name, 'Costco');
      expect(places[0].address, '2655 El Camino Real, Tustin, California 92782, United States');
      expect(places[0].lat, 33.7341);
      expect(places[0].lon, -117.8143);
      // an address's name isn't repeated in its address
      expect(places[1].name, '12 Somewhere Rd');
      expect(places[1].address, 'Irvine, California');
      expect((places[2].lat, places[2].lon), (33.8, -117.9));
      expect(places[2].address, 'Anaheim, California');
      expect(parseGeocoding('[]'), isEmpty);
    });

    test('requests say RiView', () {
      expect(mapboxUserAgent, contains('RiView'));
    });

    test('tiles with the driver\'s token, Navigation Night or Day', () {
      expect(mapTileUrl('pk.a.b'), 'https://api.mapbox.com/styles/v1/mapbox/navigation-night-v1/tiles/256/{z}/{x}/{y}?access_token=pk.a.b');
      expect(mapTileUrl('pk.a.b', light: true),
          'https://api.mapbox.com/styles/v1/mapbox/navigation-day-v1/tiles/256/{z}/{x}/{y}?access_token=pk.a.b');
      expect(mapAttribution, contains('© Mapbox'));
      expect(mapAttribution, contains('OpenStreetMap'));
    });

    test('a token is checked with Mapbox before it is saved', () async {
      Uri? asked;
      Map<String, String>? headers;
      http.Client answering(int status, [String code = 'TokenValid']) => MockClient((r) async {
            asked = r.url;
            headers = r.headers;
            return http.Response('{"code":"$code","token":{"usage":"pk"}}', status);
          });
      const token = 'pk.eyJ1IjoiZ2VycnkifQ.abc-DEF_123';
      expect(await checkMapboxToken(answering(200), '  $token '), isNull);
      expect(asked!.path, '/tokens/v2');
      expect(asked!.queryParameters['access_token'], token);
      expect(headers!['User-Agent'], contains('RiView'));
      expect(await checkMapboxToken(answering(200, 'TokenRevoked'), token), contains('deleted'));
      expect(await checkMapboxToken(answering(200, 'TokenExpired'), token), contains('expired'));
      expect(await checkMapboxToken(answering(200, 'TokenInvalid'), token), contains('TokenInvalid'));
      expect(await checkMapboxToken(answering(401), token), contains('refused the token (401)'));
      expect(await checkMapboxToken(answering(429), token), contains('429'));
      expect(await checkMapboxToken(answering(200), ''), 'Enter a token');
      expect(await checkMapboxToken(answering(200), 'sk.eyJ1.abc'), contains('secret token'));
      expect(await checkMapboxToken(answering(200), 'abcDEF1234567890'), contains("doesn't look like"));
      expect(await checkMapboxToken(answering(200), 'pk.has space.x'), contains("doesn't look like"));
      final offline = MockClient((_) async => throw const SocketExceptionLike());
      expect(await checkMapboxToken(offline, token), contains('Could not reach Mapbox'));
    });

    test('a refused search says why', () async {
      final c = MockClient((_) async => http.Response('', 401));
      expect(() => searchPlaces(c, 'pk.a.b', 'costco'),
          throwsA(isA<StateError>().having((e) => e.message, 'message', contains('refused the token'))));
    });
  });

  group('places', () {
    test('distances and times', () {
      // about 2.4 km between the truck and Costco
      expect(distanceMetres(33.7175, -117.8311, 33.7341, -117.8143), closeTo(2400, 60));
      expect(formatNavDistance(480, false), '0.3 mi');
      expect(formatNavDistance(19950, false), '12.4 mi');
      expect(formatNavDistance(100, false), '350 ft');
      expect(formatNavDistance(450, true), '450 m');
      expect(formatNavDistance(2100, true), '2.1 km');
      expect(formatNavDuration(1140), '19 min');
      expect(formatNavDuration(3900), '1 h 5 min');
      expect(formatArrival(DateTime(2026, 11, 5, 18, 2)), '6:02 PM');
    });

    test('recents: newest first, no repeats, six at most', () {
      var r = <Place>[];
      for (var i = 0; i < 8; i++) {
        r = addRecent(r, Place(name: 'p$i', address: '', lat: i.toDouble(), lon: 0));
      }
      expect(r.length, 6);
      expect(r.first.name, 'p7');
      r = addRecent(r, Place(name: 'again', address: '', lat: 3, lon: 0));
      expect(r.first.name, 'again');
      expect(r.where((p) => p.lat == 3).length, 1);
    });

    test('Home, Work and recents are remembered', () async {
      SharedPreferences.setMockInitialValues({});
      final a = AppSettings();
      await a.load();
      await a.setNavHome(_costco);
      await a.addNavRecent(_gas);
      final b = AppSettings();
      await b.load();
      expect(b.navHome, _costco);
      expect(b.navWork, isNull);
      expect(b.navRecents, [_gas]);
      await b.clearNavRecents();
      expect(b.navRecents, isEmpty);
    });
  });

  group('from the comma', () {
    test('GPS, the route, the next turn and the destination', () {
      final st = _routing();
      expect(st.gpsFix, isTrue);
      expect(st.gpsBearing, 45.0);
      expect(st.navRoute.length, 3);
      expect(st.navDestination, (_costco.lat, _costco.lon));
      expect(st.navigating, isTrue);
      // stopped: the bearing is kept
      st.applyGps({'latitude': 33.7176, 'longitude': -117.8310, 'bearingDeg': 200.0, 'speed': 0.2, 'hasFix': true});
      expect(st.gpsBearing, 45.0);
      // no fix
      st.applyGps({'latitude': 0.0, 'longitude': 0.0, 'hasFix': false});
      expect(st.gpsFix, isFalse);
    });

    test('navd says there is no route; the destination is cleared', () {
      final st = _routing();
      CerealAdapter().apply(st, '{"type": "navInstruction", "valid": false, "data": {}}');
      expect(st.navValid, isFalse);
      expect(st.navigating, isFalse);
      st.applyOpviewParams({'NavDestination': null});
      expect(st.navDestination, isNull);
    });

    test('the route in navd\'s own shape too (older webrtcd)', () {
      final st = UIState();
      CerealAdapter().apply(st, '{"type": "navRoute", "data": {"coordinates": [{"latitude": 1.5, "longitude": 2.5}]}}');
      expect(st.navRoute, [(1.5, 2.5)]);
    });

    test('the comma\'s answer to a destination', () {
      final st = UIState();
      CerealAdapter().apply(st, '{"type": "navDestinationResult", "data": {"ok": false, "error": "latitude or longitude out of range"}}');
      expect(st.navDestinationError, 'latitude or longitude out of range');
      CerealAdapter().apply(st, '{"type": "navDestinationResult", "data": {"ok": true, "error": null}}');
      expect(st.navDestinationError, '');
    });
  });

  group('driving view', () {
    test('turn arrows', () {
      expect(maneuverIcon('turn', 'right'), Icons.turn_right);
      expect(maneuverIcon('turn', 'slight left'), Icons.turn_slight_left);
      expect(maneuverIcon('arrive', ''), Icons.place);
      expect(maneuverIcon('off ramp', 'left'), Icons.ramp_left);
      expect(maneuverIcon('roundabout', 'right'), Icons.roundabout_right);
      expect(maneuverIcon('new name', 'straight'), Icons.straight);
    });

    test('heading up: the map turns against the heading', () {
      expect(headingUpRotation(90), -90);
    });

    testWidgets('navigating: the turn banner, and the mini map where the steering readout was', (tester) async {
      _screen(tester, 1920, 1080);
      final st = _routing();
      final settings = AppSettings()..mapboxToken = 'pk.test.token';
      await tester.pumpWidget(MaterialApp(home: AugmentedRoadView(uiState: st, settings: settings, mapTiles: false)));
      expect(find.byKey(const ValueKey('turnBanner')), findsOneWidget);
      expect(find.text('0.3 mi'), findsOneWidget);
      expect(find.text('Red Hill Ave'), findsOneWidget);
      expect(find.text('19 min'), findsOneWidget);
      expect(find.byKey(const ValueKey('miniMap')), findsOneWidget);
      expect(find.byType(EnhancedSteeringPills), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('without a Mapbox token: the turn banner, but no mini map', (tester) async {
      _screen(tester, 1920, 1080);
      await tester.pumpWidget(MaterialApp(home: AugmentedRoadView(uiState: _routing(), settings: AppSettings(), mapTiles: false)));
      expect(find.byKey(const ValueKey('turnBanner')), findsOneWidget);
      expect(find.byKey(const ValueKey('miniMap')), findsNothing);
      expect(find.byType(EnhancedSteeringPills), findsOneWidget);
    });

    testWidgets('both can be turned off; not navigating shows neither', (tester) async {
      _screen(tester, 1920, 1080);
      final settings = AppSettings()..hiddenSections.addAll([DriveSection.turnBanner, DriveSection.miniMap]);
      await tester.pumpWidget(MaterialApp(home: AugmentedRoadView(uiState: _routing(), settings: settings)));
      expect(find.byKey(const ValueKey('turnBanner')), findsNothing);
      expect(find.byKey(const ValueKey('miniMap')), findsNothing);
      expect(find.byType(EnhancedSteeringPills), findsOneWidget);
      await tester.pumpWidget(MaterialApp(home: AugmentedRoadView(uiState: createMockUIState(), settings: AppSettings())));
      expect(find.byKey(const ValueKey('turnBanner')), findsNothing);
      expect(find.byKey(const ValueKey('miniMap')), findsNothing);
    });
  });

  group('Navigate screen', () {
    late List<(double, double)?> sent;
    late AppSettings settings;
    late bool closed;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      sent = [];
      settings = AppSettings();
      closed = false;
    });

    Future<void> show(WidgetTester tester, UIState st,
        {double w = 1770,
        double h = 916,
        bool searchable = true,
        VoidCallback? onAddKey,
        String? shared,
        int sharedId = 0,
        bool connected = true,
        SharedPlaceResolver? resolve}) async {
      _screen(tester, w, h);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          resizeToAvoidBottomInset: false,  // as in AppShell: the keyboard covers, nothing shrinks
          body: NavigateView(
            uiState: st,
            settings: settings,
            unit: w / 1770,
            tiles: false,
            send: (d) async {
              if (!st.isConnected && !connected) return false;
              sent.add(d);
              return true;
            },
            onClose: () => closed = true,
            onAddKey: onAddKey,
            sharedText: shared,
            sharedId: sharedId,
            resolveShared: resolve ??
                (text) async {
                  if (text.contains('broken')) throw StateError('That link has no location in it');
                  if (text.contains('nameonly')) {
                    return const SharedResolution.matches([
                      Place(name: 'Post Office', address: 'Aubrey, TX', lat: 33.2332, lon: -96.9736),
                      Place(name: 'Post Office', address: 'Pilot Point, TX', lat: 33.396, lon: -96.960),
                    ], 'United States Postal Service');
                  }
                  return const SharedResolution.exact(Place(name: 'Shared Cafe', address: '1 Main St', lat: 49.28, lon: -123.12));
                },
            search: searchable ? ((q, lat, lon) async => q.toLowerCase().startsWith('cost') ? [_costco, _gas] : <Place>[]) : null,
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets('search, pick: the destination goes to the comma, the card waits for its route', (tester) async {
      final st = createMockUIState()
        ..isMetric = false
        ..applyGps({'latitude': 33.7175, 'longitude': -117.8311, 'bearingDeg': 45.0, 'speed': 20.0, 'hasFix': true})
        ..applyOpviewParams({'NavigationEnabled': true});
      await show(tester, st);
      expect(find.byKey(const ValueKey('navSearchPanel')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco tus');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text('Costco Wholesale'), findsOneWidget);
      expect(find.text('Costco Gasoline'), findsOneWidget);
      expect(find.text('1.5 mi'), findsNWidgets(2));  // from the truck
      await tester.tap(find.byKey(const ValueKey('navResult_Costco Wholesale')));
      await tester.pump();
      expect(sent, [(_costco.lat, _costco.lon)]);
      expect(settings.navRecents.first, _costco);
      expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('navPlanning')), findsOneWidget);

      // navd plans it
      st.applyOpviewParams({'NavDestination': {'latitude': _costco.lat, 'longitude': _costco.lon}});
      st.applyNavInstruction({'distanceRemaining': 19950.0, 'timeRemaining': 1140.0}, valid: true);
      st.notifyNow();
      await tester.pump();
      expect(find.byKey(const ValueKey('navEta')), findsOneWidget);
      expect(find.text('19 min'), findsOneWidget);
      expect(find.text('12.4 mi'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('navStart')));
      expect(closed, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Cancel clears the destination on the comma', (tester) async {
      await show(tester, createMockUIState());
      await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('navResult_Costco Gasoline')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('navCancel')));
      await tester.pump();
      expect(sent, [(_gas.lat, _gas.lon), null]);
      expect(find.byKey(const ValueKey('navSearchPanel')), findsOneWidget);
    });

    testWidgets('Navigation off on the comma, or a refused destination, says so', (tester) async {
      final st = createMockUIState()..applyOpviewParams({'NavigationEnabled': false});
      await show(tester, st);
      await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('navResult_Costco Wholesale')));
      await tester.pump();
      expect(find.byKey(const ValueKey('navTurnOn')), findsOneWidget);
      st.navDestinationError = 'latitude or longitude out of range';
      st.notifyNow();
      await tester.pump();
      expect(find.text('latitude or longitude out of range'), findsOneWidget);
    });

    testWidgets('nothing found', (tester) async {
      await show(tester, createMockUIState());
      await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'zzzz');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byKey(const ValueKey('navSearchError')), findsOneWidget);
    });

    testWidgets('already routing: the current route, End route, and a new destination', (tester) async {
      settings.navRecents = [_costco];
      await show(tester, _routing());
      expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
      expect(find.text('Costco Wholesale'), findsOneWidget);  // named from the recents
      expect(find.byKey(const ValueKey('navEta')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('navNewSearch')));
      await tester.pump();
      expect(find.byKey(const ValueKey('navSearchPanel')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('navSearchBack')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('navEndRoute')));
      await tester.pump();
      expect(sent, [null]);
    });

    testWidgets('Home, Work and recents as chips', (tester) async {
      settings
        ..navHome = _costco
        ..navRecents = [_gas];
      await show(tester, createMockUIState());
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Costco Gasoline'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('navChip_Costco Wholesale')));
      await tester.pump();
      expect(sent, [(_costco.lat, _costco.lon)]);
    });

    testWidgets('no Mapbox token: how to get one instead of the search, and a way to Settings', (tester) async {
      var asked = 0;
      await show(tester, createMockUIState(), searchable: false, onAddKey: () => asked++);
      expect(find.byKey(const ValueKey('navNoKeyCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('navSearchField')), findsNothing);
      expect(find.text('Navigation needs a Mapbox token'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('navAddKey')));
      expect(asked, 1);
      // with a key the search is back
      await settings.setMapboxToken('pk.test.token');
      await show(tester, createMockUIState(), searchable: false);
      expect(find.byKey(const ValueKey('navNoKeyCard')), findsNothing);
      expect(find.byKey(const ValueKey('navSearchField')), findsOneWidget);
    });

    testWidgets('a route the comma already has still shows without a key', (tester) async {
      settings.navRecents = [_costco];
      await show(tester, _routing(), searchable: false);
      expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
    });

    group('typing, with the keyboard up', () {
      void keyboard(WidgetTester tester, double height) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        addTearDown(tester.view.resetViewInsets);
      }

      testWidgets('the search goes wide above the keyboard, results three across', (tester) async {
        await show(tester, createMockUIState()..isMetric = false);
        keyboard(tester, 450);
        await tester.pump();
        expect(find.byKey(const ValueKey('navSearchWide')), findsOneWidget);
        expect(find.byKey(const ValueKey('navSearchPanel')), findsNothing);
        // at full size, across the top
        final field = tester.getRect(find.byKey(const ValueKey('navSearchField')));
        expect(field.width, greaterThan(1300));
        expect(field.top, lessThan(40));
        await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(find.byKey(const ValueKey('navResultsGrid')), findsOneWidget);
        final a = tester.getRect(find.byKey(const ValueKey('navResult_Costco Wholesale')));
        final b = tester.getRect(find.byKey(const ValueKey('navResult_Costco Gasoline')));
        expect(b.top, a.top);  // side by side
        expect(b.left, greaterThan(a.right));
        // everything above the keyboard
        expect(a.bottom, lessThan(916 - 450));
        expect(tester.takeException(), isNull);
      });

      testWidgets('the keyboard going away brings the side panel back, with what was typed', (tester) async {
        await show(tester, createMockUIState());
        keyboard(tester, 450);
        await tester.pump();
        await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('navKeyboardCancel')));
        tester.view.resetViewInsets();
        await tester.pump();
        expect(find.byKey(const ValueKey('navSearchPanel')), findsOneWidget);
        expect(find.byKey(const ValueKey('navSearchWide')), findsNothing);
        expect(find.text('costco'), findsOneWidget);
        expect(find.byKey(const ValueKey('navResult_Costco Wholesale')), findsOneWidget);
      });

      testWidgets('picking a result goes to the route card', (tester) async {
        await show(tester, createMockUIState());
        keyboard(tester, 450);
        await tester.pump();
        await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('navResult_Costco Gasoline')));
        await tester.pump();
        expect(sent, [(_gas.lat, _gas.lon)]);
        expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
        expect(find.byKey(const ValueKey('navSearchWide')), findsNothing);
      });

      testWidgets('fits a short screen and a tall keyboard', (tester) async {
        settings.navHome = _costco;
        for (final (w, h, kb) in const [(1770.0, 916.0, 600.0), (1208.0, 440.0, 220.0), (944.0, 555.0, 300.0)]) {
          await show(tester, createMockUIState(), w: w, h: h);
          keyboard(tester, kb);
          await tester.pump();
          await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'costco');
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
          expect(tester.takeException(), isNull, reason: '${w}x$h, keyboard $kb');
        }
      });
    });

    group('shared from Google Maps', () {
      testWidgets('a share opens its place and sends it to the comma, like picking a result', (tester) async {
        await show(tester, createMockUIState(), shared: 'Shared Cafe\nhttps://maps.app.goo.gl/x', sharedId: 1);
        await tester.pump();  // taken after the first frame
        await tester.pump();
        expect(sent, [(49.28, -123.12)]);
        expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
        expect(find.text('Shared Cafe'), findsOneWidget);
        expect(settings.navRecents.first.name, 'Shared Cafe');
      });

      testWidgets('while it is read: a card says so', (tester) async {
        final done = Completer<SharedResolution>();
        await show(tester, createMockUIState(), shared: 'https://maps.app.goo.gl/x', sharedId: 1, resolve: (_) => done.future);
        await tester.pump();
        expect(find.byKey(const ValueKey('navShareCard')), findsOneWidget);
        expect(find.text('Opening the place from Google Maps…'), findsOneWidget);
        done.complete(const SharedResolution.exact(Place(name: 'Shared Cafe', address: '', lat: 49.28, lon: -123.12)));
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
      });

      testWidgets('one that cannot be read says why; OK goes back', (tester) async {
        await show(tester, createMockUIState(), shared: 'broken', sharedId: 1);
        await tester.pump();
        await tester.pump();
        expect(sent, isEmpty);
        expect(find.byKey(const ValueKey('navShareError')), findsOneWidget);
        expect(find.text('That link has no location in it'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('navShareOk')));
        await tester.pump();
        expect(find.byKey(const ValueKey('navSearchPanel')), findsOneWidget);
      });

      testWidgets('Google gave no location: the name matches are shown to pick, nothing is sent', (tester) async {
        await show(tester, createMockUIState(), shared: 'nameonly https://maps.app.goo.gl/x', sharedId: 1);
        await tester.pump();
        await tester.pump();
        expect(sent, isEmpty);
        expect(find.byKey(const ValueKey('navShareMatches')), findsOneWidget);
        expect(find.text('Aubrey, TX'), findsOneWidget);
        expect(find.text('Pilot Point, TX'), findsOneWidget);
        expect(find.text('United States Postal Service'), findsOneWidget);  // what was looked up, in the box
        await tester.tap(find.byKey(const ValueKey('navResult_Post Office')).first);
        await tester.pump();
        expect(sent, [(33.2332, -96.9736)]);
      });

      testWidgets('one that cannot be read shows what Google Maps shared', (tester) async {
        await show(tester, createMockUIState(), shared: 'broken https://maps.app.goo.gl/x', sharedId: 1);
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('navShareText')), findsOneWidget);
        expect(find.text('broken https://maps.app.goo.gl/x'), findsOneWidget);
      });

      testWidgets('saved places: Save place names it, and it is a chip from then on', (tester) async {
        await show(tester, createMockUIState(), shared: 'https://maps.app.goo.gl/x', sharedId: 1);
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('navSavePlace')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('placeNameDialog')), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('placeNameField')), 'Coffee');
        await tester.tap(find.byKey(const ValueKey('placeNameSave')));
        await tester.pumpAndSettle();
        expect(settings.navSaved.single.name, 'Coffee');
        expect(settings.navSaved.single.lat, 49.28);
        expect(find.text('Saved ✓'), findsOneWidget);
        // back to the search: Coffee is a chip, and not repeated as a recent
        await tester.tap(find.byKey(const ValueKey('navCancel')));
        await tester.pump();
        expect(find.byKey(const ValueKey('navChip_Coffee')), findsOneWidget);
        expect(find.byKey(const ValueKey('navChip_Shared Cafe')), findsNothing);
      });

      testWidgets('works without a Mapbox token', (tester) async {
        await show(tester, createMockUIState(), searchable: false, shared: 'https://maps.app.goo.gl/x', sharedId: 1);
        await tester.pump();
        await tester.pump();
        expect(sent, [(49.28, -123.12)]);
        expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
      });

      testWidgets('a Google Maps link pasted into the search is its place, as a result to tap', (tester) async {
        await show(tester, createMockUIState());
        await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'https://maps.app.goo.gl/x');
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('navResult_Shared Cafe')), findsOneWidget);
        expect(sent, isEmpty);
        await tester.tap(find.byKey(const ValueKey('navResult_Shared Cafe')));
        await tester.pump();
        expect(sent, [(49.28, -123.12)]);
      });

      testWidgets('not connected: the place waits, and goes once the comma connects', (tester) async {
        final st = createMockUIState()..isConnected = false;
        await show(tester, st, shared: 'https://maps.app.goo.gl/x', sharedId: 1, connected: false);
        await tester.pump();
        await tester.pump();
        expect(sent, isEmpty);
        expect(find.textContaining('it goes as soon as it connects'), findsOneWidget);
        st.isConnected = true;
        st.notifyNow();
        await tester.pump();
        await tester.pump();
        expect(sent, [(49.28, -123.12)]);
        expect(find.textContaining('it goes as soon as it connects'), findsNothing);
      });
    });

    testWidgets('the Night/Day button above the zoom buttons switches the map, and is remembered', (tester) async {
      await show(tester, _routing());
      final button = find.byKey(const ValueKey('navMapStyle'));
      expect(button, findsOneWidget);
      expect(find.descendant(of: button, matching: find.text('Day')), findsOneWidget);
      expect(tester.getRect(button).bottom, lessThan(tester.getRect(find.byKey(const ValueKey('navZoomIn'))).top));
      await tester.tap(button);
      await tester.pump();
      expect(settings.mapStyle, MapStyle.streets);
      expect(tester.widget<NavMap>(find.byType(NavMap)).light, isTrue);
      expect(find.descendant(of: find.byKey(const ValueKey('navMapStyle')), matching: find.text('Night')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('navMapStyle')));
      await tester.pump();
      expect(settings.mapStyle, MapStyle.dark);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no GPS yet: the map says so', (tester) async {
      await show(tester, createMockUIState());
      expect(find.byKey(const ValueKey('navNoGps')), findsOneWidget);
    });

    testWidgets('the truck marker moves smoothly between 1 Hz GPS fixes', (tester) async {
      var now = DateTime(2026, 1, 1, 12);
      final st = UIState()..clock = () => now;
      st.applyGps({'latitude': 33.7, 'longitude': -117.8, 'bearingDeg': 0.0, 'speed': 20.0, 'hasFix': true});
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: NavMap(uiState: st, unit: 1.0, interactive: false)),
      ));
      await tester.pump();
      final start = tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers.single.point;

      // No new GPS fix arrives, but the UI clock advances: dead reckoning moves the marker.
      now = now.add(const Duration(milliseconds: 500));
      st.notifyNow();
      await tester.pump();
      await tester.pump();
      final moved = tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers.single.point;
      expect(moved.latitude, greaterThan(start.latitude));
      expect((moved.latitude - start.latitude) * 111319, closeTo(10.0, 1.5)); // 20 m/s for 0.5 s
    });

    testWidgets('lays out on the head unit shapes', (tester) async {
      for (final (w, h) in const [(1770.0, 916.0), (1208.0, 440.0), (944.0, 555.0)]) {
        await show(tester, _routing(), w: w, h: h);
        expect(tester.takeException(), isNull, reason: '${w}x$h');
      }
    });
  });
}

/// stands in for a network failure
class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}
