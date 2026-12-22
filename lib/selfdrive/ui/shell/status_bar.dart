// status bar along the bottom, under the camera: the clock and the comma's own figures
// (the block that sat in the Detailed layout's top right corner)
//
// sizes are in the redesign mockup's pixels (a 1920x1000 screen), scaled by `unit`

import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/onroad/clock_renderer.dart';
import 'package:opview/selfdrive/ui/details/details_format.dart' show formatGear, networkBars;
import 'package:opview/selfdrive/ui/onroad/throttled.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/app_settings.dart';

/// height of the bar in mockup pixels
const statusBarHeight = 84.0;

const _barColor = Color(0xFF0E0F10);
const _labelColor = Color(0xFF8C8C8C);
const _good = Color(0xFF3ADB6D);
const _warn = Color(0xFFFF9A3C);
const _noValue = '–';

/// a phone's caps label over a figure (the upright grid, and the bar sideways): 11 pt
const _capsLabel = TextStyle(color: _labelColor, fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.5, height: 1.0);

/// the figures in the bar, left to right, as (label, value, colour)
List<(String, String, Color)> statusBarFigures(UIState st) {
  final seen = st.deviceSeen;
  final calibrated = st.calStatus == 'calibrated';
  return [
    ('CPU', seen ? '${st.cpuTempC.round()}°C' : _noValue, Colors.white),
    ('MEM', seen ? '${st.memoryUsagePercent}%' : _noValue, Colors.white),
    ('DISK', seen ? '${(100 - st.freeSpacePercent).round()}%' : _noValue, Colors.white),
    ('POWER', switch (st.reportedPowerW) { final w? => '${w.toStringAsFixed(1)} W', null => _noValue }, Colors.white),
    ('CALIB', calibrated ? '100%' : (st.calPerc > 0 ? '${st.calPerc}%' : _noValue), calibrated ? _good : _warn),
    ('GEAR', formatGear(st.gearShifter), Colors.white),
  ];
}

class StatusBar extends StatelessWidget {
  final UIState uiState;
  final ClockMode clockMode;
  final double unit;

  /// the Details switch, first on the left where a driver's thumb finds it; null (off the Road
  /// screen): its spot is kept empty, so the figures and the bar's height don't move between pages
  final VoidCallback? onDetails;
  final bool detailsOn;

  /// a phone sideways: in iOS points, as the upright grid (11 pt labels over 20 pt figures), one row
  final bool phone;

  const StatusBar({
    super.key,
    required this.uiState,
    required this.clockMode,
    required this.unit,
    this.onDetails,
    this.detailsOn = false,
    this.phone = false,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        // too narrow for one row: two rows of four
        final twoRows = !phone && c.maxWidth < 1200 * unit;
        return _bar(twoRows);
      });

  Widget _bar(bool twoRows) {
    return Container(
      key: const ValueKey('statusBar'),
      // with the Details switch, tall enough to tap
      height: max(statusBarHeight * unit * (twoRows ? 1.5 : 1), 56.0),
      color: _barColor,
      // a phone: lined up with the camera and cards, and the Details button clear of the bar's top and bottom
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      // the figures change a few times a second at most; no need to rebuild on every frame
      child: ThrottledByVersion(
        state: uiState,
        builder: (_) {
          final figures = statusBarFigures(uiState);
          final cells = phone
              ? <Widget>[
                  _stacked('TIME', ClockText(
                    key: const ValueKey('statusBarClock'),
                    mode: clockMode,
                    style: StatusGrid._value,
                    suffixStyle: StatusGrid._suffix,
                    suffixGap: 2,
                  )),
                  for (final (label, v, color) in figures.take(3)) _stacked(label, Text(v, style: StatusGrid._value.copyWith(color: color))),
                  _stacked('WI-FI', StatusGrid._signal(networkBars(uiState.networkStrength)), key: const ValueKey('statusBarWifi')),
                  for (final (label, v, color) in figures.skip(3)) _stacked(label, Text(v, style: StatusGrid._value.copyWith(color: color))),
                ]
              : <Widget>[
            ClockText(
              key: const ValueKey('statusBarClock'),
              mode: clockMode,
              style: TextStyle(color: Colors.white, fontSize: 32 * unit, fontWeight: FontWeight.bold, height: 1.0),
              suffixStyle: TextStyle(color: const Color(0xFFA6A6A6), fontSize: 18 * unit, fontWeight: FontWeight.w600, height: 1.0),
              suffixGap: 6 * unit,
            ),
            for (final (label, value, color) in figures.take(3)) _figure(label, value, color),
            _wifi(networkBars(uiState.networkStrength)),
            for (final (label, value, color) in figures.skip(3)) _figure(label, value, color),
          ];
          Widget row(List<Widget> cells) => Row(
                children: [
                  for (var i = 0; i < cells.length; i++) ...[
                    if (i > 0) _divider(),
                    Expanded(
                        child: Padding(
                            // a phone's bar is tight beside the Details button: keep figures off the dividers
                            padding: EdgeInsets.symmetric(horizontal: 6 * unit),
                            child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: cells[i])))),
                  ],
                ],
              );
          final rows = twoRows
              ? Column(children: [Expanded(child: row(cells.sublist(0, 4))), Expanded(child: row(cells.sublist(4)))])
              : row(cells);
          final details = onDetails;
          return Row(children: [
            Visibility(
              visible: details != null,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: DetailsButton(on: detailsOn, onTap: details ?? () {}, unit: unit, phone: phone),
            ),
            SizedBox(width: phone ? 8 : 12 * unit),
            _divider(),
            Expanded(child: rows),
          ]);
        },
      ),
    );
  }

  Widget _divider() => Container(width: 1, height: phone ? 32 : 34 * unit, color: const Color(0x1FFFFFFF));

  Widget _stacked(String label, Widget value, {Key? key}) => Column(
        key: key,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [Text(label, maxLines: 1, style: _capsLabel), const SizedBox(height: 4), value],
      );

  Widget _figure(String label, String value, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(label,
            style: TextStyle(color: _labelColor, fontSize: 19 * unit, fontWeight: FontWeight.w600, letterSpacing: 0.4 * unit, height: 1.0)),
        SizedBox(width: 10 * unit),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 27 * unit,
            fontWeight: FontWeight.bold,
            height: 1.0,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _wifi(int bars) {
    return Row(
      key: const ValueKey('statusBarWifi'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text('WI-FI',
            style: TextStyle(color: _labelColor, fontSize: 19 * unit, fontWeight: FontWeight.w600, letterSpacing: 0.4 * unit, height: 1.0)),
        SizedBox(width: 10 * unit),
        _bars(bars, 1),
      ],
    );
  }

  /// the four signal bars, [k] times their size in the bar
  Widget _bars(int bars, double k) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) SizedBox(width: 3 * k * unit),
          Container(
            width: 8 * k * unit,
            height: (8 + i * 6) * k * unit,
            decoration: BoxDecoration(
              color: i < bars ? _good : const Color(0x40FFFFFF),
              borderRadius: BorderRadius.circular(2 * unit),
            ),
          ),
        ],
      ],
    );
  }
}

/// Details on and off: first on the left of the comma's figures, which stay in view either way
class DetailsButton extends StatelessWidget {
  final bool on;
  final VoidCallback onTap;
  final double unit;

  /// a phone: in iOS points, as the upright Details row (a 15 pt label)
  final bool phone;

  const DetailsButton({super.key, required this.on, required this.onTap, required this.unit, this.phone = false});

  @override
  Widget build(BuildContext context) {
    final color = on ? _good : const Color(0xFFBFBFBF);
    return Material(
      // a button even when off: a quiet fill; on, a green tint, with a green label
      color: on ? const Color(0x333ADB6D) : const Color(0xFF16171A),
      borderRadius: BorderRadius.circular(12 * unit),
      child: InkWell(
        key: const ValueKey('statusDetails'),
        borderRadius: BorderRadius.circular(12 * unit),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(horizontal: phone ? 16 : 18 * unit),
          // as wide as its label: it sits on the left, not across the screen
          child: Align(widthFactor: 1, child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.insights, color: color, size: phone ? 20 : 30 * unit),
            SizedBox(width: phone ? 8 : 10 * unit),
            Text('Details', style: TextStyle(color: color, fontSize: phone ? 15 : 24 * unit, fontWeight: FontWeight.w600, height: 1.0)),
          ])),
        ),
      ),
    );
  }
}

/// the comma's figures as a 4 x 2 grid of tiles (a phone held upright), in iOS points:
/// 11 pt labels over 20 pt values
class StatusGrid extends StatelessWidget {
  final UIState uiState;
  final ClockMode clockMode;

  const StatusGrid({super.key, required this.uiState, required this.clockMode});

  static const _value = TextStyle(
      color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600, height: 1.0, fontFeatures: [FontFeature.tabularFigures()]);
  static const _suffix = TextStyle(color: Color(0xFFA6A6A6), fontSize: 11, fontWeight: FontWeight.w600, height: 1.0);

  @override
  Widget build(BuildContext context) {
    return ThrottledByVersion(
      key: const ValueKey('statusBar'),
      state: uiState,
      builder: (_) {
        final figures = statusBarFigures(uiState);
        final cells = <(String, Widget)>[
          (
            'TIME',
            ClockText(
              key: const ValueKey('statusBarClock'),
              mode: clockMode,
              style: _value,
              suffixStyle: _suffix,
              suffixGap: 2,
            )
          ),
          for (final (label, v, color) in figures.take(3)) (label, Text(v, style: _value.copyWith(color: color))),
          ('WI-FI', _signal(networkBars(uiState.networkStrength))),
          for (final (label, v, color) in figures.skip(3)) (label, Text(v, style: _value.copyWith(color: color))),
        ];
        Widget tile((String, Widget) cell) => Expanded(
              child: Container(
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(color: const Color(0xFF16171A), borderRadius: BorderRadius.circular(12)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text(cell.$1, maxLines: 1, style: _capsLabel),
                  const SizedBox(height: 6),
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: cell.$2),
                ]),
              ),
            );
        Widget row(int from) => Row(children: [
              for (var i = from; i < from + 4; i++) ...[if (i > from) const SizedBox(width: 8), tile(cells[i])],
            ]);
        return Column(mainAxisSize: MainAxisSize.min, children: [row(0), const SizedBox(height: 8), row(4)]);
      },
    );
  }

  static Widget _signal(int bars) => Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) const SizedBox(width: 2),
          Container(
            width: 4,
            height: 6.0 + i * 4,
            decoration: BoxDecoration(color: i < bars ? _good : const Color(0x40FFFFFF), borderRadius: BorderRadius.circular(1)),
          ),
        ],
      ]);
}

/// Details on and off as a full-width row under the figures (a phone held upright): the
/// switch on the left where a thumb finds it, a chevron saying it opens below, green when on
class DetailsRow extends StatelessWidget {
  final bool on;
  final VoidCallback onTap;

  const DetailsRow({super.key, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = on ? _good : Colors.white;
    return Material(
      color: on ? const Color(0x263ADB6D) : const Color(0xFF16171A),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: const ValueKey('statusDetails'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              Icon(Icons.insights, color: color, size: 20),
              const SizedBox(width: 10),
              Text('Details', style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w600, height: 1.0)),
              const Spacer(),
              Icon(on ? Icons.expand_less : Icons.expand_more, color: on ? _good : _labelColor, size: 22),
            ]),
          ),
        ),
      ),
    );
  }
}
