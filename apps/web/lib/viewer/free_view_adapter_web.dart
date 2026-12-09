import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../sharing/share_arrival_web.dart';
import '../sharing/share_clip.dart' show ReplayShareImage;
import '../sharing/share_web.dart' show WebReplayShareImage;

import 'live_source_updates.dart';
import 'replay_camera.dart';
import 'viewer_adapter.dart';

@JS('ranglePrewarm')
external JSFunction? get _prewarm;

void Function()? prewarm(
  Uri source,
  String clipId,
  String revision,
  String codec, {
  required Uri preview,
  required Duration position,
  PreviewSceneMapping? mapping,
  bool metadataOnly = false,
  Map<String, Object>? pausedModel,
}) {
  final request = {
    'codec': codec,
    'previewUrl': Uri.base.resolveUri(preview).toString(),
    'positionMicros': position.inMicroseconds,
    'mapping': mapping?.toJson(),
    if (metadataOnly) 'metadataOnly': true,
    if (pausedModel != null) 'pausedModel': pausedModel,
    'mediaOrigin': const String.fromEnvironment('RANGLE_LIVE_MEDIA_ORIGIN'),
  }.jsify();
  final cancel = _prewarm?.callAsFunction(
    null,
    source.toString().toJS,
    clipId.toJS,
    revision.toJS,
    request,
  );
  if (cancel == null || !cancel.isA<JSFunction>()) return null;
  return () => (cancel as JSFunction).callAsFunction();
}

ViewerAdapter createAdapter(Uri source) => _FreeViewAdapter(source);
ViewerAdapter createLiveAdapter(
  Uri source, {
  required List<String> origins,
  String? sha256,
}) => _FreeViewAdapter(source, live: true, origins: origins, sha256: sha256);

class _FreeViewAdapter extends ViewerAdapter {
  _FreeViewAdapter(
    this.source, {
    this.live = false,
    this.origins = const [],
    this.sha256,
  });

  final Uri source;
  final bool live;
  final List<String> origins;
  final String? sha256;
  late final _updates = LiveSourceUpdates(
    initialSource: source,
    initialSha256: sha256,
    start: (request) => _send('replace', {
      'requestId': request.id,
      'url': request.source.toString(),
      'sha256': request.sha256,
    }),
    cancel: () => _send('cancelReplace'),
  );
  web.HTMLIFrameElement? _frame;
  late final JSFunction _listener = _onMessage.toJS;
  final _initialized = Completer<void>();
  final _released = Completer<void>();
  ViewerValue _value = const ViewerValue(canPlay: false);
  bool _disposed = false;
  bool _failed = false;
  bool _listening = false;
  bool _hasReadyFrame = false;
  bool _hasReplayFocus = false;
  bool? _ballReplayFocused;
  bool? _wideReplay;
  bool _sharedViewDrawn = false;
  bool _usingPausedModel = false;
  PausedReplayProgress? _pausedReplayProgress;
  bool _tracksOrbit = false;
  bool _hasOrbited = false;
  bool _visible = true;
  double _frameRate = 25;
  int _frameCount = 0;
  int _requestedFrame = 0;
  Timer? _timeout;
  Duration get _loadingTimeout => Duration(seconds: live ? 30 : 60);
  bool _deferFirstFrame = false, _prepared = false;
  Map<String, Object>? _replayStartup;
  Map<String, String>? _transportIdentity;
  @override
  void configureTransportIdentity(Map<String, String>? identity) {
    _transportIdentity = identity;
  }

  Uri? _preview;
  PreviewSceneMapping? _mapping;
  ViewerTimeline? _timeline;
  int _presentationId = 0;
  PlaybackState? _restoreTarget;
  Completer<bool>? _restoration;
  Completer<PlaybackState>? _capture;
  Timer? _captureTimeout;
  int _captureId = 0;
  Completer<ReplayShareImage?>? _image;
  Timer? _imageTimeout;
  int _imageId = 0;
  int _imageMilliseconds = 0;

  @override
  bool get supportsReplayImage => !live && _transportIdentity != null;

  @override
  Future<ReplayShareImage?> captureReplayImage(PlaybackState expected) {
    if (!supportsReplayImage ||
        _disposed ||
        _failed ||
        !_hasReadyFrame ||
        !_visible ||
        expected.playing ||
        expected.camera == null ||
        _image != null) {
      return Future.value(null);
    }
    final completion = _image = Completer<ReplayShareImage?>();
    _imageMilliseconds = expected.position.inMilliseconds;
    // Reading and encoding the WebGL frame can take several seconds on
    // slower renderers. The share sheet leaves link actions available.
    _imageTimeout = Timer(const Duration(seconds: 10), _finishImage);
    _send('captureImage', {
      'imageId': ++_imageId,
      'positionMicros': expected.position.inMicroseconds,
      'view': expected.camera!.values,
    });
    return completion.future;
  }

  void _finishImage([ReplayShareImage? image]) {
    _imageTimeout?.cancel();
    _image?.complete(image);
    _image = null;
  }

  Future<void> _readCapturedImage(int request, Object? url) async {
    if (!_visible ||
        url is! String ||
        !url.startsWith('blob:${web.window.location.origin}/')) {
      _finishImage();
      return;
    }
    final id = _transportIdentity?['clipId'];
    final name = id != null && RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id)
        ? id
        : 'replay';
    final filename = 'rangle-$name-${_imageMilliseconds}ms.png';
    ReplayShareImage? captured;
    try {
      final response = await web.window.fetch(url.toJS).toDart;
      if (response.ok) {
        final blob = await response.blob().toDart;
        if (blob.type == 'image/png' &&
            blob.size > 0 &&
            blob.size <= 16 << 20) {
          captured = WebReplayShareImage(blob, filename);
        }
      }
    } catch (_) {
      // The viewer can revoke its URL when the surface closes.
    } finally {
      web.URL.revokeObjectURL(url);
      if (request == _imageId) _finishImage(captured);
    }
  }

  void _finishCapture([PlaybackState? captured]) {
    _captureTimeout?.cancel();
    _capture?.complete(
      captured ??
          PlaybackState(value.position, value.playIntent ?? value.playing),
    );
    _capture = null;
  }

  @override
  Future<PlaybackState> capturePlayback() => _capturePlayback(forShare: false);

  @override
  Future<PlaybackState> captureSharePlayback() =>
      _capturePlayback(forShare: true);

  Future<PlaybackState> _capturePlayback({required bool forShare}) {
    if (_disposed || _failed || !_hasReadyFrame) return super.capturePlayback();
    _finishCapture();
    final completion = _capture = Completer<PlaybackState>();
    _captureTimeout = Timer(const Duration(seconds: 2), _finishCapture);
    _send('capturePlayback', {
      'captureId': ++_captureId,
      if (forShare) 'forShare': true,
    });
    return completion.future;
  }

  @override
  void configureContinuity(Uri preview, PreviewSceneMapping? mapping) {
    if (live) return;
    _deferFirstFrame = true;
    _preview = Uri.base.resolveUri(preview);
    _mapping = mapping;
  }

  @override
  void configureReplayStartup(Duration? position, double? previewFrameRate) {
    final identity = _transportIdentity;
    final clip = identity?['clipId'];
    final revision = identity?['revision'];
    final paused = !live && position != null && clip != null && revision != null
        ? sharedArrivalPausedModel(clip, revision, position)
        : null;
    final pausedIndex =
        !live && position != null && clip != null && revision != null
        ? _publishedPausedReplays(clip, revision)
        : null;
    _replayStartup = !live && position != null && previewFrameRate != null
        ? {
            'positionMicros': position.inMicroseconds,
            'frameRate': previewFrameRate,
            'pausedModel': ?paused,
            'pausedReplays': ?pausedIndex,
          }
        : null;
  }

  Map<String, dynamic>? _publishedPausedReplays(String clip, String revision) {
    final script = web.document.getElementById('rangle-paused:$clip:$revision');
    final json = script?.textContent;
    if (json == null || json.length > 32 * 1024) return null;
    try {
      final replays = jsonDecode(json);
      return replays is Map<String, dynamic> && replays.length <= 64
          ? replays
          : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<bool> restorePlayback(PlaybackState state) {
    if (_disposed || _failed) return Future.value(false);
    _restoration?.complete(false);
    _restoration = Completer<bool>();
    _restoreTarget = state;
    _sharedViewDrawn = false;
    _presentationId++;
    _sendPresentation();
    return _restoration!.future;
  }

  void _sendPresentation() {
    if (!_prepared || _restoreTarget == null || _restoration == null) return;
    _requestedFrame = _timeline!.frameAt(_restoreTarget!.position);
    _timeout?.cancel();
    _timeout = Timer(_loadingTimeout, _fail);
    _send('present', {
      'presentationId': _presentationId,
      'frame': _requestedFrame,
      'playing': _restoreTarget!.playing,
      if (_restoreTarget!.camera case final camera?) 'view': camera.values,
    });
  }

  @override
  ViewerValue get value => _value;

  @override
  Future<void> initialize() async {
    if (!live || _visible) _timeout = Timer(_loadingTimeout, _fail);
    await _initialized.future;
  }

  void _attach(Object element) {
    if (_disposed || _failed) return;
    final frame = element as web.HTMLIFrameElement;
    _frame = frame;
    web.window.addEventListener('message', _listener);
    _listening = true;
    frame
      ..title = '自由視点の3Dシーン。ドラッグまたは矢印キーで回転、スクロールで拡大縮小'
      ..src = Uri.base.resolve('viewer/index.html').toString();
    frame.style
      ..width = '100%'
      ..height = '100%'
      ..border = '0';
    _applyVisibility();
  }

  void _applyVisibility() {
    final frame = _frame;
    if (frame == null) return;
    frame.style
      ..visibility = _visible ? 'visible' : 'hidden'
      ..pointerEvents = _visible ? 'auto' : 'none';
  }

  void _send(String type, [Map<String, Object?> extra = const {}]) {
    _frame?.contentWindow?.postMessage(
      jsonEncode({'channel': 'rangle-scene-v1', 'type': type, ...extra}).toJS,
      web.window.location.origin.toJS,
    );
  }

  void _onMessage(web.Event event) {
    final message = event as web.MessageEvent;
    if (message.origin != web.window.location.origin ||
        !identical(message.source, _frame?.contentWindow)) {
      return;
    }
    try {
      final data = jsonDecode((message.data as JSString).toDart);
      if (data is! Map<String, dynamic> ||
          data['channel'] != 'rangle-scene-v1') {
        return;
      }
      if (data['type'] == 'disposed') {
        if (!_released.isCompleted) _released.complete();
        return;
      }
      if (_disposed || _failed) return;
      switch (data['type']) {
        case 'replayFocusAvailable':
          _hasReplayFocus = !live;
        case 'replayFocusState':
          final available = data['available'];
          final focused = data['focused'];
          if (live ||
              available is! bool ||
              focused is! bool ||
              (focused && !available)) {
            return;
          }
          _hasReplayFocus = available;
          _ballReplayFocused = focused;
          notifyListeners();
        case 'replayFramingState':
          final wide = data['wide'];
          if (live || (wide != null && wide is! bool) || wide == _wideReplay) {
            return;
          }
          _wideReplay = wide as bool?;
          notifyListeners();
        case 'orbitTrackingAvailable':
          _tracksOrbit = !live;
        case 'cameraOrbited':
          if (_tracksOrbit && _visible && _hasReadyFrame && !_hasOrbited) {
            _hasOrbited = true;
            final progress = _pausedReplayProgress;
            if (_usingPausedModel && progress != null) {
              _pausedReplayProgress = (
                orbited: true,
                motionRequested: progress.motionRequested,
                motionDrawn: progress.motionDrawn,
              );
            }
            notifyListeners();
          }
        case 'captured':
          if (data['captureId'] != _captureId || _capture == null) return;
          final seconds = (data['positionSeconds'] as num).toDouble();
          if (!seconds.isFinite || seconds < 0) return;
          _finishCapture(
            PlaybackState(
              Duration(microseconds: (seconds * 1000000).round()),
              data['playing'] as bool,
              camera: ReplayCamera.fromValues(data['view']),
            ),
          );
        case 'capturedImage':
          if (_image != null && data['imageId'] == _imageId) {
            unawaited(_readCapturedImage(_imageId, data['url']));
          }
        case 'boot':
          _send('load', {
            'url': source.toString(),
            if (_transportIdentity != null)
              'transportIdentity': _transportIdentity,
            if (_deferFirstFrame) ...{
              'deferFirstFrame': true,
              'previewUrl': _preview.toString(),
              if (_mapping != null) 'mapping': _mapping!.toJson(),
              if (_replayStartup != null) 'replayStartup': _replayStartup,
            },
            if (live) ...{'live': true, 'origins': origins, 'sha256': sha256},
          });
          if (!_visible) _send('pause');
        case 'prepared':
          final count = data['frameCount'] as int;
          final rate = (data['frameRate'] as num).toDouble();
          if (count <= 0 || !rate.isFinite || rate <= 0) return _fail();
          final mapping = data['mapping'] as Map<String, dynamic>?;
          PreviewSceneMapping? verified;
          if (mapping != null) {
            final preview = (mapping['previewStartSeconds'] as num).toDouble();
            final scene = (mapping['sceneStartSeconds'] as num).toDouble();
            if (!preview.isFinite ||
                !scene.isFinite ||
                preview < 0 ||
                scene < 0) {
              return _fail();
            }
            verified = PreviewSceneMapping(
              previewStart: Duration(microseconds: (preview * 1000000).round()),
              sceneStart: Duration(microseconds: (scene * 1000000).round()),
            );
          }
          _frameCount = count;
          _frameRate = rate;
          _timeline = ViewerTimeline(
            frameCount: count,
            frameRate: rate,
            mapping: verified,
          );
          _prepared = true;
          _value = ViewerValue(
            status: _value.status,
            position: _value.position,
            duration: _timeline!.atFrame(count - 1),
            canPlay: count > 1,
            playing: _value.playing,
            prepared: true,
            timeline: _timeline,
          );
          notifyListeners();
          _sendPresentation();
        case 'loading':
          final progress = _pausedReplayProgress;
          if (_usingPausedModel &&
              _visible &&
              data['resumeMotion'] == true &&
              progress != null) {
            _pausedReplayProgress = (
              orbited: progress.orbited,
              motionRequested: true,
              motionDrawn: progress.motionDrawn,
            );
          }
          _timeout?.cancel();
          if (!live || _visible) {
            _timeout = Timer(_loadingTimeout, _fail);
          }
          _value = ViewerValue(
            status: _hasReadyFrame ? ViewerStatus.ready : ViewerStatus.loading,
            position: _value.position,
            duration: _value.duration,
            playing: _value.playing,
            canPlay: _value.canPlay,
            source: _value.source,
            playIntent: _value.playIntent,
            prepared: _prepared,
            timeline: _timeline,
            buffering: true,
          );
          notifyListeners();
        case 'ready':
        case 'modelReady':
          final replacing = data['type'] == 'modelReady';
          final presentation = data['presentationId'];
          if (presentation != null && presentation != _presentationId) return;
          if (_deferFirstFrame && !_hasReadyFrame && presentation == null) {
            return;
          }
          final request = data['requestId'];
          if (replacing && !_updates.matches(request, data['url'])) {
            return;
          }
          final replacedSource = replacing ? _updates.active!.source : null;
          _frameRate = (data['frameRate'] as num).toDouble();
          final count = data['frameCount'] as int;
          final index = data['frame'] as int;
          if (!_frameRate.isFinite ||
              _frameRate <= 0 ||
              count <= 0 ||
              index < 0 ||
              index >= count) {
            return _fail();
          }
          _frameCount = count;
          if (!replacing && index != _requestedFrame) return;
          if (replacing) {
            _requestedFrame = index;
          }
          _timeout?.cancel();
          _hasReadyFrame = true;
          if (presentation != null && _restoreTarget?.camera != null) {
            _sharedViewDrawn = data['sharedViewDrawn'] == true;
          }
          _usingPausedModel = data['pausedShare'] == true;
          if (_usingPausedModel && presentation != null) {
            _pausedReplayProgress ??= (
              orbited: false,
              motionRequested: false,
              motionDrawn: false,
            );
          }
          final progress = _pausedReplayProgress;
          if (_visible &&
              data['motionDrawn'] == true &&
              progress?.motionRequested == true) {
            _pausedReplayProgress = (
              orbited: progress!.orbited,
              motionRequested: true,
              motionDrawn: true,
            );
          }
          _value = ViewerValue(
            status: ViewerStatus.ready,
            position: Duration(
              microseconds: (index * 1000000 / _frameRate).round(),
            ),
            duration: Duration(
              microseconds: ((count - 1) * 1000000 / _frameRate).round(),
            ),
            canPlay: data['canPlay'] == true,
            playIntent: data['playing'] as bool? ?? _value.playIntent,
            prepared: _prepared,
            timeline: _timeline,
            source: replacing ? replacedSource : _value.source ?? source,
            playing: data['playing'] is bool
                ? data['playing'] as bool
                : _value.playing,
          );
          if (!_initialized.isCompleted) _initialized.complete();
          notifyListeners();
          if (presentation != null) {
            _restoration?.complete(true);
            _restoration = null;
            _restoreTarget = null;
          }
          if (replacing) {
            _updates.finish(request, data['url'], true);
          } else if (live) {
            _updates.initialized();
          }
        case 'replaceError':
          _updates.finish(data['requestId'], data['url'], false);
        case 'playback':
          final seconds = data['positionSeconds'];
          final playing = data['playing'];
          if (!_hasReadyFrame ||
              seconds is! num ||
              !seconds.isFinite ||
              seconds < 0 ||
              playing is! bool) {
            return;
          }
          final position = Duration(
            microseconds: (seconds * 1000000).round().clamp(
              0,
              _value.duration.inMicroseconds,
            ),
          );
          _requestedFrame = (position.inMicroseconds * _frameRate / 1000000)
              .round()
              .clamp(0, _frameCount - 1);
          final next = ViewerValue(
            status: _value.status,
            position: position,
            duration: _value.duration,
            playing: playing,
            playIntent: data['playIntent'] as bool? ?? playing,
            canPlay: _value.canPlay,
            source: _value.source,
            buffering: _value.buffering,
            prepared: _prepared,
            timeline: _timeline,
          );
          if (next != _value) {
            _value = next;
            notifyListeners();
          }
        case 'error':
          _fail();
      }
    } on Object {
      // Ignore messages outside this small, same-origin protocol.
    }
  }

  void _fail() {
    if (_disposed || _failed) return;
    _failed = true;
    _finishCapture();
    _finishImage();
    _restoration?.complete(false);
    _restoration = null;
    _timeout?.cancel();
    _updates.close();
    _value = const ViewerValue(status: ViewerStatus.error, canPlay: false);
    if (!_initialized.isCompleted) _initialized.complete();
    notifyListeners();
    unawaited(_release());
  }

  @override
  Future<void> seek(Duration position) async {
    if (!_disposed && _value.status == ViewerStatus.ready) {
      final frame = (position.inMicroseconds * _frameRate / 1000000)
          .round()
          .clamp(0, _frameCount - 1);
      if (frame == _requestedFrame) return;
      _requestedFrame = frame;
      _value = ViewerValue(
        status: ViewerStatus.ready,
        position: Duration(
          microseconds: (frame * 1000000 / _frameRate).round(),
        ),
        duration: _value.duration,
        playing: _value.playing,
        canPlay: _value.canPlay,
        source: _value.source,
        playIntent: _value.playIntent,
        buffering: true,
        prepared: _prepared,
        timeline: _timeline,
      );
      notifyListeners();
      _timeout?.cancel();
      _timeout = Timer(_loadingTimeout, _fail);
      _send('seek', {'frame': frame});
    }
  }

  @override
  Future<void> pause() async {
    _visible = false;
    _finishImage();
    if (live) _updates.visible(false);
    if (live && !_hasReadyFrame) _timeout?.cancel();
    _applyVisibility();
    _send('pause');
  }

  @override
  Future<void> resume() async {
    if (_disposed || _failed) return;
    _visible = true;
    if (live) _updates.visible(true);
    if (live && !_hasReadyFrame) {
      _timeout = Timer(_loadingTimeout, _fail);
    }
    _applyVisibility();
    _send('resume');
  }

  @override
  Future<void> toggleMute() async {}
  @override
  bool get supportsKeyboardOrbit => true;

  @override
  void orbitWithKeyboard(ViewerOrbitDirection direction) {
    if (_visible && !_disposed && !_failed && _hasReadyFrame) {
      _send('orbit', {'direction': direction.name});
    }
  }

  @override
  void orbitFromDrag(Offset delta) {
    if (_visible && !_disposed && !_failed && _hasReadyFrame) {
      _send('orbitDrag', {'dx': delta.dx, 'dy': delta.dy});
    }
  }

  @override
  bool get supportsReplayFocus => _hasReplayFocus;

  @override
  bool? get ballReplayFocused => _ballReplayFocused;

  @override
  bool? get wideReplay => _wideReplay;

  @override
  bool get sharedViewDrawn => _sharedViewDrawn;
  @override
  PausedReplayProgress? get pausedReplayProgress => _pausedReplayProgress;

  @override
  bool get tracksOrbit => _tracksOrbit;

  @override
  bool get hasOrbited => _hasOrbited;

  @override
  void setReplayFocus(bool focused) {
    if (_visible &&
        !_disposed &&
        !_failed &&
        _hasReadyFrame &&
        _hasReplayFocus) {
      _send('replayFocus', {'focused': focused});
    }
  }

  @override
  void setWideReplay(bool wide) {
    if (!_disposed &&
        !_failed &&
        _visible &&
        _hasReadyFrame &&
        _wideReplay != null) {
      _send('replayFraming', {'wide': wide});
    }
  }

  @override
  Future<void> togglePlayback() async {
    if (!_disposed &&
        !_failed &&
        _value.status == ViewerStatus.ready &&
        _value.canPlay) {
      _send('togglePlayback');
    }
  }

  @override
  Future<bool> updateSource(Uri next, {String? sha256}) =>
      !live || _disposed || _failed
      ? Future.value(false)
      : _updates.update(next, sha256);

  late final Widget _view = HtmlElementView.fromTagName(
    key: ObjectKey(this),
    tagName: 'iframe',
    onElementCreated: _attach,
  );
  @override
  Widget buildView() => _view;

  Future<void>? _releaseFuture;
  Future<void> _release() => _releaseFuture ??= _releaseFrame();
  Future<void> _releaseFrame() async {
    _send('dispose');
    try {
      if (_frame != null) {
        await _released.future.timeout(const Duration(seconds: 2));
      }
    } on TimeoutException {
      // Removing the browsing context also stops workers and rendering.
    } finally {
      if (_listening) web.window.removeEventListener('message', _listener);
      _listening = false;
      _frame?.src = 'about:blank';
      _frame?.remove();
      _frame = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _finishCapture();
    _finishImage();
    _restoration?.complete(false);
    _restoration = null;
    _timeout?.cancel();
    _updates.close();
    if (!_initialized.isCompleted) _initialized.complete();
    unawaited(_release());
    super.dispose();
  }
}
