// the Gallery: recorded clips as a grid, newest first, with filters, bulk delete and the clip
// player. It fills the camera area (the menu and status bar stay). Sizes are in the redesign
// mockup's pixels, scaled by `unit` (design: claude/oprivview-record-gallery-design.md)

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/gallery/clip_player.dart';
import 'package:opview/selfdrive/ui/gallery/clip_playback.dart';
import 'package:opview/selfdrive/ui/gallery/export_ui.dart';
import 'package:opview/selfdrive/ui/shell/app_shell.dart' show isPhoneScreen;
import 'package:opview/selfdrive/ui/shell/menu_rail.dart' show formatRecordingTime;
import 'package:opview/services/recorder/clip_store.dart';
import 'package:opview/services/recorder/recorder.dart';
import 'package:opview/services/recorder/web_clip_store.dart';

enum ClipFilter { all, week, alerts, starred }

String clipFilterLabel(ClipFilter f) =>
    switch (f) { ClipFilter.all => 'All', ClipFilter.week => 'This week', ClipFilter.alerts => 'With alerts', ClipFilter.starred => 'Starred' };

List<Clip> filterClips(List<Clip> clips, ClipFilter f, DateTime now) => switch (f) {
      ClipFilter.all => clips,
      ClipFilter.week => [for (final c in clips) if (now.difference(c.start) < const Duration(days: 7)) c],
      ClipFilter.alerts => [for (final c in clips) if (c.hasAlert) c],
      ClipFilter.starred => [for (final c in clips) if (c.starred) c],
    };

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Today 5:43 PM", "Yesterday 9:15 PM", "Oct 30 7:44 AM"
String formatClipDate(DateTime t, DateTime now) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final time = '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  final day = DateTime(t.year, t.month, t.day), today = DateTime(now.year, now.month, now.day);
  final days = today.difference(day).inDays;
  if (days == 0) return 'Today $time';
  if (days == 1) return 'Yesterday $time';
  return '${_months[t.month - 1]} ${t.day} $time';
}

/// a mockup font size [px]: scaled by [u] on the head unit; on a phone, the nearest step of the
/// phone type scale (22 title, 17 section, 15 body, 13 caption, 11 badge) in pt
double galleryFont(double px, double u, bool phone) =>
    !phone ? px * u : px >= 30 ? 22 : px >= 25 ? 17 : px >= 22 ? 15 : px >= 18 ? 13 : 11;

/// a grey rounded button, as in the mockups
/// [tall]: at least 44 pt, for a finger (a phone), with the phone's 15 pt label
Widget galleryButton(double u, String text, VoidCallback onTap, {Key? key, Color? color, bool danger = false, Color? fill, bool tall = false}) {
  return Material(
    color: fill ?? (danger ? const Color(0xFFC92231) : const Color(0xFF2E3034)),
    borderRadius: BorderRadius.circular(12 * u),
    child: InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(12 * u),
      child: Container(
        constraints: BoxConstraints(minHeight: tall ? 44 : 0, minWidth: tall ? 44 : 0),
        padding: tall ? const EdgeInsets.symmetric(horizontal: 16) : EdgeInsets.symmetric(horizontal: 22 * u, vertical: 11 * u),
        child: Align(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(text,
                maxLines: 1,
                style: TextStyle(
                    color: color ?? Colors.white, fontSize: galleryFont(22, u, tall), fontWeight: tall ? FontWeight.w600 : FontWeight.bold, height: 1.0))),
      ),
    ),
  );
}

class GalleryView extends StatefulWidget {
  final Recorder recorder;
  final double unit;
  final ClipPlaybackFactory playback;

  /// load map tiles for a replayed overlay's mini map (off in tests)
  final bool mapTiles;

  const GalleryView({super.key, required this.recorder, required this.unit, this.playback = videoPlayerPlayback, this.mapTiles = true});

  @override
  State<GalleryView> createState() => _GalleryViewState();
}

class _GalleryViewState extends State<GalleryView> {
  List<Clip>? _clips;
  ClipFilter _filter = ClipFilter.all;
  Clip? _open;
  bool _selecting = false;
  final _selected = <String>{};
  int _seenVersion = -1;

  Recorder get _rec => widget.recorder;

  @override
  void initState() {
    super.initState();
    _rec.addListener(_recorderChanged);
    _load();
  }

  @override
  void dispose() {
    _rec.removeListener(_recorderChanged);
    super.dispose();
  }

  void _recorderChanged() {
    if (_rec.clipsVersion != _seenVersion) _load();
  }

  Future<void> _load() async {
    _seenVersion = _rec.clipsVersion;
    final store = await _rec.store();
    final clips = store == null ? <Clip>[] : await store.list();
    if (!mounted) return;
    setState(() {
      _clips = clips;
      final open = _open;
      if (open != null) _open = clips.where((c) => c.id == open.id).firstOrNull;
      _selected.retainAll(clips.map((c) => c.id));
    });
  }

  Future<void> _star(Clip clip, bool starred) async {
    final store = await _rec.store();
    if (store == null) return;
    final updated = await store.setStarred(clip, starred);
    if (!mounted) return;
    setState(() {
      _clips = [for (final c in _clips ?? <Clip>[]) c.id == clip.id ? updated : c];
      if (_open?.id == clip.id) _open = updated;
    });
  }

  Future<void> _delete(List<Clip> clips) async {
    final phone = isPhoneScreen(MediaQuery.sizeOf(context));
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,  // a short screen (a phone sideways, the keyboard up) scrolls rather than overflows
        title: Text(clips.length == 1 ? 'Delete this clip?' : 'Delete ${clips.length} clips?'),
        content: Text(phone ? 'They are removed from this phone.' : 'They are removed from the head unit.'),
        actions: [
          TextButton(key: const ValueKey('deleteCancel'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('deleteConfirm'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC92231)),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final store = await _rec.store();
    if (store == null) return;
    for (final c in clips) {
      await store.delete(c);
    }
    _open = null;
    _selecting = false;
    _selected.clear();
    await _load();
  }

  /// the player for [clip], or the grid with null; a finished export's toast closes with the page it was on
  void _show(Clip? clip) {
    _rec.exporter.dismiss();  // does nothing while an export runs
    setState(() => _open = clip);
  }

  /// open [clip] in the player; what's no longer in Videos is forgotten
  Future<void> _openClip(Clip clip) async {
    _show(clip);
    final checked = await _rec.exporter.check(clip);
    if (!mounted || identical(checked, clip)) return;
    setState(() {
      _clips = [for (final c in _clips ?? <Clip>[]) c.id == checked.id ? checked : c];
      if (_open?.id == checked.id) _open = checked;
    });
  }

  /// Export: a screen recording goes straight in; a clip with drive data asks what to make
  Future<void> _export(Clip clip) async {
    final x = _rec.exporter;
    if (x.running) return;  // its note shows how far it is
    if (!clip.hasDriveData) {
      // in Videos already: show it there
      final uri = clip.exports[ExportKind.recorded];
      if (uri != null) {
        await _rec.platform.openVideo(uri);
      } else {
        x.start(clip, const [ExportKind.recorded]);
      }
      return;
    }
    final choice = await showExportSheet(context, clip, widget.unit);
    if (choice == null || !mounted) return;
    x.start(clip, choice.kinds, size: choice.size);
  }

  /// Share…: the exported copy (asks which, when there are two)
  Future<void> _share(Clip clip) async {
    final k = await showSharePicker(context, clip, widget.unit);
    final uri = k == null ? null : clip.exports[k];
    if (uri != null) await _rec.platform.shareVideo(uri);
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.unit;
    final phone = isPhoneScreen(MediaQuery.sizeOf(context));
    return Stack(children: [
      Positioned.fill(child: _page()),
      Positioned(
        // a phone: across the Gallery inside its 16 pt margins, upright or sideways (beside the rail)
        left: phone ? 16 : null,
        right: phone ? 16 : 24 * u,
        bottom: phone ? 16 : 24 * u,
        child: ExportNote(
          exporter: _rec.exporter,
          unit: u,
          onOpen: (uri) => _rec.platform.openVideo(uri),
        ),
      ),
    ]);
  }

  Widget _page() {
    final open = _open;
    if (open != null) {
      return ClipPlayer(
        key: ValueKey('player_${open.id}'),
        clip: open,
        unit: widget.unit,
        playback: widget.playback,
        settings: _rec.settings,
        mapTiles: widget.mapTiles,
        onBack: () => _show(null),
        onStar: (s) => _star(open, s),
        onExport: () => _export(open),
        onShare: open.inVideos ? () => _share(open) : null,
        onDelete: () => _delete([open]),
        exporter: _rec.exporter,
      );
    }
    final u = widget.unit;
    final all = _clips;
    final now = DateTime.now();
    final shown = all == null ? <Clip>[] : filterClips(all, _filter, now);
    final used = (all ?? const <Clip>[]).fold<int>(0, (s, c) => s + c.bytes);
    final limit = _rec.settings.storageLimitGb * 1024 * 1024 * 1024;
    // a phone held upright: the storage gets its own line and the note goes under it
    final narrow = MediaQuery.sizeOf(context).width < 1000 * u;
    // a phone held sideways: the wide layout, with the phone's margin and finger-sized buttons
    final phone = isPhoneScreen(MediaQuery.sizeOf(context));
    final side = phone && !narrow;
    double font(double px) => galleryFont(px, u, phone);
    final usage = Text('${formatBytes(used)} of ${_rec.settings.storageLimitGb} GB',
        key: const ValueKey('galleryUsage'), style: TextStyle(color: const Color(0xFFBFBFBF), fontSize: font(21), height: 1.0));
    final count = Text(all == null ? '' : '${all.length} ${all.length == 1 ? 'clip' : 'clips'}',
        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: phone ? 13 : 22 * u, height: 1.0));
    Widget meter(double? width) => Container(
          width: width,
          height: 10 * u,
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(color: const Color(0xFF2E3034), borderRadius: BorderRadius.circular(5 * u)),
          child: FractionallySizedBox(
            widthFactor: limit <= 0 ? 0 : (used / limit).clamp(0.0, 1.0),
            heightFactor: 1,
            child: DecoratedBox(decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(5 * u))),
          ),
        );
    return Container(
      key: const ValueKey('galleryView'),
      color: const Color(0xFF0E0F10),  // the app's own background (shellBarColor)
      // a phone: the screen's 16 pt margin, like the other pages
      padding: narrow ? const EdgeInsets.fromLTRB(16, 12, 16, 0) : side ? const EdgeInsets.fromLTRB(16, 8, 16, 0) : EdgeInsets.fromLTRB(20 * u, 26 * u, 20 * u, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Text('Gallery', style: TextStyle(color: Colors.white, fontSize: font(34), fontWeight: FontWeight.bold, height: 1.0)),
            SizedBox(width: phone ? 12 : 18 * u),
            // one part takes the room in between, so the buttons sit at the right edge (two
            // flexible parts would split it, and a short one leaves its half empty): upright the
            // count, which gives way first; sideways the storage, pushed against the buttons
            if (narrow)
              Expanded(child: count)
            else ...[
              count,
              Expanded(
                  child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(width: 16 * u),
                          usage,
                          SizedBox(width: 14 * u),
                          meter(220 * u),
                        ]),
                      ),
                    ),
              ),
              SizedBox(width: 16 * u),
            ],
            if (_selecting) ...[
              galleryButton(u, 'Delete (${_selected.length})', () {
                final pick = [for (final c in all ?? <Clip>[]) if (_selected.contains(c.id)) c];
                if (pick.isNotEmpty) _delete(pick);
              }, key: const ValueKey('galleryDeleteSelected'), danger: _selected.isNotEmpty, tall: narrow || side),
              SizedBox(width: 12 * u),
              galleryButton(u, 'Cancel', () => setState(() {
                    _selecting = false;
                    _selected.clear();
                  }), key: const ValueKey('gallerySelectCancel'), tall: narrow || side),
            ] else
              galleryButton(u, 'Select', () => setState(() => _selecting = true), key: const ValueKey('gallerySelect'), tall: narrow || side),
          ]),
          SizedBox(height: phone ? 12 : 18 * u),
          // the chips wrap onto a second line rather than scrolling sideways
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              flex: 6,
              // a phone: the filters share the full width, like a segmented control
              child: narrow
                  ? Row(children: [
                      for (final f in ClipFilter.values) ...[
                        if (f != ClipFilter.values.first) const SizedBox(width: 8),
                        Expanded(child: _chip(f, phone)),
                      ],
                    ])
                  : Wrap(spacing: 10 * u, runSpacing: 10 * u, children: [for (final f in ClipFilter.values) _chip(f, phone)]),
            ),
            if (!narrow)
              Flexible(
                flex: 3,
                child: Text('Over ${_rec.settings.storageLimitGb} GB the oldest unstarred clips are removed',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: font(19))),
              ),
          ]),
          // narrow (a phone held upright): the storage on its own line
          if (narrow) ...[
            const SizedBox(height: 16),
            Row(children: [usage, SizedBox(width: 14 * u), Expanded(child: meter(null))]),
            const SizedBox(height: 8),
            Text('Over ${_rec.settings.storageLimitGb} GB the oldest unstarred clips are removed',
                maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: font(19))),
          ],
          SizedBox(height: phone ? 16 : 18 * u),
          Expanded(
            child: all == null
                ? const SizedBox.shrink()
                : shown.isEmpty
                    ? Center(
                        child: Text(
                          all.isEmpty ? 'No clips yet. Tap Record to save the last minute and what follows' : 'No clips here',
                          key: const ValueKey('galleryEmpty'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: font(24)),
                        ),
                      )
                    : LayoutBuilder(builder: (context, c) => GridView.builder(
                        padding: EdgeInsets.only(bottom: side ? 16 : 20 * u),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          // four across the head unit, two on a phone held upright
                          crossAxisCount: narrow ? 2 : (c.maxWidth / (380 * u)).floor().clamp(1, 4),
                          mainAxisSpacing: narrow ? 16 : side ? 12 : 26 * u,
                          crossAxisSpacing: narrow ? 12 : side ? 12 : 22 * u,
                          childAspectRatio: 1.25,
                        ),
                        itemCount: shown.length,
                        itemBuilder: (context, i) => _card(shown[i], now, phone),
                      )),
          ),
        ],
      ),
    );
  }

  /// [phone]: 44 pt tall, the label at 13 pt
  Widget _chip(ClipFilter f, bool phone) {
    final u = widget.unit;
    final on = f == _filter;
    return InkWell(
      key: ValueKey('galleryFilter_${f.name}'),
      onTap: () => setState(() => _filter = f),
      borderRadius: BorderRadius.circular(22 * u),
      child: Container(
        constraints: BoxConstraints(minHeight: phone ? 44 : 0, minWidth: phone ? 44 : 0),
        padding: phone ? const EdgeInsets.symmetric(horizontal: 12) : EdgeInsets.symmetric(horizontal: 20 * u, vertical: 9 * u),
        decoration: BoxDecoration(color: on ? const Color(0xFF2E3034) : const Color(0xFF1A1B1D), borderRadius: BorderRadius.circular(22 * u)),
        child: Align(
          widthFactor: 1,
          heightFactor: 1,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(clipFilterLabel(f),
                style: TextStyle(color: on ? Colors.white : const Color(0xFF9A9A9A), fontSize: galleryFont(21, u, phone), fontWeight: FontWeight.w600, height: 1.0)),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color bg, bool phone) {
    final u = widget.unit;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10 * u, vertical: 4 * u),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8 * u)),
      child: Text(text, style: TextStyle(color: Colors.white, fontSize: galleryFont(17, u, phone), fontWeight: FontWeight.bold, height: 1.0)),
    );
  }

  Widget _card(Clip clip, DateTime now, bool phone) {
    final u = widget.unit;
    final selected = _selected.contains(clip.id);
    final placeholder = Container(
      color: const Color(0xFF1C1D1F),
      child: Icon(Icons.movie_outlined, color: const Color(0xFF5A5B5E), size: 48 * u),
    );
    return InkWell(
      key: ValueKey('clip_${clip.id}'),
      onTap: () {
        if (_selecting) {
          setState(() {
            if (selected) {
              _selected.remove(clip.id);
            } else {
              _selected.add(clip.id);
            }
          });
        } else {
          _openClip(clip);
        }
      },
      borderRadius: BorderRadius.circular(16 * u),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16 * u),
              child: Stack(fit: StackFit.expand, children: [
                // the web: made from the clip's video once and kept in IndexedDB (its paths aren't real files)
                kIsWeb
                    ? FutureBuilder(
                        future: webClipThumbnail(clip.video.path),
                        builder: (_, s) => s.data == null ? placeholder : Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true),
                      )
                    : Image.file(clip.thumbnail, fit: BoxFit.cover, errorBuilder: (_, __, ___) => placeholder),
                Positioned(right: 10 * u, bottom: 10 * u, child: _badge(formatRecordingTime(clip.duration), const Color(0xBF000000), phone)),
                if (clip.inVideos)
                  Positioned(
                    left: 10 * u,
                    bottom: 10 * u,
                    child: Container(
                      key: ValueKey('inVideos_${clip.id}'),
                      padding: EdgeInsets.symmetric(horizontal: 10 * u, vertical: 4 * u),
                      decoration: BoxDecoration(color: const Color(0xBF000000), borderRadius: BorderRadius.circular(8 * u)),
                      child: Text('⤓ in Videos',
                          style: TextStyle(color: const Color(0xFF7FE39B), fontSize: galleryFont(17, u, phone), fontWeight: FontWeight.bold, height: 1.0)),
                    ),
                  ),
                if (clip.hasAlert) Positioned(left: 10 * u, top: 10 * u, child: _badge('ALERT', const Color(0xE6C92231), phone)),
                if (clip.starred)
                  Positioned(
                    right: 10 * u,
                    top: 6 * u,
                    child: Text('★', key: ValueKey('star_${clip.id}'), style: TextStyle(color: const Color(0xFFFFC83D), fontSize: phone ? 17 : 30 * u)),
                  ),
                if (_selecting)
                  Container(
                    decoration: BoxDecoration(
                      color: selected ? const Color(0x553D8BFF) : const Color(0x33000000),
                      border: Border.all(color: selected ? const Color(0xFF3D8BFF) : Colors.transparent, width: 4 * u),
                      borderRadius: BorderRadius.circular(16 * u),
                    ),
                    alignment: Alignment.topLeft,
                    padding: EdgeInsets.all(10 * u),
                    child: Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked, color: Colors.white, size: 34 * u),
                  ),
              ]),
            ),
          ),
          SizedBox(height: phone ? 8 : 10 * u),
          Text(formatClipDate(clip.start, now),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white, fontSize: galleryFont(23, u, phone), fontWeight: FontWeight.w600, height: 1.0)),
          SizedBox(height: phone ? 4 : 6 * u),
          Text(formatBytes(clip.bytes), style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: galleryFont(18, u, phone), height: 1.0)),
        ],
      ),
    );
  }
}
