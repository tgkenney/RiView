// Navigate: search for a place (Mapbox), send it to the comma, which plans the route (navd).
// It fills the camera area like the Gallery; the menu and status bar stay.
//
//   search panel (left) over the map: field, Home / Work / recent chips, results with distance
//   picked: the destination goes to the comma at once (Gerry 2026-11-05: send on pick); the card
//           shows navd's arrival time, time and distance with Start (back to driving) and Cancel
//   already routing: the current route's card with End route
//   typing: while the keyboard is up the search goes wide across the top, results three across
//           above the keyboard (Gerry 2026-11-05, mockup K1); the rest of the app keeps its size
//   shared from Google Maps (Share › RiView, or a Maps link pasted into the search): the place
//           is picked as if from the results, so it goes to the comma at once (Gerry 2026-11-06)
//   not connected: a picked place waits and goes to the comma once it connects
//   no Mapbox token: a card saying how to get one, in place of the search (the driver's own token,
//           Settings > Navigation; the builds carry none)
//
// Sizes are in the redesign mockup's pixels (1920x1000), scaled by `unit`

import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:opview/selfdrive/ui/navigate/nav_map.dart';
import 'package:opview/selfdrive/ui/shell/app_shell.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/app_settings.dart';
import 'package:opview/services/nav/mapbox.dart';
import 'package:opview/services/nav/places.dart';
import 'package:opview/services/nav/shared_place.dart';

typedef PlaceSearch = Future<List<Place>> Function(String query, double? lat, double? lon);

/// sends a destination to the comma (null clears it); false when not connected
typedef SendDestination = Future<bool> Function((double, double)? destination);

/// finds the place in a share or a pasted Google Maps link (exact, or matches to choose from);
/// throws a StateError saying why not
typedef SharedPlaceResolver = Future<SharedResolution> Function(String text);

/// how long the card waits for navd before saying why there may be no route
const navPlanningPatience = Duration(seconds: 20);

const _panel = Color(0xF2121314);
const _row = Color(0xFF1C1D1F);
const _blue = Color(0xFF3D8BFF);
const _grey = Color(0xFF8C8C8C);

class NavigateView extends StatefulWidget {
  final UIState uiState;
  final AppSettings settings;
  final double unit;
  final SendDestination send;

  /// back to the driving view
  final VoidCallback onClose;

  /// replaceable in tests (Mapbox search otherwise)
  final PlaceSearch? search;

  /// load Mapbox tiles under the map (off in tests); needs the driver's token too
  final bool tiles;

  /// opens Settings > Navigation to add a Mapbox token
  final VoidCallback? onAddKey;

  /// a place shared from Google Maps, to open; [sharedId] counts shares, so the same place
  /// shared twice is taken twice. [onSharedTaken] says it has been taken
  final String? sharedText;
  final int sharedId;
  final VoidCallback? onSharedTaken;

  /// replaceable in tests (Google's links and Mapbox otherwise)
  final SharedPlaceResolver? resolveShared;

  const NavigateView({
    super.key,
    required this.uiState,
    required this.settings,
    required this.unit,
    required this.send,
    required this.onClose,
    this.search,
    this.tiles = true,
    this.onAddKey,
    this.sharedText,
    this.sharedId = 0,
    this.onSharedTaken,
    this.resolveShared,
  });

  @override
  State<NavigateView> createState() => _NavigateViewState();
}

class _NavigateViewState extends State<NavigateView> {
  final _field = TextEditingController();
  // the field moves between the side panel and the wide layout as the keyboard comes and goes;
  // the same node and key keep its focus (and the keyboard) through the move
  final _focus = FocusNode();
  final _fieldKey = GlobalKey();
  http.Client? _client;
  Timer? _debounce;
  int _query = 0;
  List<Place> _results = const [];
  bool _searching = false;
  String? _searchError;

  /// the place just picked (sent to the comma), until Start, Cancel or a new search
  Place? _picked;
  DateTime? _pickedAt;
  String? _sendError;

  /// searching for a new destination while one is being routed
  bool _newSearch = false;

  /// a share being read ("Opening the place from Google Maps…"), or why it could not be
  bool _opening = false;
  String? _shareError;

  /// the shared text, shown when it could not be opened
  String? _sharedText;

  /// Google gave no location: these results are name matches, for the driver to pick
  String? _matchesFor;

  /// picked while not connected: goes to the comma once it connects
  Place? _waitingToSend;

  UIState get st => widget.uiState;
  double get u => widget.unit;

  /// a phone held upright: the search above the map, a route's card below it (set in build)
  bool _upright = false;
  // a phone held sideways
  bool get _land => !_upright && isPhoneScreen(MediaQuery.sizeOf(context));
  bool get _phone => isPhoneScreen(MediaQuery.sizeOf(context));

  /// a size: the mockup's scaled by `unit` on a head unit, fixed iOS points on a phone (type scale:
  /// 22 title, 17 card title / primary button, 15 body, 13 caption, 12 caps label)
  double _s(double mockup, double phone) => _phone ? phone : mockup * u;

  /// the upright map keeps its place (and its view) between searching and a route
  final _uprightMap = GlobalKey();
  String? get _key => widget.settings.mapboxToken;

  /// search works: the driver's key, or a search given by a test
  bool get _canSearch => _key != null || widget.search != null;

  @override
  void initState() {
    super.initState();
    st.addListener(_changed);
    if (widget.sharedText != null) _takeShareSoon();
  }

  @override
  void didUpdateWidget(NavigateView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sharedId != oldWidget.sharedId && widget.sharedText != null) _takeShareSoon();
  }

  // after this build: taking it changes the screen
  void _takeShareSoon() {
    final text = widget.sharedText!;
    widget.onSharedTaken?.call();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _takeShare(text);
    });
  }

  Future<SharedResolution> _resolve(String text) {
    final r = widget.resolveShared;
    if (r != null) return r(text);
    // near the truck: its fix, or the last place it had one
    final known = st.gpsFix || st.gpsLat != 0 || st.gpsLon != 0;
    return resolveSharedPlace(
      text,
      client: _client ??= http.Client(),
      mapKey: _key,
      lat: known ? st.gpsLat : null,
      lon: known ? st.gpsLon : null,
    );
  }

  /// opens the shared place: where Google puts it is picked, so it goes to the comma, as a search
  /// result would. Places only found by name are shown as results to pick from instead
  Future<void> _takeShare(String text) async {
    _focus.unfocus();
    setState(() {
      _opening = true;
      _shareError = null;
      _sharedText = text;
      _matchesFor = null;
      _picked = null;
      _newSearch = st.navDestination != null;
    });
    try {
      final r = await _resolve(text);
      if (!mounted) return;
      final exact = r.place;
      if (exact != null) {
        setState(() => _opening = false);
        await _pick(exact);
        return;
      }
      _field.text = r.lookedUp;
      setState(() {
        _opening = false;
        _results = r.matches;
        _searching = false;
        _searchError = null;
        _matchesFor = r.lookedUp;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _opening = false;
        _shareError = e is StateError ? e.message : 'Could not open that place';
      });
    }
  }

  /// the map's Night/Day button: the same setting as Settings › Navigation › Map, so the mini map
  /// follows too
  void _toggleMapStyle() {
    final s = widget.settings;
    s.setMapStyle(s.mapStyle == MapStyle.streets ? MapStyle.dark : MapStyle.streets);
    setState(() {});  // the setting changes at once; the save follows
  }

  @override
  void dispose() {
    st.removeListener(_changed);
    _debounce?.cancel();
    _client?.close();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  // the card follows navd (the route arriving, the comma's answer); 20 updates a second is
  // more than it needs, so only rebuild on what it shows
  (bool, int, String?, (double, double)?, bool?, bool)? _seen;
  void _changed() {
    final now = (st.navValid, st.navRoute.length, st.navDestinationError, st.navDestination, st.navigationEnabled, st.isConnected);
    if (now == _seen || !mounted) return;
    _seen = now;
    // a place picked while not connected goes now
    final waiting = _waitingToSend;
    if (waiting != null && st.isConnected) {
      _waitingToSend = null;
      _send(waiting);
    }
    setState(() {});
  }

  Future<List<Place>> _doSearch(String q, double? lat, double? lon) {
    final s = widget.search;
    if (s != null) return s(q, lat, lon);
    final key = _key;
    if (key == null) return Future.error(StateError('Add a Mapbox token in Settings › Navigation'));
    return searchPlaces(_client ??= http.Client(), key, q, lat: lat, lon: lon);
  }

  void _onQuery(String text) {
    _debounce?.cancel();
    final q = text.trim();
    _matchesFor = null;
    // a Google Maps link pasted in: its place as the one result
    if (looksLikeMapsLink(q)) {
      setState(() {
        _searching = true;
        _searchError = null;
      });
      final id = ++_query;
      _resolve(q).then((r) {
        if (!mounted || id != _query) return;
        setState(() {
          _results = r.place != null ? [r.place!] : r.matches;
          _matchesFor = r.place != null ? null : r.lookedUp;
          _searching = false;
        });
      }, onError: (Object e) {
        if (!mounted || id != _query) return;
        setState(() {
          _results = const [];
          _searching = false;
          _searchError = e is StateError ? e.message : 'Could not open that link';
        });
      });
      return;
    }
    if (q.length < 3) {
      setState(() {
        _results = const [];
        _searching = false;
        _searchError = null;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      final id = ++_query;
      try {
        final r = await _doSearch(q, st.gpsFix ? st.gpsLat : null, st.gpsFix ? st.gpsLon : null);
        if (!mounted || id != _query) return;
        setState(() {
          _results = r;
          _searching = false;
          _searchError = r.isEmpty ? 'Nothing found' : null;
        });
      } catch (e) {
        if (!mounted || id != _query) return;
        setState(() {
          _results = const [];
          _searching = false;
          _searchError = e is StateError ? e.message : (_phone ? 'Search failed: no internet on the phone?' : 'Search failed: no internet on the head unit?');
        });
      }
    });
  }

  Future<void> _pick(Place p) async {
    FocusScope.of(context).unfocus();
    _waitingToSend = null;  // the new place replaces one still waiting
    setState(() {
      _picked = p;
      _pickedAt = DateTime.now();
      _sendError = null;
      _newSearch = false;
    });
    widget.settings.addNavRecent(p);
    await _send(p);
  }

  Future<void> _send(Place p) async {
    final ok = await widget.send((p.lat, p.lon));
    if (!mounted) return;
    if (ok) {
      if (_sendError != null) setState(() => _sendError = null);
    } else {
      _waitingToSend = p;
      setState(() => _sendError = 'Not connected to the comma: it goes as soon as it connects');
    }
  }

  Future<void> _cancel() async {
    _waitingToSend = null;
    await widget.send(null);
    if (!mounted) return;
    setState(() {
      _picked = null;
      _newSearch = false;
    });
  }

  /// the name for a destination the comma already has (picked here earlier, or from elsewhere)
  Place _currentPlace((double, double) d) {
    final probe = Place(name: '', address: '', lat: d.$1, lon: d.$2);
    final s = widget.settings;
    for (final p in [if (s.navHome != null) s.navHome!, if (s.navWork != null) s.navWork!, ...s.navRecents]) {
      if (p.sameSpot(probe)) return p;
    }
    return Place(name: 'Current destination', address: '${d.$1.toStringAsFixed(5)}, ${d.$2.toStringAsFixed(5)}', lat: d.$1, lon: d.$2);
  }

  @override
  Widget build(BuildContext context) {
    final current = st.navDestination;
    final picked = _picked;
    final sharing = picked == null && (_opening || _shareError != null);
    // built once the layout is known (upright or not: the chips depend on it)
    Widget panelNow() {
      if (picked != null) return _routeCard(picked, justPicked: true);
      if (sharing) return _shareCard();
      if (current != null && !_newSearch) return _routeCard(_currentPlace(current), justPicked: false);
      return _searchPanel();
    }
    final showRoute = picked != null || (current != null && !_newSearch);
    // the keyboard is up over the search: go wide, in the space above it
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final typing = !showRoute && !sharing && _canSearch && keyboard > 0;
    final searching = !showRoute && !sharing && _canSearch;
    return LayoutBuilder(builder: (context, c) {
      // Navigate starts at the top of the screen, so this much of it shows above the keyboard
      final above = (MediaQuery.sizeOf(context).height - keyboard).clamp(0.0, c.maxHeight).toDouble();
      _upright = c.maxHeight > c.maxWidth;
      final panel = panelNow();
      if (_upright && !typing) {
        // like the Road screen: one 16 pt margin, rounded corners, and the map as big as it can be.
        // The search sits above it, its results dropping over the map's top; a route's card below
        final map = ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: NavMap(
            key: _uprightMap,
            uiState: st,
            unit: u,
            destination: picked == null ? null : (picked.lat, picked.lon),
            overview: showRoute && picked != null,
            mapKey: widget.tiles ? _key : null,
            light: widget.settings.mapStyle == MapStyle.streets,
            onToggleStyle: _toggleMapStyle,
          ),
        );
        final noKey = !_canSearch && picked == null && !sharing && (current == null || _newSearch);
        final resultsShown = _results.isNotEmpty || _searching || _searchError != null || _matchesFor != null;
        return Padding(
          key: const ValueKey('navigateView'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: noKey
              // nothing to show without a token: the whole page asks for one
              ? _noKeyCard(full: true)
              : searching
                  ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _searchTop(),
                      const SizedBox(height: 12),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, area) => Stack(fit: StackFit.expand, children: [
                            map,
                            if (resultsShown)
                              Positioned(
                                left: 0,
                                right: 0,
                                top: 0,
                                child: ConstrainedBox(constraints: BoxConstraints(maxHeight: area.maxHeight * 0.7), child: _resultsDrop()),
                              ),
                          ]),
                        ),
                      ),
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(child: map),
                      const SizedBox(height: 12),
                      panel,
                    ]),
        );
      }
      return Container(
        key: const ValueKey('navigateView'),
        color: Colors.black,
        child: Stack(fit: StackFit.expand, children: [
          NavMap(
            uiState: st,
            unit: u,
            destination: picked == null ? null : (picked.lat, picked.lon),
            overview: showRoute && picked != null,
            mapKey: widget.tiles ? _key : null,
            light: widget.settings.mapStyle == MapStyle.streets,
            onToggleStyle: _toggleMapStyle,
          ),
          if (typing) ...[
            const ColoredBox(color: Color(0xB8000000)),
            Positioned(left: _s(24, 16), top: _s(22, 16), right: _s(24, 16), height: (above - 34 * u).clamp(0.0, above).toDouble(), child: _wideSearch()),
          ] else
            if (_phone && !_canSearch && picked == null && !sharing && (current == null || _newSearch))
              // nothing to show without a token: on a phone the notice covers the whole map, as it does upright
              Positioned.fill(child: _noKeyCard(full: true))
            else
              Positioned(left: _land ? 16 : 20 * u, top: _land ? 16 : 20 * u, bottom: showRoute || sharing || !_canSearch ? null : (_land ? 16 : 20 * u), width: 680 * u, child: panel),
        ]),
      );
    });
  }

  // -- a share from Google Maps --

  Widget _shareCard() {
    final error = _shareError;
    return Container(
      key: const ValueKey('navShareCard'),
      padding: _phone ? const EdgeInsets.all(16) : EdgeInsets.all(26 * u),
      decoration: BoxDecoration(color: _panel, borderRadius: BorderRadius.circular(_phone ? 20 : 24 * u)),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.share_location, color: Colors.white70, size: _s(34, 24)),
          SizedBox(width: _s(14, 12)),
          Expanded(
            child: Text(error == null ? 'Opening the place from Google Maps…' : 'Could not open that place',
                style: TextStyle(color: Colors.white, fontSize: _s(28, 17), fontWeight: _phone ? FontWeight.w600 : FontWeight.bold)),
          ),
          if (error == null) SizedBox(width: 30 * u, height: 30 * u, child: const CircularProgressIndicator(strokeWidth: 3)),
        ]),
        if (error != null) ...[
          SizedBox(height: _s(12, 8)),
          Text(error, key: const ValueKey('navShareError'), style: TextStyle(color: const Color(0xFFFF6B6B), fontSize: _s(22, 15), height: 1.3)),
          if (_sharedText != null) ...[
            SizedBox(height: _s(12, 8)),
            Text('Google Maps shared:', style: TextStyle(color: _grey, fontSize: _s(18, 13))),
            SizedBox(height: 4 * u),
            Text(_sharedText!,
                key: const ValueKey('navShareText'),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: const Color(0xFFBFBFBF), fontSize: _s(18, 13), fontFamily: 'monospace')),
          ],
          SizedBox(height: _s(18, 16)),
          _bigButton('OK', () => setState(() {
                _shareError = null;
                _newSearch = false;
              }), key: 'navShareOk'),
        ],
      ]),
    );
  }

  // -- no key --

  /// [full]: the whole page on a phone, the explanation centred and the button at the bottom, in reach of a thumb
  Widget _noKeyCard({bool full = false}) {
    final head = [
      Icon(Icons.vpn_key_outlined, color: const Color(0xFFFFB020), size: _s(44, 32)),
      SizedBox(height: _s(14, 12)),
      Text('Navigation needs a Mapbox token', style: TextStyle(color: Colors.white, fontSize: _s(32, 22), fontWeight: FontWeight.bold)),
      SizedBox(height: _s(12, 8)),
      Text('The map and place search come from Mapbox, with your own free token.',
          style: TextStyle(color: const Color(0xFFBFBFBF), fontSize: _s(22, 15), height: 1.3)),
    ];
    // [gap]: tighter on a phone held sideways, so the notice fits the shorter page
    List<Widget> steps([double gap = 8]) => [
      for (final step in const [
        '1.  Sign up free at mapbox.com',
        '2.  Account › Tokens: copy the Default public token (pk.…)',
        '3.  Settings › Navigation › Mapbox token: paste it',
      ])
        Padding(padding: EdgeInsets.only(bottom: _s(8, gap)), child: Text(step, style: TextStyle(color: Colors.white, fontSize: _s(23, 15)))),
      SizedBox(height: _s(6, gap / 2)),
      Text('Use a public token (pk.), never a secret one (sk.). '
          'Routes the comma already has still show their turns while driving.',
          style: TextStyle(color: _grey, fontSize: _s(19, 13), height: 1.3)),
    ];
    final button = widget.onAddKey == null ? null : _bigButton('Add token in Settings', widget.onAddKey!, primary: true, key: 'navAddKey');
    Widget card(Widget child, {bool tight = false}) => Container(
          key: const ValueKey('navNoKeyCard'),
          padding: full ? EdgeInsets.all(tight ? 16 : 24) : (_phone ? const EdgeInsets.all(16) : EdgeInsets.all(26 * u)),
          // covering the whole map, it's solid so the map's own notes don't show through
          decoration: BoxDecoration(color: full ? const Color(0xFF121314) : _panel, borderRadius: BorderRadius.circular(full || _phone ? 20 : 24 * u)),
          child: child,
        );
    if (!full) {
      return card(Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ...head,
        SizedBox(height: _s(14, 12)),
        ...steps(),
        if (button != null) ...[SizedBox(height: _s(20, 16)), button],
      ]));
    }
    return LayoutBuilder(builder: (_, c) {
      // sideways the key sits beside the title, not above it, so the notice fits the shorter page
      final side = c.maxWidth > c.maxHeight;
      return card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Spacer(),
        if (side)
          Row(children: [head[0], const SizedBox(width: 12), Expanded(child: head[2])])
        else ...head.sublist(0, 3),
        ...head.sublist(3),
        SizedBox(height: side ? 8 : 12),
        ...steps(side ? 4 : 8),
        const Spacer(),
        if (button != null) ...[SizedBox(height: side ? 8 : 16), button],
      ]), tight: side);
    });
  }

  // -- search --

  List<(IconData, Place)> get _chipPlaces {
    final s = widget.settings;
    return [
      if (s.navHome != null) (Icons.home_outlined, s.navHome!),
      if (s.navWork != null) (Icons.work_outline, s.navWork!),
      for (final p in s.navSaved) (Icons.bookmark_outline, p),
      // recent places not already above
      for (final r in s.navRecents
          .where((r) => ![s.navHome, s.navWork, ...s.navSaved].any((k) => k != null && k.sameSpot(r)))
          .take(4))
        (Icons.history, r),
    ];
  }

  /// the search field; the same one in both layouts (see _focus)
  Widget _searchField({double size = 30}) {
    return KeyedSubtree(
      key: _fieldKey,
      child: TextField(
        key: const ValueKey('navSearchField'),
        controller: _field,
        focusNode: _focus,
        autofocus: st.navDestination == null,
        onChanged: _onQuery,
        textInputAction: TextInputAction.search,
        style: TextStyle(color: Colors.white, fontSize: _s(size, 15)),
        decoration: InputDecoration(
          hintText: 'Search for a place or address',
          hintStyle: TextStyle(color: _grey, fontSize: _s(28, 15)),
          prefixIcon: Icon(Icons.search, color: Colors.white70, size: _s(34, 22)),
          suffixIcon: _field.text.isEmpty
              ? null
              : IconButton(
                  icon: Icon(Icons.close, color: Colors.white70, size: _s(30, 20)),
                  onPressed: () {
                    _field.clear();
                    _onQuery('');
                  },
                ),
          filled: true,
          fillColor: _row,
          contentPadding: EdgeInsets.symmetric(vertical: _s(20, 12)),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16 * u), borderSide: const BorderSide(color: _blue, width: 2)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16 * u), borderSide: const BorderSide(color: _blue, width: 2)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16 * u), borderSide: const BorderSide(color: _blue, width: 2)),
        ),
      ),
    );
  }

  /// Home, Work and recent places, one tap each
  Widget _chips(List<(IconData, Place)> chips) {
    final items = [
        for (final (icon, p) in chips)
          Padding(
            padding: EdgeInsets.only(right: _upright ? 0 : _s(10, 8)),
            child: Material(
              color: _row,
              borderRadius: BorderRadius.circular(22 * u),
              child: InkWell(
                key: ValueKey('navChip_${p.name}'),
                borderRadius: BorderRadius.circular(22 * u),
                onTap: () => _pick(p),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: EdgeInsets.symmetric(horizontal: _s(18, 12)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, color: Colors.white70, size: _s(24, 18)),
                    SizedBox(width: _s(8, 8)),
                    Text(icon == Icons.home_outlined ? 'Home' : (icon == Icons.work_outline ? 'Work' : p.name),
                        style: TextStyle(color: Colors.white, fontSize: _s(22, 15), fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ),
          ),
    ];
    // a phone: no sideways scrolling, the places wrap
    if (_upright) return Wrap(spacing: 8, runSpacing: 8, children: items);
    return SizedBox(height: _s(52, 44), child: ListView(scrollDirection: Axis.horizontal, children: items));
  }

  Widget get _resultsLabel {
    final label = Text('RESULTS', style: TextStyle(color: _grey, fontSize: _s(19, 12), fontWeight: FontWeight.w700, letterSpacing: _s(1, 0.6)));
    if (_matchesFor == null) return label;
    // a share Google gave no location for: these are only name matches near the truck
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text('Google Maps did not say where this is: tap the right one',
          key: const ValueKey('navShareMatches'),
          style: TextStyle(color: const Color(0xFFFFB020), fontSize: _s(21, 15), fontWeight: FontWeight.w600)),
      SizedBox(height: _s(8, 8)),
      label,
    ]);
  }

  /// the results: a list in the side panel, a grid [columns] across while typing
  Widget _resultsBody({int columns = 1, bool shrink = false}) {
    if (_searching && _results.isEmpty) {
      return Align(alignment: Alignment.topCenter, child: SizedBox(width: 36 * u, height: 36 * u, child: const CircularProgressIndicator(strokeWidth: 3)));
    }
    if (_searchError != null) {
      return Text(_searchError!, key: const ValueKey('navSearchError'), style: TextStyle(color: _grey, fontSize: _s(22, 15)));
    }
    if (columns == 1) {
      return ListView.separated(
        shrinkWrap: shrink,
        itemCount: _results.length,
        separatorBuilder: (_, __) => SizedBox(height: _s(12, 8)),
        itemBuilder: (_, i) => _result(_results[i]),
      );
    }
    return GridView.builder(
      key: const ValueKey('navResultsGrid'),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: _s(14, 8),
        crossAxisSpacing: _s(14, 8),
        // the card's two lines and padding, with room to spare (fonts measure taller than their size)
        mainAxisExtent: _s(116, 72),
      ),
      itemCount: _results.length,
      itemBuilder: (_, i) => _result(_results[i], selected: i == 0),
    );
  }

  Widget _searchPanel() {
    if (!_canSearch) return _noKeyCard();
    final chips = _chipPlaces;
    return Container(
      key: const ValueKey('navSearchPanel'),
      padding: _phone ? const EdgeInsets.all(16) : EdgeInsets.all(26 * u),
      decoration: BoxDecoration(color: _panel, borderRadius: BorderRadius.circular(_phone ? 20 : 24 * u)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: _searchField()),
          if (st.navDestination != null) ...[
            SizedBox(width: _s(12, 8)),
            _button('Back', () => setState(() => _newSearch = false), key: 'navSearchBack'),
          ],
        ]),
        if (chips.isNotEmpty) ...[
          SizedBox(height: _s(16, 12)),
          _chips(chips),
        ],
        SizedBox(height: _s(18, 16)),
        _resultsLabel,
        SizedBox(height: _s(10, 8)),
        Expanded(child: _resultsBody()),
        Text('Search works anytime · the comma plans the route while driving', style: TextStyle(color: _grey, fontSize: _s(19, 13))),
      ]),
    );
  }

  /// a phone held upright: the field and the places, above the map
  Widget _searchTop() {
    final chips = _chipPlaces;
    return Column(key: const ValueKey('navSearchPanel'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: _searchField()),
        if (st.navDestination != null) ...[
          const SizedBox(width: 8),
          _button('Back', () => setState(() => _newSearch = false), key: 'navSearchBack'),
        ],
      ]),
      if (chips.isNotEmpty) ...[const SizedBox(height: 8), _chips(chips)],
    ]);
  }

  /// a phone held upright: the results, over the top of the map, as tall as they need
  Widget _resultsDrop() {
    return Container(
      key: const ValueKey('navResultsDrop'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        // solid: the map's labels must not show through the results
        color: const Color(0xFF16171A),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _resultsLabel,
        const SizedBox(height: 8),
        Flexible(child: _resultsBody(shrink: true)),
      ]),
    );
  }

  /// while the keyboard is up: the field across the top, the places under it, the results in a
  /// grid filling what is left above the keyboard
  Widget _wideSearch() {
    final chips = _chipPlaces;
    return LayoutBuilder(builder: (context, c) {
      final columns = c.maxWidth >= 1200 * u ? 3 : 2;
      final shown = _results.length;
      return Column(key: const ValueKey('navSearchWide'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: _searchField(size: 34)),
          SizedBox(width: _s(14, 8)),
          // puts the keyboard away, and with it the wide layout
          _bigButtonFit('Cancel', () => _focus.unfocus(), key: 'navKeyboardCancel'),
          if (st.navDestination != null) ...[
            SizedBox(width: _s(12, 8)),
            _bigButtonFit('Back', () {
              _focus.unfocus();
              setState(() => _newSearch = false);
            }, key: 'navSearchBack'),
          ],
        ]),
        if (chips.isNotEmpty) ...[
          SizedBox(height: _s(14, 8)),
          _chips(chips),
        ],
        SizedBox(height: _s(14, 12)),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _resultsLabel,
          const Spacer(),
          if (shown > 0)
            Text('Tap one to see the route and start${shown > columns * 2 ? ' · scroll for more' : ''}',
                style: TextStyle(color: _grey, fontSize: _s(19, 13))),
        ]),
        SizedBox(height: _s(10, 8)),
        Expanded(child: _resultsBody(columns: columns)),
      ]);
    });
  }

  Widget _result(Place p, {bool selected = false}) {
    final dist = st.gpsFix ? formatNavDistance(distanceMetres(st.gpsLat, st.gpsLon, p.lat, p.lon), st.isMetric) : '';
    return Material(
      color: selected ? const Color(0xFF24272B) : _row,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16 * u),
        side: selected ? BorderSide(color: _blue, width: 2 * u) : BorderSide.none,
      ),
      child: InkWell(
        key: ValueKey('navResult_${p.name}'),
        borderRadius: BorderRadius.circular(16 * u),
        onTap: () => _pick(p),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: _s(20, 16), vertical: _s(16, 12)),
          child: Row(children: [
            Icon(Icons.place_outlined, color: Colors.white70, size: _s(34, 24)),
            SizedBox(width: _s(18, 12)),
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: _s(26, 15), fontWeight: _phone ? FontWeight.w600 : FontWeight.bold)),
                SizedBox(height: _s(4, 2)),
                Text(p.address, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: const Color(0xFFBFBFBF), fontSize: _s(19, 13))),
              ]),
            ),
            if (dist.isNotEmpty) ...[
              SizedBox(width: _s(12, 8)),
              Text(dist, style: TextStyle(color: const Color(0xFFD0D0D0), fontSize: _s(21, 15), fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
    );
  }

  // -- the route card --

  Widget _routeCard(Place p, {required bool justPicked}) {
    final error = _sendError ?? (st.navDestinationError?.isNotEmpty == true ? st.navDestinationError : null);
    // navd's figures are for this place once the comma has taken it as its destination
    final dest = st.navDestination;
    final routed = st.navValid && dest != null && (!justPicked || p.sameSpot(Place(name: '', address: '', lat: dest.$1, lon: dest.$2)));
    final waitedLong = _pickedAt != null && DateTime.now().difference(_pickedAt!) > navPlanningPatience;
    final Widget status;
    if (error != null) {
      status = _note(error, key: 'navError', color: const Color(0xFFFF6B6B));
    } else if (st.navigationEnabled == false) {
      status = _note('Turn on Navigation on the comma: it plans the route', key: 'navTurnOn', color: const Color(0xFFFFB020));
    } else if (routed) {
      final arrival = DateTime.now().add(Duration(seconds: st.navTimeRemaining.round()));
      status = Row(key: const ValueKey('navEta'), children: [
        _figure('ARRIVE', formatArrival(arrival)),
        SizedBox(width: _s(34, 24)),
        _figure('TIME', formatNavDuration(st.navTimeRemaining)),
        SizedBox(width: _s(34, 24)),
        _figure('DISTANCE', formatNavDistance(st.navDistanceRemaining, st.isMetric)),
      ]);
    } else {
      status = _note(
        waitedLong
            ? 'No route yet: the comma plans routes while driving, with a GPS fix'
            : 'Planning the route on the comma…',
        key: waitedLong ? 'navNoRoute' : 'navPlanning',
      );
    }
    return Container(
      key: const ValueKey('navRouteCard'),
      padding: _phone ? const EdgeInsets.all(16) : EdgeInsets.all(26 * u),
      decoration: BoxDecoration(color: _panel, borderRadius: BorderRadius.circular(_phone ? 20 : 24 * u)),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: _s(32, 22), fontWeight: FontWeight.bold)),
        if (p.address.isNotEmpty) ...[
          SizedBox(height: _s(6, 4)),
          Text(p.address, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: const Color(0xFFBFBFBF), fontSize: _s(22, 13))),
        ],
        SizedBox(height: _s(18, 12)),
        status,
        SizedBox(height: _s(20, 16)),
        Row(children: [
          Expanded(
            child: justPicked
                ? _bigButton('Start', widget.onClose, primary: true, key: 'navStart')
                : _bigButton('Back to driving', widget.onClose, primary: true, key: 'navBackToDriving'),
          ),
          SizedBox(width: _s(14, 8)),
          Expanded(child: _bigButton(justPicked ? 'Cancel' : 'End route', _cancel, key: justPicked ? 'navCancel' : 'navEndRoute')),
        ]),
        SizedBox(height: _s(14, 8)),
        // two to a row, each half the card like Start and Cancel; an odd one out takes the whole row
        for (final (i, pair) in _pairs([
          _button('Save as Home', () => widget.settings.setNavHome(p), key: 'navSaveHome'),
          _button('Save as Work', () => widget.settings.setNavWork(p), key: 'navSaveWork'),
          _button(widget.settings.navSaved.any((k) => k.sameSpot(p)) ? 'Saved ✓' : 'Save place…', () => _savePlace(p), key: 'navSavePlace'),
          if (!justPicked) _button('New destination', () => setState(() => _newSearch = true), key: 'navNewSearch'),
        ]).indexed) ...[
          if (i > 0) SizedBox(height: _s(10, 8)),
          Row(children: [
            Expanded(child: pair.first),
            if (pair.length > 1) ...[SizedBox(width: _s(10, 8)), Expanded(child: pair.last)],
          ]),
        ],
      ]),
    );
  }

  /// asks for a name and keeps [p] in the saved places (saving it again renames it)
  Future<void> _savePlace(Place p) async {
    final saved = widget.settings.navSaved.where((k) => k.sameSpot(p)).firstOrNull;
    final name = await askPlaceName(context, title: 'Save place', initial: saved?.name ?? p.name);
    if (name == null || !mounted) return;
    await widget.settings.saveNavPlace(p.named(name));
    if (mounted) setState(() {});  // "Saved ✓"
  }

  Widget _figure(String label, String value) => Flexible(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: _grey, fontSize: _s(19, 12), fontWeight: FontWeight.w700, letterSpacing: _s(1, 0.6))),
            SizedBox(height: _s(4, 2)),
            Text(value, style: TextStyle(color: Colors.white, fontSize: _s(38, 22), fontWeight: FontWeight.bold)),
          ]),
        ),
      );

  Widget _note(String text, {required String key, Color color = const Color(0xFFBFBFBF)}) =>
      Text(text, key: ValueKey(key), style: TextStyle(color: color, fontSize: _s(22, 15)));

  Widget _bigButton(String text, VoidCallback onTap, {bool primary = false, required String key}) {
    return Material(
      color: primary ? _blue : const Color(0xFF2E3034),
      borderRadius: BorderRadius.circular(16 * u),
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16 * u),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: EdgeInsets.symmetric(vertical: _s(20, 12)),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(text, style: TextStyle(color: Colors.white, fontSize: _phone ? 17 : max(28 * u, 17), fontWeight: FontWeight.bold)),
            ),
          ),
        ),
      ),
    );
  }

  /// a big button as wide as its text (the wide search's Cancel and Back)
  Widget _bigButtonFit(String text, VoidCallback onTap, {required String key}) {
    return Material(
      color: const Color(0xFF2E3034),
      borderRadius: BorderRadius.circular(16 * u),
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16 * u),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(horizontal: _s(30, 16), vertical: _s(22, 8)),
          child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(text, style: TextStyle(color: const Color(0xFFD0D0D0), fontSize: _s(28, 17), fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }

  static List<List<Widget>> _pairs(List<Widget> w) => [for (var i = 0; i < w.length; i += 2) w.sublist(i, min(i + 2, w.length))];

  Widget _button(String text, VoidCallback onTap, {required String key}) {
    return Material(
      color: const Color(0xFF2E3034),
      borderRadius: BorderRadius.circular(12 * u),
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12 * u),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(horizontal: _s(16, 12), vertical: _s(10, 8)),
          // as wide as its text, centred in the 44 pt
          child: Align(
              widthFactor: 1,
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1, style: TextStyle(color: Colors.white, fontSize: _phone ? 15 : max(19 * u, 15), fontWeight: FontWeight.w600)))),
        ),
      ),
    );
  }
}

/// asks for a place's name; null for Cancel. Used to save a place and to rename one
Future<String?> askPlaceName(BuildContext context, {required String title, required String initial}) async {
  final field = TextEditingController(text: initial);
  final name = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,  // a short screen (a phone sideways, the keyboard up) scrolls rather than overflows
      key: const ValueKey('placeNameDialog'),
      title: Text(title),
      content: SizedBox(
        width: 560,
        child: TextField(
          key: const ValueKey('placeNameField'),
          controller: field,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name, e.g. Gym or Mum\'s'),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
      ),
      actions: [
        TextButton(key: const ValueKey('placeNameCancel'), onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('placeNameSave'), onPressed: () => Navigator.of(context).pop(field.text), child: const Text('Save')),
      ],
    ),
  );
  final n = name?.trim();
  return n == null || n.isEmpty ? null : n;
}
