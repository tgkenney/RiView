// Settings, as a page in the camera area like the Gallery (Gerry 2026-11-05: idea A, mockups
// opview-mici/preview/settings2/S1-S6). Categories down the left, a fixed header with Done:
//   Driving view    a picture of the screen to tap parts on and off, the same as switches, the
//                   speed limit sign
//   Display         brightness, clock, keep the screen on
//   Recording       Keep the last, storage limit, what is stored, delete unstarred clips
//   Navigation      the driver's Mapbox token, the comma's navigation and GPS, Home / Work, recent
//                   places, map style
//   Comma device    the connection, the comma's own settings (read only), camera, reconnect
//   Updates & about in-app updates, version, licences
// Sizes are in the redesign mockup's pixels (1920x1000), scaled by `unit`

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:opview/selfdrive/ui/navigate/navigate_view.dart' show askPlaceName;
import 'package:opview/selfdrive/ui/shell/app_shell.dart' show isPhoneScreen;
import 'package:opview/selfdrive/ui/shell/menu_rail.dart' show formatRecordingTime;
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/app_settings.dart';
import 'package:opview/services/nav/mapbox.dart';
import 'package:opview/services/nav/places.dart';
import 'package:opview/services/nav/shared_place.dart';
import 'package:opview/services/platform_info.dart';
import 'package:opview/services/recorder/clip_store.dart';
import 'package:opview/services/recorder/recorder.dart';
import 'package:opview/services/updater.dart';

enum SettingsCategory { drivingView, display, recording, navigation, comma, about }

String settingsCategoryLabel(SettingsCategory c) => switch (c) {
      SettingsCategory.drivingView => 'Driving view',
      SettingsCategory.display => 'Display',
      SettingsCategory.recording => 'Recording',
      SettingsCategory.navigation => 'Navigation',
      SettingsCategory.comma => 'Comma device',
      SettingsCategory.about => 'Updates & about',
    };

IconData _categoryIcon(SettingsCategory c) => switch (c) {
      SettingsCategory.drivingView => Icons.desktop_windows_outlined,
      SettingsCategory.display => Icons.wb_sunny_outlined,
      SettingsCategory.recording => Icons.radio_button_checked,
      SettingsCategory.navigation => Icons.navigation_outlined,
      SettingsCategory.comma => Icons.memory,
      SettingsCategory.about => Icons.info_outline,
    };

/// the Driving view switches, grouped by where they sit on the screen
const drivingViewGroups = <(String, List<DriveSection?>)>[
  // null is the speed limit sign (Settings' speed limit choice, not a section)
  ('TOP', [DriveSection.speed, null, DriveSection.roadName, DriveSection.driver, DriveSection.confidence]),
  ('BOTTOM', [DriveSection.steering, DriveSection.lead, DriveSection.torque, DriveSection.statusBar]),
  ('WHILE NAVIGATING', [DriveSection.turnBanner, DriveSection.miniMap, DriveSection.turnArrows]),
];

const _bg = Color(0xFF0E0F10);  // the app's own background (shellBarColor): no frame at the rounded corners
const _card = Color(0xFF17181A);
const _label = Color(0xFF8C8C8C);
const _value = Color(0xFFBFBFBF);
const _green = Color(0xFF3ADB6D);
const _blue = Color(0xFF3D8BFF);
const _amber = Color(0xFFFFB020);

class SettingsPage extends StatefulWidget {
  final AppSettings settings;
  final UIState uiState;
  final double unit;
  final VoidCallback onDone;
  final Recorder? recorder;
  final Updater updater;

  /// the comma's address and whether it was typed in; [onChangeHost] asks for a new one
  final String? host;
  final bool hostIsManual;
  final VoidCallback? onChangeHost;
  final VoidCallback? onReconnect;

  /// tries a Mapbox token before it is saved: null when it works, otherwise why not (a real
  /// request to Mapbox unless replaced, in tests)
  final Future<String?> Function(String key)? checkMapKey;

  /// finds places for "Add place…" (an address, a name, or a Google Maps link); Mapbox and
  /// Google unless replaced, in tests
  final Future<List<Place>> Function(String query)? findPlaces;

  /// this build's name, under the categories
  final String? build;

  final SettingsCategory initial;

  const SettingsPage({
    super.key,
    required this.settings,
    required this.uiState,
    required this.unit,
    required this.onDone,
    required this.updater,
    this.recorder,
    this.host,
    this.hostIsManual = false,
    this.onChangeHost,
    this.onReconnect,
    this.checkMapKey,
    this.findPlaces,
    this.build,
    this.initial = SettingsCategory.drivingView,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late SettingsCategory _cat = widget.initial;

  // too narrow for the list beside the page (a phone held upright): one at a time. Settings
  // from the menu starts on the list; opened at a page (Add token), on that page
  late bool _listShown = widget.initial == SettingsCategory.drivingView;

  // what the Recording page shows about the clips, read when it opens
  List<Clip>? _clips;

  double get u => widget.unit;

  /// a phone (too narrow for the list beside the page): iOS spacing, 44 pt targets (set in build)
  bool _narrow = false;

  /// a phone either way up: 44 pt targets and the 16 pt margin, also sideways beside the list (set in build)
  bool _phone = false;

  /// a size: the mockup's [px] scaled on a head unit, [pt] on a phone (the house type scale and
  /// 4/8 pt spacing, so phones and foldables read the same at any width)
  double _ph(double px, double pt) => _phone ? pt : px * u;

  AppSettings get s => widget.settings;
  UIState get st => widget.uiState;

  @override
  void initState() {
    super.initState();
    if (_cat == SettingsCategory.recording) _loadClips();
  }

  Future<void> _loadClips() async {
    final store = await widget.recorder?.store();
    final clips = store == null ? <Clip>[] : await store.list();
    if (mounted) setState(() => _clips = clips);
  }

  void _open(SettingsCategory c) {
    setState(() {
      _cat = c;
      _listShown = false;
    });
    if (c == SettingsCategory.recording) _loadClips();
  }

  @override
  Widget build(BuildContext context) {
    // follows the settings, the updater (the update card's progress), and the comma on the
    // pages that show its readouts
    final readsComma = _cat == SettingsCategory.comma || _cat == SettingsCategory.navigation;
    return ListenableBuilder(
      listenable: Listenable.merge(
          [s, widget.updater, if (widget.recorder != null) widget.recorder!, if (readsComma) st]),
      builder: (context, _) => Container(
        key: const ValueKey('settingsPage'),
        color: _bg,
        child: LayoutBuilder(builder: (context, c) {
          _narrow = c.maxWidth < 1300 * u;
          _phone = isPhoneScreen(MediaQuery.sizeOf(context));
          if (!_narrow) {
            return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_categories(), Expanded(child: _page())]);
          }
          return _listShown ? _list() : _page(onBack: () => setState(() => _listShown = true));
        }),
      ),
    );
  }

  /// the open category: its name, Done, and what it holds; [onBack] adds a way back to the list
  Widget _page({VoidCallback? onBack}) {
    return Padding(
      padding: _narrow ? const EdgeInsets.fromLTRB(4, 8, 16, 0) : _phone ? const EdgeInsets.fromLTRB(16, 12, 16, 0) : EdgeInsets.fromLTRB((onBack == null ? 30 : 14) * u, 26 * u, 30 * u, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (onBack != null)
            IconButton(
              key: const ValueKey('settingsBack'),
              onPressed: onBack,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              icon: Icon(Icons.arrow_back_ios_new, color: Colors.white, size: _narrow ? 22 : 30 * u),
            ),
          Expanded(
            child: Text(settingsCategoryLabel(_cat),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontSize: _ph(32, 22), fontWeight: FontWeight.bold, height: 1.0)),
          ),
          _button('Done', widget.onDone, primary: true, key: 'settingsDone'),
        ]),
        SizedBox(height: _ph(18, 16)),
        Expanded(
          child: SingleChildScrollView(
            key: ValueKey('settingsBody_${_cat.name}'),
            // on a phone the cards line up with the title, on the screen's 16 pt margin
            padding: _narrow ? const EdgeInsets.fromLTRB(12, 0, 0, 16) : _phone ? const EdgeInsets.only(bottom: 16) : EdgeInsets.only(bottom: 26 * u),
            child: _body(),
          ),
        ),
      ]),
    );
  }

  /// a phone: the categories as an iOS grouped list, each a 52 pt row with its icon and a
  /// chevron, on the screen's 16 pt margin
  Widget _list() {
    final updateWaiting = widget.updater.status == UpdateStatus.available;
    final rows = <Widget>[
      for (final c in SettingsCategory.values)
        InkWell(
          key: ValueKey('settingsCat_${c.name}'),
          onTap: () => _open(c),
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              // the same icons as the list beside the page (sideways, head units)
              SizedBox(width: 30, child: Icon(_categoryIcon(c), color: const Color(0xFF9A9A9A), size: 24)),
              const SizedBox(width: 14),
              Expanded(
                child: Text(settingsCategoryLabel(c),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, height: 1.2)),
              ),
              if (c == SettingsCategory.about && updateWaiting) ...[
                Container(
                  key: const ValueKey('settingsUpdateDot'),
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(color: _amber, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
              ],
              const Icon(Icons.chevron_right, color: Color(0xFF6E6E6E), size: 22),
            ]),
          ),
        ),
    ];
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(4, 0, 0, 16),
        child: Text('Settings', style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold, height: 1.0)),
      ),
      ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Material(
        color: const Color(0xFF16171A),
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            // hairlines between rows, from the label (as iOS insets them)
            if (i > 0) const Divider(height: 1, thickness: 1, indent: 58, color: Color(0x14FFFFFF)),
            rows[i],
          ],
        ]),
      )),
      if (widget.build != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 0, 0),
          child: Text('RiView · ${widget.build}', style: const TextStyle(color: Color(0xFF6E6E6E), fontSize: 13)),
        ),
    ]);
  }

  /// the list of categories; [width] null spans the page (alone on a narrow screen)
  Widget _categories({double? width = 360}) {
    final updateWaiting = widget.updater.status == UpdateStatus.available;
    return Container(
      width: width == null ? null : _ph(width, 208),  // a phone: room for "Updates & about" at 15 pt
      padding: EdgeInsets.fromLTRB(18 * u, 26 * u, 18 * u, 20 * u),
      decoration: const BoxDecoration(border: Border(right: BorderSide(color: Color(0x0FFFFFFF)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(10 * u, 0, 0, 18 * u),
          child: Text('Settings', style: TextStyle(color: Colors.white, fontSize: _ph(34, 22), fontWeight: FontWeight.bold, height: 1.0)),
        ),
        Expanded(
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final c in SettingsCategory.values)
                Padding(
                  padding: EdgeInsets.only(bottom: _phone ? 0 : 6 * u),
                  child: Material(
                    color: c == _cat ? const Color(0xFF2A2C30) : Colors.transparent,
                    borderRadius: BorderRadius.circular(16 * u),
                    child: InkWell(
                      key: ValueKey('settingsCat_${c.name}'),
                      borderRadius: BorderRadius.circular(16 * u),
                      onTap: () => _open(c),
                      child: Container(
                        constraints: BoxConstraints(minHeight: _phone ? 44 : 0),
                        padding: EdgeInsets.symmetric(horizontal: 18 * u, vertical: 16 * u),
                        child: Row(children: [
                          Icon(_categoryIcon(c), color: c == _cat ? Colors.white : const Color(0xFF9A9A9A), size: _ph(32, 22)),
                          SizedBox(width: _ph(16, 12)),
                          Expanded(
                            child: Text(settingsCategoryLabel(c),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: c == _cat ? Colors.white : _value,
                                  fontSize: _ph(24, 15),
                                  fontWeight: c == _cat ? (_phone ? FontWeight.w600 : FontWeight.bold) : (_phone ? FontWeight.w400 : FontWeight.w500),
                                  height: 1.0,
                                )),
                          ),
                          if (c == SettingsCategory.about && updateWaiting)
                            Container(
                              key: const ValueKey('settingsUpdateDot'),
                              width: 12 * u,
                              height: 12 * u,
                              decoration: const BoxDecoration(color: _amber, shape: BoxShape.circle),
                            ),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        if (widget.build != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 12 * u),
            child: Text('RiView · ${widget.build}', style: TextStyle(color: const Color(0xFF6E6E6E), fontSize: _ph(17, 13))),
          ),
      ]),
    );
  }

  Widget _body() => switch (_cat) {
        SettingsCategory.drivingView => _drivingView(),
        SettingsCategory.display => _display(),
        SettingsCategory.recording => _recording(),
        SettingsCategory.navigation => _navigation(),
        SettingsCategory.comma => _comma(),
        SettingsCategory.about => _about(),
      };

  // -- Driving view --

  bool _shown(DriveSection? section) => section == null ? s.speedLimitDisplay != SpeedLimitDisplay.off : s.shows(section);

  void _toggle(DriveSection? section) {
    if (section == null) {
      s.setSpeedLimitDisplay(s.speedLimitDisplay == SpeedLimitDisplay.off ? SpeedLimitDisplay.auto : SpeedLimitDisplay.off);
    } else {
      s.setShows(section, !s.shows(section));
    }
  }

  String _sectionName(DriveSection? section) => switch (section) {
        null => 'Speed limit sign',
        DriveSection.turnBanner => 'Turn banner',
        DriveSection.miniMap => 'Mini map',
        DriveSection.turnArrows => '3D turn and lane arrows',
        final x => driveSectionLabel(x),
      };

  Widget _drivingView() {
    return LayoutBuilder(builder: (context, c) {
      final narrow = c.maxWidth < 1100 * u;
      final picture = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // shrinks to fit a narrow page (a phone held upright)
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          // on a phone the parts are too small to tap or read: a preview, and the switches do it
          child: DrivingViewPicture(settings: s, unit: u, onToggle: _phone ? null : _toggle, shown: _shown),
        ),
        SizedBox(height: _ph(10, 8)),
        Text(_phone ? 'Switch its parts on and off in the list' : 'Tap a part of the screen to hide or show it',
            style: TextStyle(color: _label, fontSize: _ph(19, 13))),
        SizedBox(height: 16 * u),
        _cardBox('SPEED LIMIT SIGN', [
          _choices<SpeedLimitDisplay>('speedLimit', SpeedLimitDisplay.values, s.speedLimitDisplay, speedLimitDisplayLabel, s.setSpeedLimitDisplay),
        ], sub: 'Auto shows it once the comma has a limit'),
      ]);
      final list = _cardBox(null, [
        for (final (title, sections) in drivingViewGroups) ...[
          _groupLabel(title),
          for (final section in sections) _switchRow(_sectionName(section), _shown(section), () => _toggle(section), key: 'section_${section?.name ?? 'speedLimit'}'),
          SizedBox(height: 6 * u),
        ],
      ]);
      if (narrow) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [picture, SizedBox(height: 20 * u), list]);
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 820 * u, child: picture),
        SizedBox(width: 26 * u),
        Expanded(child: list),
      ]);
    });
  }

  // -- Display --

  Widget _display() => _columns([
        _cardBox('BRIGHTNESS', [_brightness()],
            sub: 'Auto follows ${_phone ? 'the phone' : 'the head unit'}. Set here, it applies while RiView is open'),
        _cardBox('CLOCK', [
          _choices<ClockMode>('clock', const [ClockMode.h12, ClockMode.h24], s.clockMode == ClockMode.h24 ? ClockMode.h24 : ClockMode.h12,
              (m) => m == ClockMode.h24 ? '24 h' : '12 h', s.setClockMode),
        ], sub: 'In the status bar'),
        _cardBox('KEEP THE SCREEN ON', [
          _switchRow('While connected to the comma', s.keepScreenOn, () => s.setKeepScreenOn(!s.keepScreenOn), key: 'keepScreenOn'),
        ], sub: 'Off lets ${_phone ? 'the phone' : 'the head unit'} dim and sleep as usual'),
      ]);

  Widget _brightness() {
    final auto = s.brightness == null;
    final value = s.brightness ?? s.manualBrightness;
    return Row(children: [
      Icon(Icons.wb_sunny_outlined, size: _ph(24, 20), color: Colors.white54),
      Expanded(
        child: Opacity(
          opacity: auto ? 0.4 : 1,
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: _ph(8, 4),
              activeTrackColor: Colors.white,
              inactiveTrackColor: const Color(0xFF3A3B3D),
              thumbColor: Colors.white,
              overlayShape: SliderComponentShape.noOverlay,
              thumbShape: RoundSliderThumbShape(enabledThumbRadius: _ph(15, 12)),
            ),
            child: Slider(
              key: const ValueKey('brightnessSlider'),
              value: value,
              min: minBrightness,
              max: 1,
              onChanged: (v) => s.setBrightness(v),  // moving it takes brightness off Auto
            ),
          ),
        ),
      ),
      SizedBox(
        width: _ph(70, 52),
        child: Text('${(value * 100).round()}%',
            textAlign: TextAlign.right, style: TextStyle(color: Colors.white.withValues(alpha: auto ? 0.4 : 1), fontSize: _ph(22, 17), fontWeight: FontWeight.bold)),
      ),
      SizedBox(width: 14 * u),
      _button('Auto', () => s.setBrightness(auto ? s.manualBrightness : null), primary: auto, key: 'brightnessAuto'),
    ]);
  }

  // -- Recording --

  Widget _recording() {
    final r = widget.recorder;
    final clips = _clips;
    final bytes = (clips ?? const <Clip>[]).fold<int>(0, (a, c) => a + c.bytes);
    final unstarred = (clips ?? const <Clip>[]).where((c) => !c.starred).toList();
    final String state = r == null
        ? 'not available'
        : switch (r.state) {
            RecordState.recording => 'recording a clip',
            RecordState.buffering => 'keeping the last ${recordBufferLabel(s.recordBufferSeconds)}',
            RecordState.off => s.recordMethod == RecordMethod.stream
                ? (st.isConnected ? 'waiting for the camera' : 'off until connected')
                : (r.declined ? (kIsWeb ? 'off until you tap Record' : 'not allowed this launch') : 'off'),
          };
    final stream = s.recordMethod == RecordMethod.stream;
    return _columns([
      if (!kIsWeb && !isNativeIOS) // the web and iOS record the screen only
      _cardBox('HOW CLIPS ARE RECORDED', [
        _choices<RecordMethod>('recordMethod', RecordMethod.values, s.recordMethod,
            (m) => m == RecordMethod.stream ? '${recordMethodLabel(m)} (beta)' : recordMethodLabel(m), s.setRecordMethod),
      ],
          sub: stream
              ? 'The comma\'s camera and its drive data. No Android prompt, and pages over the camera don\'t pause '
                  'it. The Gallery draws the overlay when a clip plays; shared clips are the camera alone'
              : 'What\'s on screen, overlay included. Android asks each time RiView starts'),
      _cardBox('KEEP THE LAST', [
        _choices<int>('recordBuffer', recordBufferChoices, s.recordBufferSeconds, recordBufferLabel, s.setRecordBufferSeconds),
      ],
          sub: kIsWeb
              // iOS shows its recording indicator for as long as the buffer keeps the capture running
              ? 'Saved with the clip when you tap Record, so iOS keeps recording between clips. Off stops it with each clip'
              : 'Saved with the clip when you tap Record. Off records only from the tap'),
      _cardBox('STORAGE LIMIT', [
        _choices<int>('storageLimit', storageLimitChoices, s.storageLimitGb, (gb) => '$gb GB', s.setStorageLimitGb),
      ], sub: 'Over it the oldest unstarred clips are removed; starred clips are kept'),
      _cardBox(_phone ? 'ON THIS PHONE' : 'ON THE HEAD UNIT', [
        _valueRow('Clips', clips == null ? '…' : '${clips.length} · ${formatBytes(bytes)}', key: 'recordingClips'),
        _valueRow(stream ? 'Camera recording' : 'Screen recording', state,
            color: r == null || r.state == RecordState.off ? _value : _green, key: 'recordingState'),
      ]),
      _cardBox('CLIPS', [
        _valueRow('Clips stop at', formatRecordingTime(maxClipLength)),
        _row('Delete all unstarred clips',
            _button('Delete…', unstarred.isEmpty ? null : () => _deleteUnstarred(unstarred), key: 'deleteUnstarred'),
            sub: clips == null ? null : '${unstarred.length} of ${clips.length}'),
      ]),
    ]);
  }

  Future<void> _deleteUnstarred(List<Clip> clips) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,  // a short screen (a phone sideways, the keyboard up) scrolls rather than overflows
        title: Text('Delete ${clips.length} unstarred ${clips.length == 1 ? 'clip' : 'clips'}?'),
        content: const Text('Starred clips are kept.'),
        actions: [
          TextButton(key: const ValueKey('deleteUnstarredCancel'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('deleteUnstarredConfirm'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC92231)),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final r = widget.recorder;
    final store = await r?.store();
    if (store == null) return;
    for (final c in clips) {
      await store.delete(c);
    }
    r!.clipsVersion++;
    await _loadClips();
  }

  // -- Navigation --

  Widget _navigation() {
    final dest = st.navDestination;
    Place? named;
    if (dest != null) {
      final probe = Place(name: '', address: '', lat: dest.$1, lon: dest.$2);
      for (final p in [if (s.navHome != null) s.navHome!, if (s.navWork != null) s.navWork!, ...s.navRecents]) {
        if (p.sameSpot(probe)) {
          named = p;
          break;
        }
      }
    }
    final navOn = st.navigationEnabled;
    final key = s.mapboxToken;
    return _columns([
      _cardBox('MAPBOX TOKEN', [
        Row(children: [
          Container(
            width: 14 * u,
            height: 14 * u,
            decoration: BoxDecoration(color: key == null ? _amber : _green, shape: BoxShape.circle),
          ),
          SizedBox(width: 12 * u),
          Expanded(
            child: Text(key == null ? 'Not set: the map and search are off' : 'Your token ··· ${key.length > 4 ? key.substring(key.length - 4) : key}',
                key: const ValueKey('mapKeyStatus'),
                maxLines: 2,
                style: TextStyle(color: Colors.white, fontSize: _ph(24, 17), fontWeight: _phone ? FontWeight.w600 : FontWeight.bold)),
          ),
          SizedBox(width: 12 * u),
          if (key == null)
            _button('Add token…', _editMapKey, primary: true, key: 'mapKeyAdd')
          else ...[
            _button('Change…', _editMapKey, key: 'mapKeyChange'),
            SizedBox(width: 10 * u),
            _button('Remove', () => s.setMapboxToken(null), key: 'mapKeyRemove'),
          ],
        ]),
      ], sub: mapboxTokenHelp),
      _cardBox('ON THE COMMA', [
        _valueRow('Navigation', navOn == null ? '–' : (navOn ? 'on' : 'off: turn it on on the comma'),
            color: navOn == true ? _green : (navOn == false ? _amber : _value), sub: 'The comma plans the route (needs prime and a GPS fix)'),
        _valueRow('GPS', !st.gpsSeen ? '–' : (st.gpsFix ? 'fix · ±${st.gpsAccuracy.round()} m' : 'no fix'), color: st.gpsFix ? _green : _value),
        _valueRow('Route', dest == null ? 'none' : 'to ${named?.name ?? '${dest.$1.toStringAsFixed(4)}, ${dest.$2.toStringAsFixed(4)}'}'),
      ]),
      _cardBox('SAVED PLACES', [
        _placeRow('Home', s.navHome, () => s.setNavHome(null), 'clearHome'),
        _placeRow('Work', s.navWork, () => s.setNavWork(null), 'clearWork'),
        for (final (i, p) in s.navSaved.indexed)
          _row(
            p.name,
            Row(mainAxisSize: MainAxisSize.min, children: [
              _button('Rename', () => _renameSaved(i), key: 'savedRename_$i'),
              SizedBox(width: 10 * u),
              _button('Delete', () => s.removeNavSaved(i), key: 'savedDelete_$i'),
            ]),
            sub: p.address.isEmpty ? null : p.address,
          ),
        _row('Add a place by its address', _button('Add place…', _addSaved, primary: true, key: 'savedAdd')),
      ], sub: 'Or save one from a destination\'s card in Navigate. Saved places are one tap away there'),
      _cardBox('RECENT PLACES', [
        if (s.navRecents.isEmpty) Text('None yet', style: TextStyle(color: _label, fontSize: _ph(21, 15))),
        for (final p in s.navRecents) _row(p.name, const SizedBox.shrink(), sub: p.address),
        _row('Clear recent places', _button('Clear', s.navRecents.isEmpty ? null : s.clearNavRecents, key: 'clearRecents')),
      ]),
      _cardBox('MAP', [
        _choices<MapStyle>('mapStyle', MapStyle.values, s.mapStyle, mapStyleLabel, s.setMapStyle),
        _valueRow('Map data', mapAttribution),
      ], sub: 'Navigate\'s map and the mini map while driving'),
    ]);
  }

  /// asks for a Mapbox token, tries it, and saves it once it works
  Future<void> _editMapKey() async {
    final field = TextEditingController();
    final check = widget.checkMapKey;
    http.Client? client;
    String? error;
    var checking = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialog) {
        Future<void> save() async {
          setDialog(() {
            checking = true;
            error = null;
          });
          final k = field.text.trim();
          final why = check != null ? await check(k) : await checkMapboxToken(client ??= http.Client(), k);
          if (!dialogContext.mounted) return;
          if (why == null) {
            await s.setMapboxToken(k);
            if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          } else {
            setDialog(() {
              checking = false;
              error = why;
            });
          }
        }

        Future<void> paste() async {
          final clip = await Clipboard.getData(Clipboard.kTextPlain);
          final t = clip?.text?.trim();
          if (t != null && t.isNotEmpty) setDialog(() => field.text = t);
        }

        return AlertDialog(
          scrollable: true,  // a short screen (a phone sideways, the keyboard up) scrolls rather than overflows
          key: const ValueKey('mapKeyDialog'),
          title: const Text('Mapbox token'),
          content: SizedBox(
            width: 640,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text(mapboxTokenHelp, style: TextStyle(color: _label)),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('mapKeyField'),
                    controller: field,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    onSubmitted: (_) => checking ? null : save(),
                    decoration: const InputDecoration(hintText: 'Paste your token (pk.…)'),
                  ),
                ),
                // a browser reads the clipboard only for https pages, and the comma serves http: there
                // the field's own long-press Paste does it
                if (!kIsWeb) ...[
                  const SizedBox(width: 12),
                  TextButton(key: const ValueKey('mapKeyPaste'), onPressed: paste, child: const Text('Paste')),
                ],
              ]),
              if (checking) ...[
                const SizedBox(height: 14),
                const Text('Checking the token with Mapbox…', style: TextStyle(color: _label)),
              ],
              if (error != null) ...[
                const SizedBox(height: 14),
                Text(error!, key: const ValueKey('mapKeyError'), style: const TextStyle(color: Color(0xFFFF6B6B))),
              ],
            ]),
          ),
          actions: [
            TextButton(key: const ValueKey('mapKeyCancel'), onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('mapKeySave'), onPressed: checking ? null : save, child: const Text('Test & save')),
          ],
        );
      }),
    );
    client?.close();
    // the controller is left to go with the dialog: it is still drawn while the dialog fades out
  }

  Future<void> _renameSaved(int i) async {
    final name = await askPlaceName(context, title: 'Rename', initial: s.navSaved[i].name);
    if (name != null) await s.renameNavSaved(i, name);
  }

  /// places for "Add place…": a Google Maps link's place, or Mapbox's matches near the truck
  Future<List<Place>> _find(String query) async {
    final f = widget.findPlaces;
    if (f != null) return f(query);
    final known = st.gpsFix || st.gpsLat != 0 || st.gpsLon != 0;
    final lat = known ? st.gpsLat : null, lon = known ? st.gpsLon : null;
    final client = http.Client();
    try {
      if (looksLikeMapsLink(query)) {
        final r = await resolveSharedPlace(query, client: client, mapKey: s.mapboxToken, lat: lat, lon: lon);
        return r.place != null ? [r.place!] : r.matches;
      }
      final key = s.mapboxToken;
      if (key == null) throw StateError('Add a Mapbox token above first, or paste a Google Maps link');
      return await searchPlaces(client, key, query, lat: lat, lon: lon);
    } finally {
      client.close();
    }
  }

  /// find a place by its address (or a Maps link), pick it, name it, save it
  Future<void> _addSaved() async {
    final query = TextEditingController();
    final name = TextEditingController();
    List<Place> found = const [];
    Place? picked;
    String? error;
    var finding = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialog) {
        Future<void> find() async {
          final q = query.text.trim();
          if (q.isEmpty) return;
          setDialog(() {
            finding = true;
            error = null;
            picked = null;
          });
          try {
            final r = await _find(q);
            setDialog(() {
              found = r;
              finding = false;
              error = r.isEmpty ? 'Nothing found' : null;
            });
          } catch (e) {
            setDialog(() {
              found = const [];
              finding = false;
              error = e is StateError ? e.message : (_phone ? 'Search failed: no internet on the phone?' : 'Search failed: no internet on the head unit?');
            });
          }
        }

        return AlertDialog(
          scrollable: true,  // a short screen (a phone sideways, the keyboard up) scrolls rather than overflows
          key: const ValueKey('savedAddDialog'),
          title: const Text('Add a saved place'),
          content: SizedBox(
            width: 680,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('savedAddQuery'),
                      controller: query,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => find(),
                      decoration: const InputDecoration(hintText: 'Address, place, or a Google Maps link'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(key: const ValueKey('savedAddFind'), onPressed: finding ? null : find, child: const Text('Find')),
                ]),
                if (finding) ...[const SizedBox(height: 12), const Text('Finding…', style: TextStyle(color: _label))],
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(error!, key: const ValueKey('savedAddError'), style: const TextStyle(color: Color(0xFFFF6B6B))),
                ],
                for (final (i, p) in found.indexed)
                  ListTile(
                    key: ValueKey('savedAddResult_$i'),
                    selected: identical(p, picked),
                    selectedTileColor: const Color(0xFF24272B),
                    leading: Icon(identical(p, picked) ? Icons.radio_button_checked : Icons.radio_button_off),
                    title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: p.address.isEmpty ? null : Text(p.address, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => setDialog(() {
                      picked = p;
                      name.text = p.name;
                    }),
                  ),
                if (picked != null) ...[
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('savedAddName'),
                    controller: name,
                    onChanged: (_) => setDialog(() {}),
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(labelText: 'Save it as'),
                  ),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(key: const ValueKey('savedAddCancel'), onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
            FilledButton(
              key: const ValueKey('savedAddSave'),
              onPressed: picked == null || name.text.trim().isEmpty
                  ? null
                  : () {
                      s.saveNavPlace(picked!.named(name.text.trim()));
                      Navigator.of(dialogContext).pop();
                    },
              child: const Text('Save'),
            ),
          ],
        );
      }),
    );
  }

  Widget _placeRow(String label, Place? p, VoidCallback clear, String key) =>
      _row(label, p == null ? _valueText('Not set') : _button('Clear', clear, key: key), sub: p == null ? null : (p.address.isEmpty ? p.name : p.address));

  // -- Comma device --

  Widget _comma() {
    final address = widget.host;
    final lane = st.laneGuardSeen ? (st.laneGuardEnabled ? 'on' : 'off') : '–';
    final nav = st.navigationEnabled == null ? '–' : (st.navigationEnabled! ? 'on' : 'off');
    return _columns([
      _cardBox('CONNECTION', [
        Row(children: [
          Container(
            width: 14 * u,
            height: 14 * u,
            decoration: BoxDecoration(color: st.isConnected ? _green : const Color(0xFF6E6E6E), shape: BoxShape.circle),
          ),
          SizedBox(width: 12 * u),
          Expanded(
            child: Text(st.isConnected ? 'Connected' : 'Not connected',
                style: TextStyle(color: Colors.white, fontSize: _ph(26, 17), fontWeight: _phone ? FontWeight.w600 : FontWeight.bold)),
          ),
          if (widget.onChangeHost != null) _button('Change', widget.onChangeHost, key: 'changeHost'),
        ]),
        Text(address ?? 'Not found yet', key: const ValueKey('commaAddress'), style: TextStyle(color: _value, fontSize: _ph(22, 15))),
        Text(address == null ? 'searching the network' : (widget.hostIsManual ? 'entered by hand' : 'found automatically'),
            style: TextStyle(color: _label, fontSize: _ph(19, 13))),
      ]),
      _cardBox('ON THE COMMA', [
        _valueRow('Lane guard', lane, color: lane == 'on' ? _green : _value),
        _valueRow('Navigation', nav, color: nav == 'on' ? _green : _value),
        _valueRow('Units', st.paramsSeen ? (st.isMetric ? 'kilometres' : 'miles') : '–'),
        if (st.brand.isNotEmpty) _valueRow('Car', st.brand),
      ], sub: 'Read from the comma; change them there'),
      _cardBox('CAMERA', [
        _choices<CameraMode>('camera', CameraMode.values, s.cameraMode, cameraModeLabel, s.setCameraMode),
      ], sub: 'Auto switches to the wide camera at low speed while openpilot controls speed, as the comma does; '
          'each switch briefly restarts the video. Road and Wide never switch'),
      _cardBox('TROUBLESHOOTING', [
        _row('Reconnect now', _button('Reconnect', widget.onReconnect, key: 'reconnect'), sub: 'Restarts the stream from the comma'),
      ]),
    ]);
  }

  // -- Updates & about --

  Widget _about() => _columns([
        // the in-app updater downloads the release APK for Android's installer; an iPhone build
        // is updated by sideloading a new IPA
        if (isNativeIOS)
          _cardBox('UPDATE', [
            _valueRow('Installed', widget.updater.installed, key: 'updateInstalled', sub: 'Sideload a new build to update'),
          ])
        else
          _cardBox('UPDATE', [_updateCard()]),
        _cardBox('ABOUT', [
          _valueRow('Version', widget.updater.installed),
          _valueRow('Source', 'gerrylum/riview'),
          _row('Licences', _button('View', () => showLicensePage(context: context, applicationName: 'RiView'), key: 'licences')),
          _valueRow('Map data', mapAttribution),
        ]),
      ]);

  Widget _updateCard() {
    final up = widget.updater;
    final release = up.latest;
    String title;
    String sub;
    Widget action;
    Color dot = const Color(0xFF6E6E6E);
    switch (up.status) {
      case UpdateStatus.idle:
        title = up.installed;
        sub = 'Installed';
        action = _button('Check', up.check, key: 'updateCheck');
      case UpdateStatus.checking:
        title = up.installed;
        sub = 'Checking GitHub…';
        action = _button('Check', null);
      case UpdateStatus.upToDate:
        title = up.installed;
        sub = 'Up to date';
        dot = _green;
        action = _button('Check', up.check, key: 'updateCheck');
      case UpdateStatus.available:
      case UpdateStatus.installing:
        title = '${release?.version ?? 'Update'} available';
        sub = up.message.isNotEmpty ? up.message : 'Installed ${up.installed}. Android asks you to confirm the install';
        dot = _amber;
        action = _button('Update', up.status == UpdateStatus.installing ? null : up.downloadAndInstall, primary: true, key: 'updateInstall');
      case UpdateStatus.downloading:
        String mb(int b) => (b / 1048576).toStringAsFixed(1);
        title = 'Downloading update';
        sub = up.total > 0 ? '${mb(up.received)} of ${mb(up.total)} MB' : '${mb(up.received)} MB';
        action = _button('Cancel', up.cancel, key: 'updateCancel');
      case UpdateStatus.failed:
        title = up.installed;
        sub = up.message;
        action = _button('Retry', up.check, key: 'updateCheck');
    }
    final notes = (up.status == UpdateStatus.available && release != null) ? releaseNoteLines(release.notes) : const <String>[];
    final frac = up.total > 0 ? (up.received / up.total).clamp(0.0, 1.0).toDouble() : 0.0;
    return Column(key: const ValueKey('updatesRow'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Container(width: 14 * u, height: 14 * u, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
        SizedBox(width: 12 * u),
        Expanded(
          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: _ph(26, 17), fontWeight: _phone ? FontWeight.w600 : FontWeight.bold)),
        ),
        SizedBox(width: 12 * u),
        action,
      ]),
      if (up.status == UpdateStatus.downloading) ...[
        SizedBox(height: 10 * u),
        ClipRRect(
          borderRadius: BorderRadius.circular(4 * u),
          child: SizedBox(
            height: 8 * u,
            child: Container(
              color: const Color(0xFF3A3B3D),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(widthFactor: frac, heightFactor: 1, child: const ColoredBox(color: Colors.white)),
            ),
          ),
        ),
      ],
      SizedBox(height: 8 * u),
      Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: _label, fontSize: _ph(19, 13))),
      for (final line in notes)
        Padding(
          padding: EdgeInsets.only(top: 6 * u),
          child: Text('• $line', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: const Color(0xFFD0D0D0), fontSize: _ph(21, 15))),
        ),
    ]);
  }

  // -- pieces --

  /// cards in two columns, or one on a narrow screen
  Widget _columns(List<Widget> cards) {
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < _ph(900, 560)) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final card in cards) Padding(padding: EdgeInsets.only(bottom: _ph(20, 16)), child: card),
        ]);
      }
      Widget col(int start) => Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (var i = start; i < cards.length; i += 2) Padding(padding: EdgeInsets.only(bottom: _ph(20, 16)), child: cards[i]),
            ]),
          );
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [col(0), SizedBox(width: _ph(20, 16)), col(1)]);
    });
  }

  Widget _cardBox(String? title, List<Widget> children, {String? sub}) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: _ph(24, 16), vertical: _ph(20, 16)),
      decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(20 * u)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null) _groupLabel(title),
        if (sub != null) ...[
          Text(sub, style: TextStyle(color: _label, fontSize: _ph(18, 13), height: 1.3)),
          SizedBox(height: 12 * u),
        ] else if (title != null)
          SizedBox(height: _ph(6, 4)),
        ...children,
      ]),
    );
  }

  Widget _groupLabel(String text) => Padding(
        padding: EdgeInsets.only(bottom: 8 * u),
        child: Text(text, style: TextStyle(color: _label, fontSize: _ph(19, 12), fontWeight: FontWeight.w700, letterSpacing: _ph(1, 0.6))),
      );

  Widget _row(String label, Widget right, {String? sub}) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: _ph(9, 8)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: _ph(24, 15), fontWeight: FontWeight.w500)),
            if (sub != null) ...[
              SizedBox(height: 3 * u),
              Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: _label, fontSize: _ph(18, 13))),
            ],
          ]),
        ),
        SizedBox(width: 14 * u),
        right,
      ]),
    );
  }

  Widget _valueText(String text, {Color color = _value, String? key}) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 360 * u),
        child: Text(text,
            key: key == null ? null : ValueKey(key),
            textAlign: TextAlign.right,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: _ph(22, 15))),
      );

  Widget _valueRow(String label, String value, {Color color = _value, String? sub, String? key}) =>
      _row(label, _valueText(value, color: color, key: key), sub: sub);

  Widget _switchRow(String label, bool on, VoidCallback onTap, {required String key}) {
    return InkWell(
      key: ValueKey(key),
      onTap: onTap,
      borderRadius: BorderRadius.circular(10 * u),
      child: Container(
        constraints: BoxConstraints(minHeight: _narrow || _phone ? 44 : 0),
        padding: EdgeInsets.symmetric(vertical: 7 * u),
        child: Row(children: [
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: _ph(22, 15)))),
          SizedBox(width: 12 * u),
          _switch(on),
        ]),
      ),
    );
  }

  // on a phone, the size of an iPhone's own switch: 51 x 31 pt with a 27 pt knob
  Widget _switch(bool on) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: _ph(58, 51),
        height: _ph(34, 31),
        padding: EdgeInsets.all(_ph(4, 2)),
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        decoration: BoxDecoration(color: on ? _green : const Color(0xFF3A3B3D), borderRadius: BorderRadius.circular(_ph(17, 15.5))),
        child: Container(width: _ph(26, 27), height: _ph(26, 27), decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
      );

  /// a row of choices; the current one is lit
  Widget _choices<T>(String group, List<T> values, T current, String Function(T) labelOf, void Function(T) onPick) {
    return Container(
      padding: EdgeInsets.all(_ph(5, 4)),
      decoration: BoxDecoration(color: const Color(0xFF1C1D1F), borderRadius: BorderRadius.circular(14 * u)),
      child: Row(children: [
        for (final v in values)
          Expanded(
            child: InkWell(
              key: ValueKey('choice_${group}_${labelOf(v)}'),
              onTap: () => onPick(v),
              borderRadius: BorderRadius.circular(10 * u),
              child: Container(
                constraints: BoxConstraints(minHeight: _narrow || _phone ? 44 : 0),
                padding: EdgeInsets.symmetric(vertical: 12 * u, horizontal: 6 * u),
                alignment: Alignment.center,
                decoration: BoxDecoration(color: v == current ? const Color(0xFF3A3D42) : null, borderRadius: BorderRadius.circular(10 * u)),
                // a phone wraps a long choice to two lines rather than shrinking it below 15 pt
                child: () {
                  final label = Text(labelOf(v),
                      maxLines: _phone ? 2 : 1,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: v == current ? Colors.white : const Color(0xFF9A9A9A), fontSize: _ph(23, 15), fontWeight: FontWeight.w600));
                  return _phone ? label : FittedBox(fit: BoxFit.scaleDown, child: label);
                }(),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _button(String text, VoidCallback? onTap, {bool primary = false, String? key}) {
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: Material(
        color: primary ? _blue : const Color(0xFF2E3034),
        borderRadius: BorderRadius.circular(12 * u),
        child: InkWell(
          key: key == null ? null : ValueKey(key),
          onTap: onTap,
          borderRadius: BorderRadius.circular(12 * u),
          child: Container(
            constraints: _narrow || _phone ? const BoxConstraints(minHeight: 44, minWidth: 44) : const BoxConstraints(),
            padding: EdgeInsets.symmetric(horizontal: _ph(22, 16), vertical: _ph(11, 8)),
            child: Align(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(text,
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: _phone ? (primary ? 17 : 15) : 22 * u,
                        fontWeight: _phone && !primary ? FontWeight.w600 : FontWeight.bold,
                        height: 1.0))),
          ),
        ),
      ),
    );
  }
}

/// a drawing of the driving screen with each part outlined: tap one to hide or show it
class DrivingViewPicture extends StatelessWidget {
  final AppSettings settings;
  final double unit;
  /// null: a preview, without taps or labels (a phone: too small to tap or read)
  final void Function(DriveSection?)? onToggle;
  final bool Function(DriveSection?) shown;

  const DrivingViewPicture({super.key, required this.settings, required this.unit, this.onToggle, required this.shown});

  /// where each part sits on an 820x463 picture (the camera area and status bar, as in the mockup)
  static const parts = <(DriveSection?, String, Rect)>[
    (DriveSection.speed, 'Speed', Rect.fromLTWH(164, 37, 302, 79)),
    (null, 'Limit', Rect.fromLTWH(480, 37, 176, 79)),
    (DriveSection.roadName, 'Road name', Rect.fromLTWH(318, 5, 184, 26)),
    (DriveSection.driver, 'Driver', Rect.fromLTWH(681, 21, 56, 56)),
    (DriveSection.confidence, 'Ball', Rect.fromLTWH(743, 21, 56, 56)),
    (DriveSection.steering, 'Steering', Rect.fromLTWH(21, 326, 112, 78)),
    (DriveSection.lead, 'Lead', Rect.fromLTWH(688, 326, 112, 78)),
    (DriveSection.torque, 'Torque bar', Rect.fromLTWH(232, 354, 358, 56)),
    (DriveSection.statusBar, 'Status bar', Rect.fromLTWH(4, 424, 812, 37)),
  ];

  @override
  Widget build(BuildContext context) {
    final u = unit;
    return Container(
      key: const ValueKey('drivingViewPicture'),
      width: 820 * u,
      height: 463 * u,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16 * u),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF3B4A55), Color(0xFF2C3B2C), Color(0xFF26282A)],
          stops: [0, 0.45, 0.9],
        ),
      ),
      clipBehavior: ui.Clip.antiAlias,  // Clip alone is the recorder's clip here
      child: Stack(children: [
        // the road and the camera area's border
        Positioned.fill(child: CustomPaint(painter: _RoadPainter(unit: u))),
        for (final (section, label, r) in parts)
          Positioned(
            left: r.left * u,
            top: r.top * u,
            width: r.width * u,
            height: r.height * u,
            child: _part(section, label, shown(section)),
          ),
      ]),
    );
  }

  Widget _part(DriveSection? section, String label, bool on) {
    final u = unit;
    return Material(
      color: on ? const Color(0x2E3D8BFF) : const Color(0x8C000000),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10 * u),
        side: BorderSide(color: on ? _blue : const Color(0xFF8C8C8C), width: 2.5 * u),
      ),
      child: InkWell(
        key: ValueKey('preview_${section?.name ?? 'speedLimit'}'),
        borderRadius: BorderRadius.circular(10 * u),
        onTap: onToggle == null ? null : () => onToggle!(section),
        child: onToggle == null ? null : Center(
          child: Padding(
            padding: EdgeInsets.all(3 * u),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(on ? label : '✕ $label',
                  style: TextStyle(color: on ? Colors.white : const Color(0xFFBFBFBF), fontSize: 16 * u, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoadPainter extends CustomPainter {
  final double unit;
  const _RoadPainter({required this.unit});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height * 0.915;  // above the status bar
    final road = Path()
      ..moveTo(w * 0.47, h * 0.42)
      ..lineTo(w * 0.53, h * 0.42)
      ..lineTo(w * 0.86, h)
      ..lineTo(w * 0.14, h)
      ..close();
    canvas.drawPath(road, Paint()..color = const Color(0xFF55585B));
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(2 * unit, 2 * unit, w - 4 * unit, h - 2 * unit), Radius.circular(14 * unit)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4 * unit
        ..color = const Color(0xFF17C653),
    );
    canvas.drawRect(Rect.fromLTWH(0, h, w, size.height - h), Paint()..color = const Color(0xFF0E0F10));
  }

  @override
  bool shouldRepaint(_RoadPainter old) => old.unit != unit;
}
