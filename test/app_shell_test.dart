// the app's one screen: menu column, camera view, status bar

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/navigate/nav_map.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/clock_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/enhanced/enhanced_layout.dart';
import 'package:opview/selfdrive/ui/settings/settings_page.dart';
import 'package:opview/selfdrive/ui/shell/app_shell.dart';
import 'package:opview/selfdrive/ui/shell/menu_rail.dart';
import 'package:opview/selfdrive/ui/shell/status_bar.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/app_settings.dart';
import 'package:opview/services/nav/places.dart';
import 'package:opview/services/nav/shared_place.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:opview/services/recorder/recorder.dart';
import 'golden/mock_ui_state.dart';
import 'support/fake_recorder.dart';

void _screen(WidgetTester tester, double w, double h) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _shell(UIState state, AppSettings settings, {VoidCallback? onExit, Recorder? recorder, Future<void> Function(String? host)? onSetManualHost}) => MaterialApp(
      home: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => AppShell(uiState: state, settings: settings, onExit: onExit, recorder: recorder, onSetManualHost: onSetManualHost),
      ),
    );

UIState _withDevice() {
  final st = createMockUIState()
    ..deviceSeen = true
    ..cpuTempC = 61.4
    ..memoryUsagePercent = 48
    ..freeSpacePercent = 28
    ..networkStrength = 'good'
    ..powerDrawW = 6.08
    ..calStatus = 'calibrated'
    ..gearShifter = 'drive';
  return st;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('mockup pixels scale to fit the screen', () {
    expect(shellUnit(const Size(1920, 1000)), 1.0);
    expect(shellUnit(const Size(1920, 1080)), 1.0);  // limited by width
    expect(shellUnit(const Size(1280, 480)), closeTo(0.48, 1e-9));  // limited by height
    expect(shellUnit(const Size(320, 800)), closeTo(0.5, 1e-9));  // upright: by the width
  });

  test('phones turn and have no Exit; head units, the EVPlay and tablets do not', () {
    // the last two: a foldable's inner screen (iPhone Duo, Galaxy Z Fold 8), either way up
    for (final s in const [Size(393, 852), Size(852, 393), Size(430, 932), Size(412, 915), Size(669, 951), Size(933, 704)]) {
      expect(isPhoneScreen(s), isTrue, reason: '$s');
    }
    for (final s in const [Size(944, 555), Size(1024, 600), Size(1280, 480), Size(1920, 720), Size(1024, 768), Size(744, 1133)]) {
      expect(isPhoneScreen(s), isFalse, reason: '$s');
    }
  });

  test('recording time', () {
    expect(formatRecordingTime(const Duration(seconds: 134)), '2:14');
    expect(formatRecordingTime(const Duration(seconds: 5)), '0:05');
    expect(formatRecordingTime(const Duration(hours: 1, minutes: 2, seconds: 14)), '1:02:14');
  });

  test('status bar figures', () {
    final f = statusBarFigures(_withDevice());
    expect(f.map((e) => e.$1).toList(), ['CPU', 'MEM', 'DISK', 'POWER', 'CALIB', 'GEAR']);
    expect(f.map((e) => e.$2).toList(), ['61°C', '48%', '72%', '6.1 W', '100%', 'D']);
    // nothing from the comma yet: dashes, not zeros
    final none = statusBarFigures(UIState());
    expect(none.take(4).every((e) => e.$2 == '–'), isTrue);
    // no device power draw (hardware that doesn't report it): the SoC's draw if it has one,
    // else a dash rather than a misleading 0.0 W
    final soc = _withDevice()..powerDrawW = 0..somPowerDrawW = 4.2;
    expect(statusBarFigures(soc).firstWhere((e) => e.$1 == 'POWER').$2, '4.2 W');
    final neither = _withDevice()..powerDrawW = 0..somPowerDrawW = 0;
    expect(statusBarFigures(neither).firstWhere((e) => e.$1 == 'POWER').$2, '–');
  });

  group('screen', () {
    testWidgets('menu on the left, camera view, status bar underneath', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
      final rail = tester.getRect(find.byKey(const ValueKey('menuRail')));
      final camera = tester.getRect(find.byType(AugmentedRoadView));
      final bar = tester.getRect(find.byKey(const ValueKey('statusBar')));
      expect(rail.left, 0);
      expect(rail.width, closeTo(menuRailWidth, 0.01));
      expect(rail.height, 1000);
      expect(camera.left, closeTo(rail.right, 0.01));
      expect(camera.right, 1920);
      expect(bar.top, closeTo(camera.bottom, 0.01));
      expect(bar.height, closeTo(statusBarHeight, 0.01));
      expect(bar.left, closeTo(camera.left, 0.01));
      expect(find.byType(EnhancedLayout), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the menu: logo, then every item, Exit last', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
      expect(find.byKey(const ValueKey('menuLogo')), findsOneWidget);
      final tops = [for (final i in MenuItem.values) tester.getRect(find.byKey(ValueKey('menu_${i.name}'))).top];
      for (var i = 1; i < tops.length; i++) {
        expect(tops[i], greaterThan(tops[i - 1]), reason: MenuItem.values[i].name);
      }
      expect(tester.getRect(find.byKey(const ValueKey('menu_exit'))).bottom, greaterThan(1000 * 0.9));
      for (final i in MenuItem.values) {
        expect(find.text(menuItemLabel(i)), findsOneWidget);
      }
    });

    testWidgets('Road: lit on the driving view, and takes any page back to it', (tester) async {
      _screen(tester, 1920, 1000);
      final settings = AppSettings();
      final state = _withDevice();
      // the app rebuilds the shell when the settings change (Details is one), as _shell does
      await tester.pumpWidget(MaterialApp(
        home: ListenableBuilder(
          listenable: settings,
          builder: (context, _) => AppShell(
            uiState: state,
            settings: settings,
            sendNavDestination: (_) async => true,
            mapTiles: false,
            placeSearch: (q, lat, lon) async => [],
          ),
        ),
      ));
      MenuRail rail() => tester.widget<MenuRail>(find.byType(MenuRail));
      expect(find.byKey(const ValueKey('roadIcon')), findsOneWidget);
      expect(rail().roadView, isTrue);
      expect(rail().active, isNull);

      await tester.tap(find.byKey(const ValueKey('menu_navigate')));
      await tester.pump();
      expect(find.byKey(const ValueKey('navigateView')), findsOneWidget);
      expect(rail().roadView, isFalse);
      expect(rail().active, MenuItem.navigate);

      await tester.tap(find.byKey(const ValueKey('menu_road')));
      await tester.pump();
      expect(find.byKey(const ValueKey('navigateView')), findsNothing);
      expect(rail().roadView, isTrue);
      expect(rail().active, isNull);

      // Details is the driving view too: Road stays lit with it, and comes back to it
      await tester.tap(find.byKey(const ValueKey('statusDetails')));
      await tester.pump();
      expect(rail().active, isNull);
      expect(rail().roadView, isTrue);
      await tester.tap(find.byKey(const ValueKey('menu_navigate')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('menu_road')));
      await tester.pump();
      expect(settings.detailsOpen, isTrue);
      expect(rail().roadView, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the menu fits the short head unit screens without scrolling', (tester) async {
      for (final (w, h) in const [(1208.0, 440.0), (944.0, 555.0), (1920.0, 720.0)]) {
        _screen(tester, w, h);
        await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
        final gallery = tester.getRect(find.byKey(const ValueKey('menu_gallery')));
        final exit = tester.getRect(find.byKey(const ValueKey('menu_exit')));
        expect(gallery.bottom, lessThanOrEqualTo(exit.top + 0.5), reason: '${w}x$h');
        expect(tester.takeException(), isNull, reason: '${w}x$h');
      }
    });

    testWidgets('the status bar has the clock and the comma\'s figures', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
      final bar = find.byKey(const ValueKey('statusBar'));
      expect(find.descendant(of: bar, matching: find.byType(ClockText)), findsOneWidget);
      for (final t in ['CPU', '61°C', 'MEM', '48%', 'DISK', '72%', 'WI-FI', 'POWER', '6.1 W', 'CALIB', '100%', 'GEAR', 'D']) {
        expect(find.descendant(of: bar, matching: find.text(t)), findsOneWidget, reason: t);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('connecting: the log in a panel the column wide, its copy button copies it all; the buttons side by side', (tester) async {
      _screen(tester, 430, 932);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final st = _withDevice()..isConnected = false;
      st.connectionLog.addAll(['[19:16:22] connecting to comma.local (camera: road)', '[19:16:24] connection failed: webrtcd returned 502']);
      await tester.pumpWidget(_shell(st, AppSettings(), onSetManualHost: (_) async {}));
      await tester.pump();
      final log = tester.getRect(find.byKey(const ValueKey('connectionLog')));
      final ip = tester.getRect(find.byKey(const ValueKey('connectSetIp')));
      final set = tester.getRect(find.byKey(const ValueKey('connectSettings')));
      expect(ip.top, set.top);  // side by side
      expect(ip.width, closeTo(set.width, 0.5));
      expect(ip.left, closeTo(log.left, 0.5));
      expect(set.right, closeTo(log.right, 0.5));
      expect(ip.height, greaterThanOrEqualTo(44));
      await tester.tap(find.byKey(const ValueKey('connectionLogCopy')));
      await tester.pump();
      expect(copied, '[19:16:22] connecting to comma.local (camera: road)\n[19:16:24] connection failed: webrtcd returned 502');
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('turning the status bar off gives its space to the camera, all but the Details switch', (tester) async {
      _screen(tester, 1920, 1000);
      final settings = AppSettings()..hiddenSections.add(DriveSection.statusBar);
      await tester.pumpWidget(_shell(_withDevice(), settings));
      expect(find.byKey(const ValueKey('statusBar')), findsNothing);
      final details = tester.getRect(find.byKey(const ValueKey('statusDetails')));
      expect(tester.getRect(find.byType(AugmentedRoadView)).bottom, details.top - 6);
      expect(details.bottom, 1000 - 6);
    });

    testWidgets('Settings in the menu opens Settings in the camera area; Done goes back', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
      await tester.tap(find.byKey(const ValueKey('menu_settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settingsPage')), findsOneWidget);
      expect(tester.widget<MenuRail>(find.byType(MenuRail)).active, MenuItem.settings);
      // beside the menu, above the status bar
      final page = tester.getRect(find.byKey(const ValueKey('settingsPage')));
      expect(page.left, tester.getRect(find.byType(MenuRail)).right);
      expect(page.bottom, tester.getRect(find.byKey(const ValueKey('statusBar'))).top);
      await tester.tap(find.byKey(const ValueKey('settingsDone')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settingsPage')), findsNothing);
      expect(tester.widget<MenuRail>(find.byType(MenuRail)).active, isNull);
    });

    testWidgets('Settings on the connecting screen opens the same page', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(UIState(), AppSettings()));
      await tester.tap(find.descendant(of: find.byType(AugmentedRoadView), matching: find.text('Settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settingsPage')), findsOneWidget);
      expect(tester.widget<MenuRail>(find.byType(MenuRail)).active, MenuItem.settings);
    });

    testWidgets('a section switched off in the settings disappears from the screen', (tester) async {
      _screen(tester, 1920, 1000);
      final settings = AppSettings();
      await tester.pumpWidget(_shell(_withDevice(), settings));
      expect(find.byType(EnhancedSteeringPills), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('menu_settings')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('section_steering')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('section_steering')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settingsDone')));
      await tester.pumpAndSettle();
      expect(settings.shows(DriveSection.steering), isFalse);
      expect(find.byType(EnhancedSteeringPills), findsNothing);
    });

    testWidgets('the keyboard covers the bottom of the screen: nothing shrinks, Navigate goes wide above it', (tester) async {
      _screen(tester, 1920, 1000);
      final settings = AppSettings()..mapboxToken = 'pk.test.token';
      await tester.pumpWidget(MaterialApp(
        home: AppShell(
          uiState: _withDevice(),
          settings: settings,
          sendNavDestination: (_) async => true,
          mapTiles: false,
          placeSearch: (q, lat, lon) async => [],
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('menu_navigate')));
      await tester.pump();
      final rail = tester.getRect(find.byType(MenuRail));
      final logo = tester.getRect(find.byKey(const ValueKey('menuLogo')));
      tester.view.viewInsets = const FakeViewPadding(bottom: 450);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      expect(tester.getRect(find.byType(MenuRail)), rail);
      expect(tester.getRect(find.byKey(const ValueKey('menuLogo'))), logo);
      expect(find.byKey(const ValueKey('navSearchWide')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a place shared from Google Maps opens Navigate and goes to the comma', (tester) async {
      _screen(tester, 1920, 1000);
      final shared = SharedPlaces();
      final sent = <(double, double)?>[];
      await tester.pumpWidget(MaterialApp(
        home: AppShell(
          uiState: _withDevice(),
          settings: AppSettings(),
          mapTiles: false,
          sharedPlaces: shared,
          sendNavDestination: (d) async {
            sent.add(d);
            return true;
          },
          resolveShared: (text) async => const SharedResolution.exact(Place(name: 'Shared Cafe', address: '1 Main St', lat: 49.28, lon: -123.12)),
        ),
      ));
      expect(find.byKey(const ValueKey('navigateView')), findsNothing);
      shared.add('Shared Cafe\nhttps://maps.app.goo.gl/x');
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('navigateView')), findsOneWidget);
      expect(tester.widget<MenuRail>(find.byType(MenuRail)).active, MenuItem.navigate);
      expect(sent, [(49.28, -123.12)]);
      expect(find.byKey(const ValueKey('navRouteCard')), findsOneWidget);
      expect(shared.take(), isNull);  // taken
    });

    testWidgets('a share that came in before the screen was up is opened when it is', (tester) async {
      _screen(tester, 1920, 1000);
      final shared = SharedPlaces()..add('https://maps.app.goo.gl/x');
      final sent = <(double, double)?>[];
      await tester.pumpWidget(MaterialApp(
        home: AppShell(
          uiState: _withDevice(),
          settings: AppSettings(),
          mapTiles: false,
          sharedPlaces: shared,
          sendNavDestination: (d) async {
            sent.add(d);
            return true;
          },
          resolveShared: (text) async => const SharedResolution.exact(Place(name: 'Shared Cafe', address: '', lat: 49.28, lon: -123.12)),
        ),
      ));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(sent, [(49.28, -123.12)]);
    });

    testWidgets('Navigate without a Mapbox token: Add token opens Settings at Navigation', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(MaterialApp(
        home: AppShell(uiState: _withDevice(), settings: AppSettings(), sendNavDestination: (_) async => true, mapTiles: false),
      ));
      await tester.tap(find.byKey(const ValueKey('menu_navigate')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('navAddKey')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settingsPage')), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsBody_navigation')), findsOneWidget);
      expect(find.byKey(const ValueKey('mapKeyAdd')), findsOneWidget);
    });

    testWidgets('Navigate without a connection to send to says so', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
      await tester.tap(find.byKey(const ValueKey('menu_navigate')));
      await tester.pump();
      expect(find.text('Navigate is not available'), findsOneWidget);
    });

    group('Record and Gallery', () {
      testWidgets('connected the first time: the explainer, then the buffer; Record runs a clip', (tester) async {
        _screen(tester, 1920, 1000);
        final settings = AppSettings();
        final st = _withDevice()..isConnected = true;
        final platform = FakeRecorderPlatform(dir: null);
        final recorder = Recorder(platform: platform, settings: settings, uiState: st);
        await tester.pumpWidget(_shell(st, settings, recorder: recorder));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('recordExplainer')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('explainerContinue')));
        await tester.pumpAndSettle();
        expect(settings.recordExplained, isTrue);
        expect(platform.calls, contains('start'));
        // the crop is everything right of the menu
        expect(platform.crop, const Rect.fromLTWH(menuRailWidth, 0, 1920 - menuRailWidth, 1000));
        expect(find.text('last 1:00'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('menu_record')));
        await tester.pump();
        await tester.pump();
        expect(recorder.recording, isTrue);
        expect(find.text('of 5:00'), findsOneWidget);
        expect(find.byKey(const ValueKey('recordTime')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        recorder.dispose();
      });

      testWidgets('Not now: no buffer, and Record asks again', (tester) async {
        _screen(tester, 1920, 1000);
        final settings = AppSettings();
        final st = _withDevice()..isConnected = true;
        final platform = FakeRecorderPlatform(dir: null);
        final recorder = Recorder(platform: platform, settings: settings, uiState: st);
        await tester.pumpWidget(_shell(st, settings, recorder: recorder));
        await tester.pump();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('explainerNotNow')));
        await tester.pumpAndSettle();
        expect(platform.calls, isEmpty);
        await tester.tap(find.byKey(const ValueKey('menu_record')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('recordExplainer')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        recorder.dispose();
      });

      testWidgets('Gallery takes the camera area and pauses the recording; tapping it again goes back', (tester) async {
        _screen(tester, 1920, 1000);
        final settings = AppSettings()..recordExplained = true;
        final st = _withDevice()..isConnected = true;
        final platform = FakeRecorderPlatform(dir: null);
        final recorder = Recorder(platform: platform, settings: settings, uiState: st);
        await tester.pumpWidget(_shell(st, settings, recorder: recorder));
        await tester.pumpAndSettle();
        expect(recorder.state, RecordState.buffering);
        await tester.tap(find.byKey(const ValueKey('menu_gallery')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('galleryView')), findsOneWidget);
        expect(platform.paused, isTrue);
        expect(platform.pauseReason, 'Gallery open');
        expect(find.byKey(const ValueKey('statusBar')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('menu_gallery')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('galleryView')), findsNothing);
        expect(platform.paused, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        recorder.dispose();
      });

      testWidgets('Navigate takes the camera area, is highlighted, pauses recording; Start goes back', (tester) async {
        _screen(tester, 1920, 1000);
        final settings = AppSettings()..recordExplained = true;
        final st = _withDevice()..isConnected = true;
        final platform = FakeRecorderPlatform(dir: null);
        final recorder = Recorder(platform: platform, settings: settings, uiState: st);
        await tester.pumpWidget(MaterialApp(
          home: ListenableBuilder(
            listenable: settings,
            builder: (context, _) => AppShell(
              uiState: st,
              settings: settings,
              recorder: recorder,
              sendNavDestination: (_) async => true,
            ),
          ),
        ));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu_navigate')));
        await tester.pump();
        expect(find.byKey(const ValueKey('navigateView')), findsOneWidget);
        expect(tester.widget<MenuRail>(find.byType(MenuRail)).active, MenuItem.navigate);
        expect(platform.paused, isTrue);
        expect(platform.pauseReason, 'Navigate open');
        // the Gallery replaces it
        await tester.tap(find.byKey(const ValueKey('menu_gallery')));
        await tester.pump();
        expect(find.byKey(const ValueKey('navigateView')), findsNothing);
        expect(find.byKey(const ValueKey('galleryView')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('menu_gallery')));
        await tester.pump();
        expect(platform.paused, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        recorder.dispose();
      });

      testWidgets('Settings pauses the recording too, and says so in the clip; Record goes back to the camera', (tester) async {
        _screen(tester, 1920, 1000);
        final settings = AppSettings()..recordExplained = true;
        final st = _withDevice()..isConnected = true;
        final platform = FakeRecorderPlatform(dir: null);
        final recorder = Recorder(platform: platform, settings: settings, uiState: st);
        await tester.pumpWidget(_shell(st, settings, recorder: recorder));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu_settings')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settingsPage')), findsOneWidget);
        expect(platform.paused, isTrue);
        expect(platform.pauseReason, 'Settings open');
        await tester.tap(find.byKey(const ValueKey('menu_record')));
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('settingsPage')), findsNothing);
        expect(platform.paused, isFalse);
        expect(recorder.recording, isTrue);
        expect(find.byKey(const ValueKey('recordPaused')), findsNothing);
        expect(find.text('of 5:00'), findsOneWidget);
        // a page opened mid-clip: the rail says the clip is paused, under its time
        await tester.tap(find.byKey(const ValueKey('menu_settings')));
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('recordPaused')), findsOneWidget);
        expect(find.text('paused'), findsOneWidget);
        expect(find.text('of 5:00'), findsNothing);
        expect(find.byKey(const ValueKey('recordTime')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('settingsDone')));
        await tester.pump();
        expect(find.byKey(const ValueKey('recordPaused')), findsNothing);
        await tester.pumpWidget(const SizedBox());
        recorder.dispose();
      });

      testWidgets('without a recorder Record says so', (tester) async {
        _screen(tester, 1920, 1000);
        await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
        await tester.tap(find.byKey(const ValueKey('menu_record')));
        await tester.pump();
        expect(find.text('Recording is not available'), findsOneWidget);
      });
    });

    testWidgets('Exit asks first, and Cancel stays', (tester) async {
      _screen(tester, 1920, 1000);
      var exits = 0;
      await tester.pumpWidget(_shell(_withDevice(), AppSettings(), onExit: () => exits++));
      await tester.tap(find.byKey(const ValueKey('menu_exit')));
      await tester.pumpAndSettle();
      expect(find.text('Exit RiView?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('exitCancel')));
      await tester.pumpAndSettle();
      expect(exits, 0);
      await tester.tap(find.byKey(const ValueKey('menu_exit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('exitConfirm')));
      await tester.pumpAndSettle();
      expect(exits, 1);
    });

    testWidgets('lays out on every head unit shape without errors', (tester) async {
      for (final (w, h) in const [(1920.0, 1000.0), (1920.0, 1080.0), (1920.0, 720.0), (1280.0, 480.0), (1024.0, 600.0)]) {
        _screen(tester, w, h);
        await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
        expect(tester.takeException(), isNull, reason: '${w}x$h');
      }
    });

      testWidgets('one Details switch at most, on Road only, never in the menu: every screen, page and status setting', (tester) async {
      for (final (w, h) in const [(1920.0, 1000.0), (1280.0, 480.0), (944.0, 555.0), (393.0, 852.0), (852.0, 393.0), (669.0, 951.0), (951.0, 669.0)]) {
        for (final status in [true, false]) {
          _screen(tester, w, h);
          final settings = AppSettings();
          await settings.setShows(DriveSection.statusBar, status);
          await tester.pumpWidget(_shell(_withDevice()..isConnected = true, settings));
          await tester.pumpAndSettle();
          final at = '${w}x$h status $status';
          expect(find.byKey(const ValueKey('statusDetails')), findsOneWidget, reason: 'road $at');
          expect(find.textContaining('Details'), findsOneWidget, reason: 'road $at');
          await tester.tap(find.byKey(const ValueKey('menu_settings')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('statusDetails')).hitTestable(), findsNothing, reason: 'settings $at');
          await tester.tap(find.byKey(const ValueKey('menu_road')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('statusDetails')), findsOneWidget, reason: 'back $at');
        }
      }
      expect(tester.takeException(), isNull);
    });

  group('phone', () {
      testWidgets('upright: header, camera, the figures as a grid, the Details row, the menu along the bottom; one 16 pt margin', (tester) async {
        _screen(tester, 393, 852);
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, AppSettings()));
        final header = tester.getRect(find.byKey(const ValueKey('phoneHeader')));
        final camera = tester.getRect(find.byType(AugmentedRoadView));
        final grid = tester.getRect(find.byKey(const ValueKey('statusBar')));
        final details = tester.getRect(find.byKey(const ValueKey('statusDetails')));
        final rail = tester.getRect(find.byKey(const ValueKey('menuRail')));
        expect(header.top, 0);
        expect(find.byKey(const ValueKey('headerLogo')), findsOneWidget);
        expect(find.text('Connected'), findsOneWidget);
        expect(tester.getRect(find.byKey(const ValueKey('headerLogo'))).left, 16);
        for (final r in [camera, grid, details]) {
          expect(r.left, 16);
          expect(r.right, 393 - 16);
        }
        expect(camera.top, greaterThan(header.bottom));
        expect(grid.top, greaterThan(camera.bottom));
        expect(details.top, greaterThan(grid.bottom));
        expect(details.height, greaterThanOrEqualTo(44));
        expect(find.byKey(const ValueKey('detailsView')), findsNothing);
        expect(rail.bottom, closeTo(852, 0.5));
        expect(rail.width, 393);
        expect(find.byKey(const ValueKey('menu_exit')), findsNothing);
        // every tab at least 44 points each way
        for (final i in MenuItem.values.where((i) => i != MenuItem.exit)) {
          final tab = tester.getRect(find.byKey(ValueKey('menu_${i.name}')));
          expect(tab.width, greaterThanOrEqualTo(44), reason: i.name);
          expect(tab.height, greaterThanOrEqualTo(44), reason: i.name);
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('upright: closed, the camera takes the cards\' room (up to 4:3) and the page fills the phone; Details opens the cards under its row', (tester) async {
        _screen(tester, 430, 932);
        final settings = AppSettings();
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, settings));
        final rail = tester.getRect(find.byKey(const ValueKey('menuRail')));
        final camera = tester.getRect(find.byType(AugmentedRoadView));
        final button = tester.getRect(find.byKey(const ValueKey('statusDetails')));
        // closed: the camera grows from 16:9 to 4:3, and the gaps share whatever room is left, so
        // there is no dead space above the menu
        expect(camera.width, 430 - 32);
        expect(camera.height, closeTo(camera.width * 3 / 4, 0.01));
        expect(find.byKey(const ValueKey('detailsView')), findsNothing);
        final gap = tester.getRect(find.byKey(const ValueKey('statusBar'))).top - camera.bottom;
        expect(gap, greaterThan(12));
        expect(rail.top - button.bottom, closeTo(gap, 5)); // the gaps, 12/12/8 plus the same share each

        await tester.tap(find.byKey(const ValueKey('statusDetails')));
        await tester.pumpAndSettle();
        expect(settings.detailsOpen, isTrue);
        final cards = tester.getRect(find.byKey(const ValueKey('detailsView')));
        expect(cards.top, greaterThan(tester.getRect(find.byKey(const ValueKey('statusDetails'))).bottom));
        // the camera gives up the room the cards need, never under 16:9
        final openCamera = tester.getRect(find.byType(AugmentedRoadView));
        expect(openCamera.height, lessThanOrEqualTo(camera.height));
        expect(openCamera.height, greaterThanOrEqualTo(openCamera.width * 9 / 16 - 0.01));
        // all four cards, above the menu without scrolling, on a standard iPhone
        for (final t in ['STEERING', 'SPEED', 'LEAD', 'DRIVER']) {
          final card = tester.getRect(find.byKey(ValueKey('detailsCard_$t')));
          expect(card.bottom, lessThanOrEqualTo(rail.top), reason: t);
        }
        await tester.tap(find.byKey(const ValueKey('statusDetails')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('detailsView')), findsNothing);
        expect(tester.getRect(find.byType(AugmentedRoadView)), camera);
        expect(tester.takeException(), isNull);
      });

      testWidgets('upright Navigate: the search above the map, on the 16 pt margin; places wrap; 44 pt targets', (tester) async {
        _screen(tester, 393, 852);
        final settings = AppSettings();
        await settings.setNavHome(const Place(name: 'Home base', address: '1 Main St', lat: 33.7, lon: -117.8));
        await tester.pumpWidget(MaterialApp(
          home: AppShell(
            uiState: _withDevice()..isConnected = true,
            settings: settings,
            mapTiles: false,
            sendNavDestination: (_) async => true,
            placeSearch: (q, lat, lon) async => const [Place(name: 'Found', address: '2 Main St', lat: 33.71, lon: -117.81)],
          ),
        ));
        await tester.tap(find.byKey(const ValueKey('menu_navigate')));
        await tester.pumpAndSettle();
        final map = tester.getRect(find.byType(NavMap));
        final panel = tester.getRect(find.byKey(const ValueKey('navSearchPanel')));
        expect(map.left, 16);
        expect(panel.left, 16);
        expect(panel.right, 393 - 16);
        expect(map.top, greaterThan(panel.bottom));
        // the map takes the rest of the page
        expect(map.bottom, closeTo(tester.getRect(find.byKey(const ValueKey('menuRail'))).top - 16, 0.5));
        // results drop over the top of the map
        expect(find.byKey(const ValueKey('navResultsDrop')), findsNothing);
        await tester.enterText(find.byKey(const ValueKey('navSearchField')), 'found');
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        final drop = tester.getRect(find.byKey(const ValueKey('navResultsDrop')));
        expect(drop.top, map.top);
        expect(find.byKey(const ValueKey('navResult_Found')), findsOneWidget);
        expect(find.byType(Wrap), findsWidgets);
        final chip = tester.getRect(find.byKey(const ValueKey('navChip_Home base')));
        expect(chip.height, greaterThanOrEqualTo(44));
        final recentre = tester.getRect(find.byKey(const ValueKey('navRecentre')));
        expect(recentre.height, greaterThanOrEqualTo(44));
        await tester.tap(find.byKey(const ValueKey('navChip_Home base')));
        await tester.pumpAndSettle();
        final card = tester.getRect(find.byKey(const ValueKey('navRouteCard')));
        expect(card.left, 16);
        expect(card.right, 393 - 16);
        expect(tester.getRect(find.byKey(const ValueKey('navStart'))).height, greaterThanOrEqualTo(44));
        expect(tester.getRect(find.byType(NavMap)).bottom, lessThan(card.top));
        expect(tester.takeException(), isNull);
      });

      testWidgets('upright Navigate without a Mapbox token: the whole page asks for one, its button at the bottom', (tester) async {
        _screen(tester, 393, 852);
        await tester.pumpWidget(MaterialApp(
          home: AppShell(uiState: _withDevice()..isConnected = true, settings: AppSettings(), mapTiles: false, sendNavDestination: (_) async => true),
        ));
        await tester.tap(find.byKey(const ValueKey('menu_navigate')));
        await tester.pumpAndSettle();
        final card = tester.getRect(find.byKey(const ValueKey('navNoKeyCard')));
        final rail = tester.getRect(find.byKey(const ValueKey('menuRail')));
        expect(card.left, 16);
        expect(card.right, 393 - 16);
        expect(card.bottom, closeTo(rail.top - 16, 0.5));
        expect(find.byType(NavMap), findsNothing);
        final button = tester.getRect(find.byKey(const ValueKey('navAddKey')));
        expect(button.bottom, greaterThan(card.bottom - 60));
        await tester.tap(find.byKey(const ValueKey('navAddKey')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settingsPage')), findsOneWidget);
      });

      testWidgets('sideways with the status hidden, Details is still a button under the camera', (tester) async {
        _screen(tester, 852, 393);
        final settings = AppSettings();
        await settings.setShows(DriveSection.statusBar, false);
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, settings));
        expect(find.byKey(const ValueKey('statusBar')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('statusDetails')));
        await tester.pumpAndSettle();
        expect(settings.detailsOpen, isTrue);
        expect(tester.takeException(), isNull);
      });

      testWidgets('upright with the status hidden, Details is still a button under the camera', (tester) async {
        _screen(tester, 393, 852);
        final settings = AppSettings();
        await settings.setShows(DriveSection.statusBar, false);
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, settings));
        await tester.tap(find.byKey(const ValueKey('statusDetails')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('detailsView')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('sideways, Details is a switch first on the left of the status bar', (tester) async {
        _screen(tester, 852, 393);
        final settings = AppSettings();
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, settings));
        final toggle = tester.getRect(find.byKey(const ValueKey('statusDetails')));
        final bar = tester.getRect(find.byKey(const ValueKey('statusBar')));
        expect(toggle.height, greaterThanOrEqualTo(44));
        expect(toggle.left - bar.left, lessThan(40));
        await tester.tap(find.byKey(const ValueKey('statusDetails')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('detailsView')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('statusDetails')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('detailsView')), findsNothing);
      });

      testWidgets('sideways, the status bar is under Road and Navigate only; Details is on Road only', (tester) async {
        _screen(tester, 852, 393);
        final settings = AppSettings();
        await tester.pumpWidget(MaterialApp(
          home: ListenableBuilder(
            listenable: settings,
            builder: (context, _) => AppShell(
              uiState: _withDevice()..isConnected = true,
              settings: settings,
              sendNavDestination: (_) async => true,
              mapTiles: false,
              placeSearch: (q, lat, lon) async => [],
            ),
          ),
        ));
        // (Gallery needs a recorder, which this shell has not; it takes the same path)
        await tester.tap(find.byKey(const ValueKey('menu_settings')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settingsPage')), findsOneWidget);
        expect(find.byKey(const ValueKey('statusBar')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('menu_road')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('statusDetails')), findsOneWidget);
        // Road and Navigate: the camera and the map, and the bar, in the same place (no shift);
        // on Navigate the Details spot is kept, empty
        final camera = tester.getRect(find.byKey(const ValueKey('roadArea')));
        final bar = tester.getRect(find.byKey(const ValueKey('statusBar')));
        final clock = tester.getRect(find.byKey(const ValueKey('statusBarClock')));
        await tester.tap(find.byKey(const ValueKey('menu_navigate')));
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(const ValueKey('navigateView'))), camera);
        expect(tester.getRect(find.byKey(const ValueKey('statusBar'))), bar);
        expect(tester.getRect(find.byKey(const ValueKey('statusBarClock'))), clock);
        expect(find.byKey(const ValueKey('statusDetails')).hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('upright pages get the whole height between the header and the menu', (tester) async {
        _screen(tester, 393, 852);
        await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
        await tester.tap(find.byKey(const ValueKey('menu_settings')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('statusBar')), findsNothing);
        expect(tester.getRect(find.byKey(const ValueKey('settingsPage'))).bottom,
            closeTo(tester.getRect(find.byKey(const ValueKey('menuRail'))).top, 0.5));
      });

      testWidgets('sideways with no notch on the right (a foldable), a 16 pt margin there', (tester) async {
        _screen(tester, 951, 669);
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, AppSettings()));
        expect(tester.getRect(find.byKey(const ValueKey('roadArea'))).right, 951 - 16);
        expect(tester.getRect(find.byKey(const ValueKey('statusBar'))).right, 951 - 16);
      });

      testWidgets('sideways: the menu column without Exit', (tester) async {
        _screen(tester, 852, 393);
        await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
        expect(tester.getRect(find.byKey(const ValueKey('menuRail'))).left, 0);
        expect(find.byKey(const ValueKey('menu_exit')), findsNothing);
        expect(find.byKey(const ValueKey('menuLogo')), findsOneWidget);
        for (final i in MenuItem.values.where((i) => i != MenuItem.exit)) {
          final tab = tester.getRect(find.byKey(ValueKey('menu_${i.name}')));
          expect(tab.height, greaterThanOrEqualTo(44), reason: i.name);
          expect(tab.bottom, lessThanOrEqualTo(393), reason: i.name);  // no scrolling to reach it
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('every page lays out either way up', (tester) async {
        for (final (w, h) in const [(393.0, 852.0), (852.0, 393.0)]) {
          _screen(tester, w, h);
          final settings = AppSettings()..recordExplained = true;
          final st = _withDevice()..isConnected = true;
          final recorder = Recorder(platform: FakeRecorderPlatform(dir: null), settings: settings, uiState: st);
          await tester.pumpWidget(_shell(st, settings, recorder: recorder));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('statusDetails')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('detailsView')), findsOneWidget, reason: '${w}x$h');
          expect(tester.takeException(), isNull, reason: 'details ${w}x$h');
          for (final item in [MenuItem.gallery, MenuItem.settings]) {
            await tester.tap(find.byKey(ValueKey('menu_${item.name}')));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: '${item.name} ${w}x$h');
          }
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('upright Settings: the list, then one page with a way back', (tester) async {
        _screen(tester, 393, 852);
        await tester.pumpWidget(_shell(_withDevice(), AppSettings()));
        await tester.tap(find.byKey(const ValueKey('menu_settings')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settingsCat_display')), findsOneWidget);
        expect(find.byKey(const ValueKey('settingsBack')), findsNothing);
        // iOS grouped rows: on the 16 pt margin, 52 pt tall, each with a chevron
        for (final c in SettingsCategory.values) {
          final row = tester.getRect(find.byKey(ValueKey('settingsCat_${c.name}')));
          expect(row.left, 16, reason: c.name);
          expect(row.right, 393 - 16, reason: c.name);
          expect(row.height, greaterThanOrEqualTo(51.9), reason: c.name);
        }
        expect(find.byIcon(Icons.chevron_right), findsNWidgets(SettingsCategory.values.length));
        await tester.tap(find.byKey(const ValueKey('settingsCat_display')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settingsCat_display')), findsNothing);
        expect(tester.getRect(find.byKey(const ValueKey('settingsBack'))).height, greaterThanOrEqualTo(44));
        expect(tester.getRect(find.byKey(const ValueKey('settingsDone'))).height, greaterThanOrEqualTo(44));
        await tester.tap(find.byKey(const ValueKey('settingsBack')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settingsCat_display')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('a tap on the driving view shows the camera alone; another brings the menu back', (tester) async {
        _screen(tester, 852, 393);
        await tester.pumpWidget(_shell(_withDevice()..isConnected = true, AppSettings()));
        await tester.tap(find.byKey(const ValueKey('roadArea')));
        await tester.pump();
        expect(find.byKey(const ValueKey('menuRail')), findsNothing);
        expect(find.byKey(const ValueKey('statusBar')), findsNothing);
        expect(tester.getRect(find.byType(AugmentedRoadView)).width, 852);
        await tester.tap(find.byKey(const ValueKey('roadArea')));
        await tester.pump();
        expect(find.byKey(const ValueKey('menuRail')), findsOneWidget);
        expect(find.byKey(const ValueKey('statusBar')), findsOneWidget);
      });
    });

    testWidgets('connecting: the camera view says so, the menu and status bar stay', (tester) async {
      _screen(tester, 1920, 1000);
      await tester.pumpWidget(_shell(UIState(), AppSettings()));
      expect(find.text('Connecting…'), findsOneWidget);
      expect(find.byKey(const ValueKey('menuRail')), findsOneWidget);
      expect(find.byKey(const ValueKey('statusBar')), findsOneWidget);
    });
  });

  // green exactly while the Details panels are on screen, on every kind of screen
  for (final (name, w, h) in const [('head unit', 1280.0, 720.0), ('phone sideways', 852.0, 393.0), ('phone upright', 393.0, 852.0)]) {
    testWidgets('Details button is green only while the panels show: $name', (tester) async {
      _screen(tester, w, h);
      final st = _withDevice()..isConnected = true;
      await tester.pumpWidget(_shell(st, AppSettings()));
      await tester.pump();
      bool lit() {
        final b = find.byType(DetailsButton).hitTestable();
        return b.evaluate().isNotEmpty ? tester.widget<DetailsButton>(b.first).on : tester.widget<DetailsRow>(find.byType(DetailsRow)).on;
      }
      final panels = find.byKey(const ValueKey('detailsView'));

      expect(panels, findsNothing);
      expect(lit(), isFalse);
      await tester.tap(find.byKey(const ValueKey('statusDetails')).hitTestable().first);
      await tester.pump();
      expect(panels, findsOneWidget);
      expect(lit(), isTrue);
      await tester.tap(find.byKey(const ValueKey('statusDetails')).hitTestable().first);
      await tester.pump();
      expect(panels, findsNothing);
      expect(lit(), isFalse);
    });
  }
}
