// Export to Videos in the Gallery (design: claude/riview-export-to-videos-design.md; mockups
// export-*.png): the sheet that picks what to export, the note that follows it (progress, then
// a Saved toast with Open in Gallery app) and the picker when both versions are in Videos.
// Sizes are in the redesign mockup's pixels, scaled by `unit`

import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/gallery/gallery_view.dart' show formatClipDate, galleryButton, galleryFont;
import 'package:opview/selfdrive/ui/shell/app_shell.dart' show isPhoneScreen;
import 'package:opview/selfdrive/ui/shell/menu_rail.dart' show formatRecordingTime;
import 'package:opview/services/platform_info.dart';
import 'package:opview/services/recorder/clip_export.dart';
import 'package:opview/services/recorder/clip_store.dart';

const exportBlue = Color(0xFF3D8DF5);
const _panel = Color(0xFF1C1D20);
const _grey = Color(0xFF9A9A9A);

/// exports land in Photos on iPhone (native and the web app), Android's Videos › RiView otherwise
final bool _photos = kIsWeb || isNativeIOS;

/// the app the exports land in
final String _videosApp = _photos ? 'Photos' : 'Videos';

/// how long the Saved toast stays
const exportToastTime = Duration(seconds: 5);

// the Saved toast: a subtle green (white text 14:1 on it, its edge 3:1 against the page)
const _successFill = Color(0xFF14301F);
const _successEdge = Color(0xFF2F6B47);
const _successButton = Color(0xFF1E4A31);
const _successCheck = Color(0xFF34C759);

/// [phone]: at least 44 pt, the primary button's 17 pt label
Widget _blueButton(double u, String text, VoidCallback onTap, {Key? key, bool phone = false}) => Material(
      color: exportBlue,
      borderRadius: BorderRadius.circular(12 * u),
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(12 * u),
        child: Container(
          constraints: BoxConstraints(minHeight: phone ? 44 : 0),
          alignment: phone ? Alignment.center : null,
          padding: phone ? const EdgeInsets.symmetric(horizontal: 16) : EdgeInsets.symmetric(horizontal: 22 * u, vertical: 11 * u),
          child: Text(text, style: TextStyle(color: Colors.white, fontSize: phone ? 17 : 22 * u, fontWeight: FontWeight.bold, height: 1.0)),
        ),
      ),
    );

/// a row to tick (or pick) in the sheets
Widget _option(double u, bool phone, {required Key key, required bool on, required bool radio, required String title, String? detail, String? tag, required VoidCallback onTap}) {
  return Padding(
    padding: EdgeInsets.only(bottom: 12 * u),
    child: Material(
      color: on ? const Color(0xFF1E2633) : const Color(0xFF232428),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16 * u),
        side: BorderSide(color: on ? exportBlue : Colors.transparent, width: 3 * u),
      ),
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(16 * u),
        child: Padding(
          padding: EdgeInsets.fromLTRB(18 * u, 16 * u, 20 * u, 16 * u),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(
              radio ? (on ? Icons.radio_button_checked : Icons.radio_button_unchecked) : (on ? Icons.check_box : Icons.check_box_outline_blank),
              color: on ? exportBlue : _grey,
              size: 34 * u,
            ),
            SizedBox(width: 16 * u),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(title, style: TextStyle(color: Colors.white, fontSize: galleryFont(25, u, phone), fontWeight: FontWeight.bold))),
                  if (tag != null) Text(tag, style: TextStyle(color: _grey, fontSize: galleryFont(18, u, phone))),
                ]),
                if (detail != null) ...[
                  SizedBox(height: 4 * u),
                  Text(detail, style: TextStyle(color: const Color(0xFFB0B0B0), fontSize: galleryFont(20, u, phone), height: 1.3)),
                ],
              ]),
            ),
          ]),
        ),
      ),
    ),
  );
}

Widget _sheet(double u, {required Key key, required List<Widget> children}) => Dialog(
      key: key,
      backgroundColor: _panel,
      insetPadding: EdgeInsets.symmetric(horizontal: 40 * u, vertical: 24 * u),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24 * u)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 880 * u),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(30 * u),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ),
    );

/// what to export of a "Camera + drive data" clip: the kinds ticked and the overlay's size
class ExportChoice {
  final List<ExportKind> kinds;
  final Size size;
  const ExportChoice(this.kinds, this.size);
}

/// the sheet for a clip with drive data (a screen recording has nothing to choose)
Future<ExportChoice?> showExportSheet(BuildContext context, Clip clip, double u) => showDialog<ExportChoice>(
      context: context,
      builder: (context) => _ExportSheet(clip: clip, unit: u),
    );

class _ExportSheet extends StatefulWidget {
  final Clip clip;
  final double unit;
  const _ExportSheet({required this.clip, required this.unit});

  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  // what's in Videos already starts unticked
  late final _kinds = <ExportKind>{
    if (!widget.clip.exports.containsKey(ExportKind.overlay)) ExportKind.overlay,
    if (widget.clip.exports.containsKey(ExportKind.overlay) && !widget.clip.exports.containsKey(ExportKind.camera)) ExportKind.camera,
  };
  Size _size = exportSizes.first;

  void _toggle(ExportKind k) => setState(() => _kinds.contains(k) ? _kinds.remove(k) : _kinds.add(k));

  String _minutes(Duration d) {
    // about 1 to 1.5 times the clip's length on the head unit
    final lo = (d.inSeconds / 60).ceil(), hi = (d.inSeconds * 1.5 / 60).ceil();
    return lo >= hi ? '≈ $lo min to prepare' : '≈ $lo–$hi min to prepare';
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.unit, clip = widget.clip;
    final phone = isPhoneScreen(MediaQuery.sizeOf(context));
    double font(double px) => galleryFont(px, u, phone);
    final names = [for (final k in ExportKind.values) if (_kinds.contains(k)) exportName(clip, k)];
    String? inVideos(ExportKind k) => clip.exports.containsKey(k) ? 'in $_videosApp ✓' : null;
    return _sheet(u, key: const ValueKey('exportSheet'), children: [
      Text('Export to $_videosApp', style: TextStyle(color: Colors.white, fontSize: font(32), fontWeight: FontWeight.bold)),
      SizedBox(height: 8 * u),
      Text('${formatClipDate(clip.start, DateTime.now())} · ${formatRecordingTime(clip.duration)} · saved to ${_photos ? 'Photos' : 'your Gallery'}, ready to share from there',
          style: TextStyle(color: _grey, fontSize: font(21))),
      SizedBox(height: 20 * u),
      _option(u, phone,
          key: const ValueKey('exportOverlay'),
          on: _kinds.contains(ExportKind.overlay),
          radio: false,
          title: exportKindLabel(ExportKind.overlay),
          detail: 'Path, lead car, speed, max and speed limit drawn into the video, as in the player.',
          tag: inVideos(ExportKind.overlay) ?? _minutes(clip.duration),
          onTap: () => _toggle(ExportKind.overlay)),
      _option(u, phone,
          key: const ValueKey('exportCamera'),
          on: _kinds.contains(ExportKind.camera),
          radio: false,
          title: exportKindLabel(ExportKind.camera),
          detail: 'Just the road, a copy of the recording.',
          tag: inVideos(ExportKind.camera) ?? 'ready in seconds',
          onTap: () => _toggle(ExportKind.camera)),
      SizedBox(height: 4 * u),
      Row(children: [
        Text('Overlay size:', style: TextStyle(color: _grey, fontSize: font(21))),
        for (final s in exportSizes) ...[
          SizedBox(width: 12 * u),
          ChoiceChip(
            key: ValueKey('exportSize_${s.width.round()}'),
            label: Text(exportSizeLabel(s), style: TextStyle(fontSize: font(21), fontWeight: FontWeight.bold, color: _size == s ? Colors.black : Colors.white)),
            selected: _size == s,
            showCheckmark: false,
            selectedColor: const Color(0xFFE8E8E8),
            backgroundColor: const Color(0xFF2C2E32),
            onSelected: (_) => setState(() => _size = s),
          ),
        ],
      ]),
      SizedBox(height: 16 * u),
      if (names.isNotEmpty)
        Text('Saved in ${_photos ? 'Photos' : 'Videos › RiView'} as ${names.join(', ')}', style: TextStyle(color: _grey, fontSize: font(19))),
      SizedBox(height: 22 * u),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        galleryButton(u, 'Cancel', () => Navigator.of(context).pop(), key: const ValueKey('exportSheetCancel'), tall: phone),
        SizedBox(width: 14 * u),
        Opacity(
          opacity: _kinds.isEmpty ? 0.4 : 1,
          child: _blueButton(u, 'Export', () {
            if (_kinds.isEmpty) return;
            Navigator.of(context).pop(ExportChoice([for (final k in ExportKind.values) if (_kinds.contains(k)) k], _size));
          }, key: const ValueKey('exportStart'), phone: phone),
        ),
      ]),
    ]);
  }
}

/// which exported version to share, when there's more than one
Future<ExportKind?> showSharePicker(BuildContext context, Clip clip, double u) {
  final kinds = [for (final k in ExportKind.values) if (clip.exports.containsKey(k)) k];
  if (kinds.isEmpty) return Future.value(null);
  if (kinds.length == 1) return Future.value(kinds.single);
  return showDialog<ExportKind>(
    context: context,
    builder: (context) {
      final phone = isPhoneScreen(MediaQuery.sizeOf(context));
      double font(double px) => galleryFont(px, u, phone);
      var pick = kinds.first;  // the overlay one, when there is one
      return StatefulBuilder(
        builder: (context, setState) => _sheet(u, key: const ValueKey('sharePicker'), children: [
          Text('Share which video?', style: TextStyle(color: Colors.white, fontSize: font(32), fontWeight: FontWeight.bold)),
          SizedBox(height: 8 * u),
          Text(_photos ? 'Both are in Photos' : 'Both are in Videos › RiView', style: TextStyle(color: _grey, fontSize: font(21))),
          SizedBox(height: 20 * u),
          for (final k in kinds)
            _option(u, phone,
                key: ValueKey('share_${k.name}'),
                on: pick == k,
                radio: true,
                title: exportKindLabel(k),
                detail: exportName(clip, k),
                onTap: () => setState(() => pick = k)),
          SizedBox(height: 14 * u),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            galleryButton(u, 'Cancel', () => Navigator.of(context).pop(), key: const ValueKey('sharePickerCancel'), tall: phone),
            SizedBox(width: 14 * u),
            _blueButton(u, 'Share…', () => Navigator.of(context).pop(pick), key: const ValueKey('sharePickerGo'), phone: phone),
          ]),
        ]),
      );
    },
  );
}

/// the note at the bottom right while an export runs, and the toast when it's done
class ExportNote extends StatefulWidget {
  final ClipExporter exporter;
  final double unit;
  final void Function(String uri) onOpen;

  const ExportNote({super.key, required this.exporter, required this.unit, required this.onOpen});

  @override
  State<ExportNote> createState() => _ExportNoteState();
}

class _ExportNoteState extends State<ExportNote> {
  Timer? _timer;
  ExportJob? _timed;

  ClipExporter get exporter => widget.exporter;

  @override
  void initState() {
    super.initState();
    exporter.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    exporter.removeListener(_sync);
    _timer?.cancel();
    // leaving the Gallery closes a finished note for good (after this frame: the tree is locked now)
    final j = exporter.job;
    if (j != null && !j.running) scheduleMicrotask(() => exporter.job == j ? exporter.dismiss() : null);
    super.dispose();
  }

  /// a toast (saved, or not saved) goes by itself after a while; a new job (or none) drops the old timer
  void _sync() {
    final j = exporter.job;
    final done = j != null && (j.phase == ExportPhase.done || j.backedOut) ? j : null;
    if (done == _timed) return;
    _timer?.cancel();
    _timed = done;
    _timer = done == null
        ? null
        : Timer(exportToastTime, () {
            if (exporter.job == done) exporter.dismiss();
          });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: exporter,
      builder: (context, _) {
        final j = exporter.job;
        // the iPhone's share sheet opens at once: no saving note before it
        final shown = j != null && (j.phase == ExportPhase.cancelled ? j.backedOut : !(kIsWeb && j.running));
        return AnimatedSwitcher(
          // a short slide in from the right with a fade, and back out the same way; none with Reduce Motion
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(position: Tween(begin: const Offset(0.12, 0), end: Offset.zero).animate(a), child: child),
          ),
          layoutBuilder: (current, previous) =>
              Stack(alignment: Alignment.bottomRight, fit: StackFit.passthrough, children: [...previous, if (current != null) current]),
          // one key per job: saving turns into saved in place, without sliding again
          child: shown ? KeyedSubtree(key: ObjectKey(j), child: _note(context, j)) : const SizedBox.shrink(),
        );
      },
    );
  }

  Widget _note(BuildContext context, ExportJob j) {
    final u = widget.unit;
    final phone = isPhoneScreen(MediaQuery.sizeOf(context));
    final saved = j.phase == ExportPhase.done;
    // the saved and not-saved toasts are compact; head units keep the big card while saving
    final toast = saved || j.backedOut;
    // a phone: the app's own note (snackBarTheme in app.dart), the same size saving and saved, upright and sideways
    final note = Theme.of(context).snackBarTheme;
    final radius = phone ? 14.0 : 18 * u;
    return Container(
      key: const ValueKey('exportNote'),
      // a phone: the Gallery's width inside its 16 pt margins (gallery_view.dart places it)
      width: phone ? null : 640 * u,
      padding: phone
          ? const EdgeInsets.fromLTRB(16, 12, 12, 12)
          : toast
              ? EdgeInsets.fromLTRB(22 * u, 14 * u, 14 * u, 14 * u)
              : EdgeInsets.fromLTRB(26 * u, 22 * u, 26 * u, 20 * u),
      decoration: saved
          ? BoxDecoration(color: _successFill, borderRadius: BorderRadius.circular(radius), border: Border.all(color: _successEdge))
          : phone || toast
              ? ShapeDecoration(
                  color: note.backgroundColor ?? _panel,
                  shape: note.shape ?? RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
                )
              : BoxDecoration(
                  color: _panel,
                  borderRadius: BorderRadius.circular(22 * u),
                  border: Border.all(color: const Color(0xFF2C2E32), width: 2 * u),
                  boxShadow: const [BoxShadow(color: Colors.black87, blurRadius: 40)],
                ),
      child: j.backedOut
          ? _notSaved(u, phone)
          : switch (j.phase) {
              ExportPhase.running => phone ? _runningPhone(j) : _running(j, u, phone),
              ExportPhase.done => _done(context, j, u, phone),
              _ => _failed(j, u, phone),
            },
    );
  }

  /// the share sheet was closed without saving: a small note, no button
  Widget _notSaved(double u, bool phone) => Row(children: [
        Icon(Icons.info_outline, color: _grey, size: phone ? 22 : 30 * u),
        SizedBox(width: phone ? 12 : 16 * u),
        Expanded(
          child: Padding(
            // the saved toast's height without its button
            padding: EdgeInsets.symmetric(vertical: phone ? 10 : 12 * u),
            child: Text('Not saved to $_videosApp',
                key: const ValueKey('exportNotSaved'),
                style: TextStyle(color: Colors.white, fontSize: phone ? 15 : galleryFont(22, u, false), fontWeight: FontWeight.w500)),
          ),
        ),
      ]);

  Widget _running(ExportJob j, double u, bool phone) {
    double font(double px) => galleryFont(px, u, phone);
    final k = j.current;
    final title = k == ExportKind.overlay ? 'Exporting with the overlay' : 'Saving to $_videosApp';
    final saved = [for (final s in j.saved.keys) '${exportKindLabel(s)}: saved ✓'];
    final status = j.waiting
        ? 'Waiting for Record to finish the clip'
        : k == ExportKind.overlay
            ? (j.left == null ? 'Starting…' : 'About ${formatTimeLeft(j.left!)} left')
            : 'Copying…';
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
        Expanded(child: Text(title, style: TextStyle(color: Colors.white, fontSize: font(25), fontWeight: FontWeight.bold))),
        if (k == ExportKind.overlay)
          Text('${formatRecordingTime(j.done)} of ${formatRecordingTime(j.clip.duration)}', style: TextStyle(color: _grey, fontSize: font(21))),
      ]),
      SizedBox(height: 14 * u),
      ClipRRect(
        borderRadius: BorderRadius.circular(6 * u),
        child: LinearProgressIndicator(
          key: const ValueKey('exportProgress'),
          value: j.progress,
          minHeight: 12 * u,
          color: exportBlue,
          backgroundColor: const Color(0xFF2E3034),
        ),
      ),
      SizedBox(height: 12 * u),
      Row(children: [
        Expanded(
          child: Text([status, ...saved].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: _grey, fontSize: font(20))),
        ),
        SizedBox(width: 12 * u),
        galleryButton(u, 'Cancel', exporter.cancel, key: const ValueKey('exportCancel'), tall: phone),
      ]),
    ]);
  }

  /// a phone: saving in the same shape as the Saved toast, the title and Cancel over a thin bar
  Widget _runningPhone(ExportJob j) {
    final k = j.current;
    final title = j.waiting
        ? 'Waiting for Record to finish'
        : k == ExportKind.overlay
            ? (j.left == null ? 'Exporting with the overlay…' : 'Exporting · about ${formatTimeLeft(j.left!)} left')
            : 'Saving to $_videosApp…';
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
        ),
        const SizedBox(width: 12),
        _toastButton('Cancel', exporter.cancel, const Color(0xFF3A3B3F), key: const ValueKey('exportCancel')),
      ]),
      const SizedBox(height: 10),
      ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          key: const ValueKey('exportProgress'),
          value: j.progress,
          minHeight: 4,
          color: exportBlue,
          backgroundColor: const Color(0xFF3A3B3F),
        ),
      ),
    ]);
  }

  /// the toasts' one button: 44 pt tall, filled, white label
  Widget _toastButton(String text, VoidCallback onTap, Color fill, {Key? key, double u = 1, bool phone = true}) => Material(
        color: fill,
        borderRadius: BorderRadius.circular(phone ? 10 : 12 * u),
        child: InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(phone ? 10 : 12 * u),
          child: Container(
            constraints: BoxConstraints(minHeight: phone ? 44 : 56 * u),
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: phone ? 14 : 20 * u),
            child: Text(text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: phone ? 15 : galleryFont(21, u, false), fontWeight: FontWeight.w600, height: 1.15)),
          ),
        ),
      );

  Widget _done(BuildContext context, ExportJob j, double u, bool phone) {
    double font(double px) => galleryFont(px, u, phone);
    // the overlay one first, as in the share picker
    final first = j.saved[ExportKind.overlay] ?? j.saved.values.first;
    return Row(children: [
      Container(
        width: phone ? 24 : 32 * u,
        height: phone ? 24 : 32 * u,
        decoration: const BoxDecoration(color: _successCheck, shape: BoxShape.circle),
        child: Icon(Icons.check, color: _successFill, size: phone ? 16 : 22 * u),
      ),
      SizedBox(width: phone ? 12 : 16 * u),
      Expanded(
        child: Text(_photos ? 'Saved to Photos' : 'Saved to Videos › RiView',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white, fontSize: phone ? 15 : font(22), fontWeight: phone ? FontWeight.w600 : FontWeight.bold)),
      ),
      SizedBox(width: phone ? 12 : 16 * u),
      // at most half the toast, its label on two lines if it must be (a narrow phone upright)
      Flexible(
        child: _toastButton(_photos ? 'Open in Photos' : 'Open in Gallery app', () {
          widget.onOpen(first);
          exporter.dismiss();
        }, _successButton, key: const ValueKey('exportOpen'), u: u, phone: phone),
      ),
    ]);
  }

  Widget _failed(ExportJob j, double u, bool phone) {
    double font(double px) => galleryFont(px, u, phone);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Export didn\'t finish', style: TextStyle(color: Colors.white, fontSize: font(25), fontWeight: FontWeight.bold)),
        SizedBox(height: 6 * u),
        Text(
          [j.error ?? 'Something went wrong', if (j.saved.isNotEmpty) '${j.saved.keys.map(exportKindLabel).join(', ')}: saved ✓'].join(' · '),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: _grey, fontSize: font(20)),
        ),
        SizedBox(height: 14 * u),
        Align(alignment: Alignment.centerRight, child: galleryButton(u, 'OK', exporter.dismiss, key: const ValueKey('exportOk'), tall: phone)),
      ]);
  }
}
