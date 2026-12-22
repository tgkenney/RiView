// Export to Videos (design: claude/riview-export-to-videos-design.md): a clip into Android's
// Videos (Movies/RiView), where the Gallery app can share it. A screen recording, or a "Camera +
// drive data" clip's camera alone, is copied in as it is. With the overlay, each output frame (20
// a second) is drawn here: the drive data is played to that moment (DriveReplay) and the overlay
// (AugmentedRoadView with no video behind it) is painted offscreen at the export size; its pixels
// and where the camera image goes go to ClipExporter.kt, which draws the camera frame under them
// into the encoder. One export runs at a time, in the background, and waits while Record records

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:opview/common/transformations.dart' show FrameTransform;
import 'package:opview/selfdrive/ui/navigate/nav_map.dart' show RasterMapScope;
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/services/app_settings.dart';
import 'package:opview/services/recorder/clip_store.dart';
import 'package:opview/services/recorder/drive_data.dart';
import 'package:opview/services/recorder/recorder_platform.dart';

/// frames a second in an export with the overlay (the comma's camera runs at 20)
const exportFps = 20;

/// the export sizes; the first is the default
const exportSizes = [ui.Size(1280, 720), ui.Size(1920, 1080)];

String exportSizeLabel(ui.Size s) => '${s.width.round()}×${s.height.round()}';

String _two(int n) => n.toString().padLeft(2, '0');

/// "RiView 2026-12-06 17-41 overlay.mp4" (a screen recording: no word after the time)
String exportName(Clip clip, ExportKind kind) {
  final t = clip.start;
  final when = '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}-${_two(t.minute)}';
  final what = switch (kind) { ExportKind.overlay => ' overlay', ExportKind.camera => ' camera', ExportKind.recorded => '' };
  return 'RiView $when$what.mp4';
}

String exportKindLabel(ExportKind k) =>
    switch (k) { ExportKind.overlay => 'With the overlay', ExportKind.camera => 'Camera only', ExportKind.recorded => 'As recorded' };

/// one frame of overlay: premultiplied RGBA and where the camera image goes, in its pixels
class OverlayFrame {
  final Uint8List rgba;
  final int width;
  final int height;
  final ui.Rect videoRect;
  const OverlayFrame(this.rgba, this.width, this.height, this.videoRect);
}

/// draws a clip's overlay at a time into it (tests use a stand-in)
abstract class OverlayFrames {
  Future<OverlayFrame> at(Duration t);
  void dispose();
}

typedef OverlayFramesFactory = Future<OverlayFrames?> Function(Clip clip, ui.Size size, AppSettings? settings);

/// the real one: the clip's drive data played into AugmentedRoadView, painted offscreen
Future<OverlayFrames?> offscreenOverlayFrames(Clip clip, ui.Size size, AppSettings? settings) async {
  final lines = await readDriveData(clip.driveData);
  if (lines.isEmpty) return null;
  return OffscreenOverlay(DriveReplay(lines, clip.start), size, settings);
}

class OffscreenOverlay implements OverlayFrames {
  final DriveReplay replay;
  final ui.Size size;
  final AppSettings? settings;

  late final RenderRepaintBoundary _boundary;
  late final RenderView _view;
  late final PipelineOwner _pipeline;
  late final BuildOwner _build;
  late final FocusManager _focus;
  RenderObjectToWidgetElement<RenderBox>? _root;
  FrameTransform? _frame;

  OffscreenOverlay(this.replay, this.size, this.settings) {
    _boundary = RenderRepaintBoundary();
    _view = RenderView(
      view: ui.PlatformDispatcher.instance.implicitView ?? ui.PlatformDispatcher.instance.views.first,
      configuration: ViewConfiguration(
        logicalConstraints: BoxConstraints.tight(size),
        physicalConstraints: BoxConstraints.tight(size),
        devicePixelRatio: 1.0,
      ),
      child: RenderPositionedBox(alignment: Alignment.center, child: _boundary),
    );
    _pipeline = PipelineOwner();
    _pipeline.rootNode = _view;
    _view.prepareInitialFrame();
    _focus = FocusManager();
    _build = BuildOwner(focusManager: _focus);
  }

  Widget _tree() => MediaQuery(
        data: MediaQueryData(size: size, devicePixelRatio: 1.0, textScaler: TextScaler.noScaling),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Localizations(
            locale: const Locale('en', 'US'),
            delegates: const [DefaultMaterialLocalizations.delegate, DefaultWidgetsLocalizations.delegate],
            child: Theme(
              data: ThemeData.dark(),
              child: SizedBox.fromSize(
                size: size,
                // the mini map as raster tiles in Flutter: MapLibre's native view cannot draw offscreen
                child: RasterMapScope(
                  child: AugmentedRoadView(
                    uiState: replay.state,
                    settings: settings,
                    transparent: true,
                    videoOverride: (frame) {
                      _frame = frame;
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  @override
  Future<OverlayFrame> at(Duration t) async {
    replay.seek(t);
    // a new tree each frame: everything is built again from the state at [t]
    _root = RenderObjectToWidgetAdapter<RenderBox>(container: _boundary, child: _tree()).attachToRenderTree(_build, _root);
    _build.buildScope(_root!);
    _build.finalizeTree();
    _pipeline.flushLayout();
    _pipeline.flushCompositingBits();
    _pipeline.flushPaint();
    final image = await _boundary.toImage(pixelRatio: 1.0);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final f = _frame;
      final rect = f == null ? ui.Offset.zero & size : ui.Rect.fromLTWH(f.videoLeft, f.videoTop, f.videoWidth, f.videoHeight);
      return OverlayFrame(bytes!.buffer.asUint8List(), image.width, image.height, rect);
    } finally {
      image.dispose();
    }
  }

  @override
  void dispose() {
    final root = _root;
    if (root != null) {
      // take the tree down, so its listeners and tickers go
      _root = RenderObjectToWidgetAdapter<RenderBox>(container: _boundary, child: const SizedBox.shrink()).attachToRenderTree(_build, root);
      _build.buildScope(_root!);
      _build.finalizeTree();
    }
    _focus.dispose();
  }
}

enum ExportPhase { running, done, failed, cancelled }

class ExportJob {
  final Clip clip;
  final List<ExportKind> kinds;
  final ui.Size size;
  ExportPhase phase = ExportPhase.running;

  /// the one being made now
  ExportKind? current;

  /// how far into [current] (the clip's time)
  Duration done = Duration.zero;

  /// 0..1 over every kind
  double progress = 0;

  /// time left, once it can be told
  Duration? left;

  /// waiting for Record to finish a clip
  bool waiting = false;

  /// what made it into Videos
  final saved = <ExportKind, String>{};
  String? error;
  bool _cancel = false;

  /// the user closed the share sheet without saving (the web), so a note says it wasn't saved
  bool backedOut = false;

  ExportJob(this.clip, this.kinds, this.size);

  bool get running => phase == ExportPhase.running;
}

class ClipExporter extends ChangeNotifier {
  final RecorderPlatform platform;
  final Future<ClipStore?> Function() store;
  final AppSettings? settings;

  /// Record is recording: wait (both need the head unit's video encoder)
  final bool Function() busy;
  final OverlayFramesFactory overlayFrames;
  final DateTime Function() clock;

  /// the clips changed (an export saved into a clip's sidecar)
  final VoidCallback? onClipChanged;

  /// running, or the last one until [dismiss]
  ExportJob? job;

  ClipExporter({
    required this.platform,
    required this.store,
    required this.busy,
    this.settings,
    this.overlayFrames = offscreenOverlayFrames,
    this.onClipChanged,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  bool get running => job?.running ?? false;

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    job?._cancel = true;
    super.dispose();
  }

  /// make [kinds] of [clip] in Videos; false while another export runs
  bool start(Clip clip, List<ExportKind> kinds, {ui.Size size = const ui.Size(1280, 720)}) {
    if (running || kinds.isEmpty) return false;
    final j = ExportJob(clip, [for (final k in ExportKind.values) if (kinds.contains(k)) k], size);
    job = j;
    notifyListeners();
    _run(j);
    return true;
  }

  void cancel() {
    final j = job;
    if (j == null || !j.running) return;
    j._cancel = true;
    notifyListeners();
  }

  /// forget the finished job (its note is closed)
  void dismiss() {
    if (running) return;
    job = null;
    notifyListeners();
  }

  /// weight of each kind in the progress bar: a copy is quick
  double _weight(ExportKind k) => k == ExportKind.overlay ? 10 : 1;

  Future<void> _run(ExportJob j) async {
    final total = j.kinds.fold<double>(0, (s, k) => s + _weight(k));
    var before = 0.0;
    try {
      for (final k in j.kinds) {
        if (j._cancel) break;
        j.current = k;
        j.done = Duration.zero;
        notifyListeners();
        final uri = k == ExportKind.overlay
            ? await _withOverlay(j, (f) {
                j.progress = (before + _weight(k) * f) / total;
                notifyListeners();
              })
            : await platform.saveToVideos(j.clip.video.path, exportName(j.clip, k));
        if (uri == '') j._cancel = j.backedOut = true;  // the user backed out (the web's share sheet)
        if (j._cancel) break;
        if (uri == null) {
          j.error = k == ExportKind.overlay ? 'Could not export with the overlay' : 'Could not save to Videos';
          break;
        }
        j.saved[k] = uri;
        await _remember(j.clip, k, uri);
        before += _weight(k);
        j.progress = before / total;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[opview] export: $e');
      j.error = 'Could not export: $e';
    }
    j.current = null;
    j.waiting = false;
    j.phase = j._cancel
        ? ExportPhase.cancelled
        : j.error != null
            ? ExportPhase.failed
            : ExportPhase.done;
    notifyListeners();
  }

  Future<void> _remember(Clip clip, ExportKind k, String uri) async {
    final s = await store();
    if (s == null) return;
    // the sidecar as it is now (a star may have changed since the export began)
    final now = (await s.list()).where((c) => c.id == clip.id).firstOrNull;
    if (now == null) return;
    await s.setExport(now, k, uri);
    if (!_disposed) onClipChanged?.call();
  }

  /// the overlay export; its uri in Videos, or null
  Future<String?> _withOverlay(ExportJob j, void Function(double) progress) async {
    final frames = await overlayFrames(j.clip, j.size, settings);
    if (frames == null) return null;
    var begun = false;
    try {
      final w = j.size.width.round(), h = j.size.height.round();
      if (!await platform.exportBegin(video: j.clip.video.path, width: w, height: h, fps: exportFps)) return null;
      begun = true;
      final length = j.clip.duration;
      final count = (length.inMilliseconds * exportFps / 1000).floor();
      final started = clock();
      var waited = Duration.zero;
      for (var i = 0; i < count; i++) {
        if (j._cancel) break;
        if (busy()) {
          final from = clock();
          j.waiting = true;
          notifyListeners();
          while (busy() && !j._cancel) {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          j.waiting = false;
          waited += clock().difference(from);
          if (j._cancel) break;
        }
        final t = Duration(microseconds: i * 1000000 ~/ exportFps);
        final f = await frames.at(t);
        if (!await platform.exportFrame(at: t, videoRect: f.videoRect, rgba: f.rgba, rgbaWidth: f.width, rgbaHeight: f.height)) {
          return null;
        }
        j.done = t;
        final spent = clock().difference(started) - waited;
        if (i >= exportFps * 2) {
          final perFrame = spent.inMicroseconds / (i + 1);
          j.left = Duration(microseconds: (perFrame * (count - i - 1)).round());
        }
        progress((i + 1) / count);
      }
      final uri = await platform.exportEnd(name: exportName(j.clip, ExportKind.overlay), cancel: j._cancel);
      begun = false;
      return j._cancel ? null : uri;
    } finally {
      if (begun) await platform.exportEnd(name: '', cancel: true);
      frames.dispose();
    }
  }

  /// [clip]'s exports that are still in Videos (deleted in the Gallery app: forgotten)
  Future<Clip> check(Clip clip) async {
    if (clip.exports.isEmpty) return clip;
    final kinds = clip.exports.keys.toList();
    final there = await platform.videosExist([for (final k in kinds) clip.exports[k]!]);
    var c = clip;
    final s = await store();
    if (s == null) return clip;
    var changed = false;
    for (var i = 0; i < kinds.length; i++) {
      if (!there[i]) {
        c = await s.setExport(c, kinds[i], null);
        changed = true;
      }
    }
    if (changed && !_disposed) onClipChanged?.call();
    return c;
  }
}

/// "1 min 40 s", "35 s"
String formatTimeLeft(Duration d) {
  final s = d.inSeconds;
  if (s < 60) return '${s < 1 ? 1 : s} s';
  final m = s ~/ 60, r = s % 60;
  return r == 0 ? '$m min' : '$m min $r s';
}
