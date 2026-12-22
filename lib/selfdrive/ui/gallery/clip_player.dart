// one clip: the video (overlay burned in), a scrubber with what happened during it, and
// Star, Export (to Android's Videos; then Share… sends the exported copy), Delete. Sizes are in
// the redesign mockup's pixels, scaled by `unit`.
// A "Camera + drive data" clip is the camera alone: its drive data is played into a UIState of
// its own and the overlay drawn over the video as it plays (Overlay toggles it)

import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:opview/common/transformations.dart' show FrameTransform;
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/services/app_settings.dart';
import 'package:opview/services/platform_info.dart';
import 'package:opview/services/recorder/drive_data.dart';
import 'package:opview/selfdrive/ui/gallery/clip_playback.dart';
import 'package:opview/selfdrive/ui/gallery/gallery_view.dart' show formatClipDate, galleryButton, galleryFont;
import 'package:opview/selfdrive/ui/shell/app_shell.dart' show isPhoneScreen;
import 'package:opview/selfdrive/ui/shell/menu_rail.dart' show formatRecordingTime;
import 'package:opview/services/recorder/clip_export.dart';
import 'package:opview/services/recorder/clip_store.dart';

const scrubDisengaged = Color(0xFF6E6E6E);
const scrubAlert = Color(0xFFC92231);
const scrubEngaged = Color(0xFF17C653);
const _starColor = Color(0xFFFFC83D);
const _shareBlue = Color(0xFF3D8DF5);

Color scrubColor(DriveEventKind k) => switch (k) {
      DriveEventKind.disengaged => scrubDisengaged,
      DriveEventKind.alert => scrubAlert,
      DriveEventKind.engaged => scrubEngaged,
    };

typedef DriveDataLoader = Future<List<DriveLine>> Function(File file);

class ClipPlayer extends StatefulWidget {
  final Clip clip;
  final double unit;
  final ClipPlaybackFactory playback;

  /// the overlay's look (sections, units...) for a drive data clip
  final AppSettings? settings;
  final DriveDataLoader loadDriveData;

  /// load map tiles for the overlay's mini map (off in tests)
  final bool mapTiles;
  final VoidCallback onBack;
  final ValueChanged<bool> onStar;
  /// Export to Videos (export_ui.dart)
  final VoidCallback onExport;

  /// share what's in Videos; null until the clip has been exported
  final VoidCallback? onShare;
  final VoidCallback onDelete;

  /// the export running (the button shows how far it is)
  final ClipExporter? exporter;

  const ClipPlayer({
    super.key,
    required this.clip,
    required this.unit,
    required this.playback,
    required this.onBack,
    required this.onStar,
    required this.onExport,
    this.onShare,
    required this.onDelete,
    this.exporter,
    this.settings,
    this.loadDriveData = readDriveData,
    this.mapTiles = true,
  });

  @override
  State<ClipPlayer> createState() => _ClipPlayerState();
}

class _ClipPlayerState extends State<ClipPlayer> with SingleTickerProviderStateMixin {
  late ClipPlayback _p;
  String? _error;

  // the drive data's overlay: on unless toggled off
  DriveReplay? _replay;
  bool _overlay = true;
  late final Ticker _ticker;
  // the player reports its position now and then; between reports it is worked out from the
  // ticker's time ([_tickNow]) since the report came ([_reportAt])
  Duration _reported = Duration.zero;
  Duration _reportAt = Duration.zero;
  Duration _tickNow = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      _tickNow = elapsed;
      _syncReplay();
    });
    _p = widget.playback(widget.clip.video);
    _p.addListener(_changed);
    _p.init().then((_) {
      if (mounted) _p.play();
    }).catchError((Object e) {
      if (mounted) setState(() => _error = 'This clip can\'t be played');
    });
    if (widget.clip.hasDriveData) _loadDriveData();
  }

  Future<void> _loadDriveData() async {
    try {
      final lines = await widget.loadDriveData(widget.clip.driveData);
      if (!mounted || lines.isEmpty) return;
      setState(() => _replay = DriveReplay(lines, widget.clip.start)..seek(_p.position));
      _changed();
    } catch (e) {
      debugPrint('[opview] drive data: $e');
    }
  }

  void _changed() {
    if (!mounted) return;
    if (_p.position != _reported) {
      _reported = _p.position;
      _reportAt = _tickNow;
    }
    final run = _replay != null && _overlay && _p.playing;
    if (run && !_ticker.isActive) {
      _tickNow = Duration.zero;
      _reportAt = Duration.zero;
      _reported = _p.position;
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
    if (!run) _syncReplay();
    setState(() {});
  }

  /// the overlay follows the video: where it is now, between the player's reports too
  void _syncReplay() {
    final r = _replay;
    if (r == null || !_overlay) return;
    var at = _p.position;
    if (_p.playing) at = _reported + (_tickNow - _reportAt);
    if (at > _length) at = _length;
    r.seek(at);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _p.removeListener(_changed);
    _p.dispose();
    super.dispose();
  }

  /// the clip's video where the live view puts the camera, so the overlay lines up the same way
  Widget _clipVideo(FrameTransform frame) => Stack(children: [
        Positioned(
          left: frame.videoLeft,
          top: frame.videoTop,
          width: frame.videoWidth,
          height: frame.videoHeight,
          child: ClipRect(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(width: 1000 * _p.aspectRatio, height: 1000, child: _p.ready ? _p.view() : null),
            ),
          ),
        ),
      ]);

  Widget _video() {
    final r = _replay;
    if (r == null || !_overlay) return _p.ready ? _p.view() : const SizedBox.shrink();
    return ListenableBuilder(
      listenable: r,
      builder: (context, _) => ListenableBuilder(
        listenable: r.state,
        builder: (context, _) => AbsorbPointer(
          child: AugmentedRoadView(
            key: const ValueKey('clipOverlay'),
            uiState: r.state,
            settings: widget.settings,
            mapTiles: widget.mapTiles,
            videoOverride: _clipVideo,
          ),
        ),
      ),
    );
  }

  /// ⤓ Export, Exporting… 36% while this clip exports, ⤓ In Videos ✓ once it's there
  Widget _exportButton(double u, {bool tall = false}) {
    final x = widget.exporter;
    Widget button() {
      final j = x?.job;
      final mine = j != null && j.running && j.clip.id == widget.clip.id;
      final text = j != null && mine
          ? 'Exporting… ${(j.progress * 100).floor()}%'
          : widget.clip.inVideos
              ? (kIsWeb || isNativeIOS) ? '⤓ In Photos ✓' : '⤓ In Videos ✓'
              : '⤓ Export';
      return galleryButton(u, text, widget.onExport,
          key: const ValueKey('clipExport'), fill: widget.clip.inVideos || mine ? null : _shareBlue, tall: tall);
    }

    return x == null ? button() : ListenableBuilder(listenable: x, builder: (context, _) => button());
  }

  bool get _phone => isPhoneScreen(MediaQuery.sizeOf(context));
  double _font(double px) => galleryFont(px, widget.unit, _phone);

  Duration get _length => _p.ready && _p.duration > Duration.zero ? _p.duration : widget.clip.duration;

  /// the video, its own shape (or the overlay's 16:9); a tap plays or pauses
  Widget _videoBox(double u) {
    return AspectRatio(
        // the overlay is laid out for the head unit's camera area
        aspectRatio: _replay != null && _overlay ? 16 / 9 : _p.aspectRatio,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14 * u),
          child: GestureDetector(
            onTap: () => _p.playing ? _p.pause() : _p.play(),
            child: Stack(fit: StackFit.expand, children: [
              Container(color: Colors.black, child: _video()),
              if (_error != null)
                Center(child: Text(_error!, style: TextStyle(color: Colors.white70, fontSize: _font(24))))
              else if (!_p.playing)
                Center(
                  child: Container(
                    key: const ValueKey('clipPlay'),
                    width: 110 * u,
                    height: 110 * u,
                    decoration: const BoxDecoration(color: Color(0x8C000000), shape: BoxShape.circle),
                    child: Icon(Icons.play_arrow, color: Colors.white, size: 64 * u),
                  ),
                ),
            ]),
          ),
        ),
    );
  }

  /// the time, the scrubber with the drive's events, the length
  Widget _scrubberRow(double u) {
    final clip = widget.clip;
    return Row(children: [
      SizedBox(
        width: 100 * u,
        child: Text(formatRecordingTime(_p.position),
            style: TextStyle(color: Colors.white, fontSize: _font(24), fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
      ),
      Expanded(
        child: LayoutBuilder(builder: (context, c) {
          void seek(double x) {
            final f = (x / c.maxWidth).clamp(0.0, 1.0);
            _p.seekTo(_length * f);
          }

          return GestureDetector(
            key: const ValueKey('clipScrubber'),
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => seek(d.localPosition.dx),
            onHorizontalDragUpdate: (d) => seek(d.localPosition.dx),
            child: SizedBox(
              height: _phone ? 44 : 40 * u,
              child: CustomPaint(
                painter: ScrubberPainter(
                  position: _p.position,
                  length: _length,
                  buffered: clip.buffered,
                  events: clip.events,
                  unit: u,
                ),
              ),
            ),
          );
        }),
      ),
      SizedBox(width: 20 * u),
      Text(formatRecordingTime(_length), style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: _font(24))),
    ]);
  }

  /// what the scrubber's colours mean
  Widget _legend(double u) {
    return Wrap(spacing: 26 * u, runSpacing: _phone ? 8 : 0, children: [
      for (final (c, t) in const [
        (scrubDisengaged, 'disengaged'),
        (scrubAlert, 'alert'),
        (scrubEngaged, 'engaged'),
        (Color(0xFF5A5B5E), 'from before Record'),
      ])
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8 * u, height: 18 * u, color: c),
          SizedBox(width: 8 * u),
          Text(t, style: TextStyle(color: const Color(0xFF9A9A9A), fontSize: _font(20))),
        ]),
    ]);
  }

  /// a 44 pt square icon button (a phone's Share and Delete)
  Widget _iconButton(double u, IconData icon, String label, VoidCallback onTap, {required Key key, Color? fill}) {
    return Tooltip(
      message: label,
      child: Material(
        color: fill ?? const Color(0xFF2E3034),  // galleryButton's grey
        borderRadius: BorderRadius.circular(12 * u),
        child: InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(12 * u),
          child: SizedBox.square(dimension: 44, child: Icon(icon, color: Colors.white, size: 22)),
        ),
      ),
    );
  }

  /// a phone's actions: Star and Export sized to their labels (Export's cut short with … if it
  /// must), then Share and Delete as icons, 12 pt apart
  Widget _phoneActions(double u) {
    final clip = widget.clip;
    return Row(children: [
      galleryButton(u, clip.starred ? '★ Starred' : '☆ Star', () => widget.onStar(!clip.starred),
          key: const ValueKey('clipStar'), color: clip.starred ? _starColor : null, tall: true),
      const SizedBox(width: 12),
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: DefaultTextStyle.merge(overflow: TextOverflow.ellipsis, child: _exportButton(u, tall: true)),
        ),
      ),
      if (widget.onShare != null) ...[
        const SizedBox(width: 12),
        _iconButton(u, Icons.ios_share, 'Share', widget.onShare!, key: const ValueKey('clipShare'), fill: _shareBlue),
      ],
      const SizedBox(width: 12),
      _iconButton(u, Icons.delete_outline, 'Delete', widget.onDelete, key: const ValueKey('clipDelete')),
    ]);
  }

  /// a phone held upright, on the 16 pt margin: back above the date, the video at the top with
  /// the scrubber under it, and the clip's actions as big buttons at the bottom, by the thumb
  Widget _upright(double u) {
    final clip = widget.clip;
    return Container(
      key: const ValueKey('clipPlayer'),
      color: const Color(0xFF0E0F10),  // the app's own background (shellBarColor)
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          galleryButton(u, '‹ Gallery', widget.onBack, key: const ValueKey('clipBack'), tall: true),
          const Spacer(),
          if (_replay != null)
            galleryButton(u, _overlay ? 'Overlay' : 'Camera only', () {
              setState(() => _overlay = !_overlay);
              _changed();
            }, key: const ValueKey('clipOverlayToggle'), color: _overlay ? null : const Color(0xFF9A9A9A), tall: true),
        ]),
        const SizedBox(height: 16),
        Text(formatClipDate(clip.start, DateTime.now()),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold, height: 1.0)),
        const SizedBox(height: 6),
        Text('${formatRecordingTime(clip.duration)} · ${formatBytes(clip.bytes)}',
            style: const TextStyle(color: Color(0xFF8C8C8C), fontSize: 15, height: 1.0)),
        const SizedBox(height: 16),
        // the video shrinks to the room left: a whole-screen recording (iPhone) is taller than the phone
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Flexible(child: Align(heightFactor: 1, child: _videoBox(u))),
            const SizedBox(height: 12),
            _scrubberRow(u),
            const SizedBox(height: 12),
            _legend(u),
          ]),
        ),
        const SizedBox(height: 24),
        _phoneActions(u),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.unit;
    final clip = widget.clip;
    if (MediaQuery.sizeOf(context).width < 1000 * u) return _upright(u);
    // a phone held sideways: the 16 pt margin and finger-sized buttons
    final side = isPhoneScreen(MediaQuery.sizeOf(context));
    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      if (_replay != null) ...[
        galleryButton(u, _overlay ? 'Overlay' : 'Camera only', () {
          setState(() => _overlay = !_overlay);
          _changed();
        }, key: const ValueKey('clipOverlayToggle'), color: _overlay ? null : const Color(0xFF9A9A9A), tall: side),
        SizedBox(width: 12 * (side ? 1 : u)),
      ],
      galleryButton(u, clip.starred ? '★ Starred' : '☆ Star', () => widget.onStar(!clip.starred),
          key: const ValueKey('clipStar'), color: clip.starred ? _starColor : null, tall: side),
      SizedBox(width: 12 * (side ? 1 : u)),
      // a phone: Export's label is cut short with … rather than the row shrunk
      side ? Flexible(child: DefaultTextStyle.merge(overflow: TextOverflow.ellipsis, child: _exportButton(u, tall: true))) : _exportButton(u),
      if (widget.onShare != null) ...[
        SizedBox(width: 12 * (side ? 1 : u)),
        side
            ? _iconButton(u, Icons.ios_share, 'Share', widget.onShare!, key: const ValueKey('clipShare'), fill: _shareBlue)
            : galleryButton(u, 'Share…', widget.onShare!, key: const ValueKey('clipShare'), color: Colors.white, fill: _shareBlue),
      ],
      SizedBox(width: 12 * (side ? 1 : u)),
      side
          ? _iconButton(u, Icons.delete_outline, 'Delete', widget.onDelete, key: const ValueKey('clipDelete'))
          : galleryButton(u, 'Delete', widget.onDelete, key: const ValueKey('clipDelete')),
    ]);
    return Container(
      key: const ValueKey('clipPlayer'),
      color: const Color(0xFF0E0F10),  // the app's own background (shellBarColor)
      padding: side ? const EdgeInsets.fromLTRB(16, 8, 16, 8) : EdgeInsets.all(20 * u),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            galleryButton(u, '‹ Gallery', widget.onBack, key: const ValueKey('clipBack'), tall: side),
            SizedBox(width: side ? 12 : 16 * u),
            // a phone: the date over its length and size, so neither has to shrink to fit
            if (side)
              Flexible(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(formatClipDate(clip.start, DateTime.now()),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600, height: 1.0)),
                  const SizedBox(height: 4),
                  Text('${formatRecordingTime(clip.duration)} · ${formatBytes(clip.bytes)}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFF8C8C8C), fontSize: 13, height: 1.0)),
                ]),
              )
            else
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                    Text(formatClipDate(clip.start, DateTime.now()),
                        style: TextStyle(color: Colors.white, fontSize: 30 * u, fontWeight: FontWeight.bold, height: 1.0)),
                    SizedBox(width: 14 * u),
                    Text('${formatRecordingTime(clip.duration)} · ${formatBytes(clip.bytes)}',
                        style: TextStyle(color: const Color(0xFF8C8C8C), fontSize: 22 * u, height: 1.0)),
                  ]),
                ),
              ),
            SizedBox(width: side ? 12 : 16 * u),
            Flexible(
              flex: side ? 3 : 2,  // a phone: more room for the actions, so Export's label is rarely cut short
              child: side ? actions : FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: actions),
            ),
          ]),
          SizedBox(height: side ? 8 : 14 * u),
          Expanded(child: Center(child: _videoBox(u))),
          SizedBox(height: side ? 8 : 14 * u),
          _scrubberRow(u),
          SizedBox(height: side ? 12 : 8 * u),
          _legend(u),
        ],
      ),
    );
  }
}

/// the scrubber: track, the buffered part shaded, played part white, a tick at each event, the thumb
class ScrubberPainter extends CustomPainter {
  final Duration position;
  final Duration length;
  final Duration buffered;
  final List<DriveEvent> events;
  final double unit;

  const ScrubberPainter({required this.position, required this.length, required this.buffered, required this.events, required this.unit});

  /// where [d] falls on a scrubber [width] wide
  static double xFor(Duration d, Duration length, double width) =>
      length <= Duration.zero ? 0 : (d.inMicroseconds / length.inMicroseconds).clamp(0.0, 1.0) * width;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, cy = size.height / 2, h = 12 * unit;
    final r = Radius.circular(h / 2);
    canvas.drawRRect(RRect.fromLTRBR(0, cy - h / 2, w, cy + h / 2, r), Paint()..color = const Color(0xFF2E3034));
    if (buffered > Duration.zero) {
      canvas.drawRRect(RRect.fromLTRBR(0, cy - h / 2, xFor(buffered, length, w), cy + h / 2, r),
          Paint()..color = const Color(0x1FFFFFFF));
    }
    final at = xFor(position, length, w);
    canvas.drawRRect(RRect.fromLTRBR(0, cy - h / 2, at, cy + h / 2, r), Paint()..color = Colors.white);
    for (final e in events) {
      final x = xFor(e.at, length, w);
      canvas.drawRRect(
        RRect.fromLTRBR(x - 3 * unit, cy - 14 * unit, x + 3 * unit, cy + 14 * unit, Radius.circular(3 * unit)),
        Paint()..color = scrubColor(e.kind),
      );
    }
    canvas.drawCircle(Offset(at, cy), 16 * unit, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(ScrubberPainter old) =>
      old.position != position || old.length != length || old.buffered != buffered || old.events != events || old.unit != unit;
}
