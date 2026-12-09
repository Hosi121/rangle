import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import '../community/account_controller.dart';
import '../community/account_dialog.dart';
import '../community/cheer_controller.dart';
import '../community/clip_actions.dart';
import '../community/comments_sheet.dart';
import '../community/community_api.dart';
import '../feedback/haptics.dart' as haptics;
import '../models/clip.dart';
import '../sharing/share_arrival_stub.dart'
    if (dart.library.js_interop) '../sharing/share_arrival_web.dart';
import '../sharing/share_clip.dart';
import '../sharing/shared_moment_measurement.dart';
import '../viewer/free_view_adapter.dart';
import '../viewer/playback_controller.dart';
import '../viewer/viewer_adapter.dart';
import '../viewer/viewer_selection.dart';
import 'cheer_seek_bar.dart';
import 'event_link_stub.dart'
    if (dart.library.js_interop) 'event_link_web.dart';
import 'feed_sheet.dart';
import 'sports_context_details.dart';
import 'preview_viewer.dart';

class ClipCard extends StatefulWidget {
  const ClipCard({
    required this.clip,
    required this.active,
    required this.viewerFactory,
    required this.sceneFactory,
    required this.onFreeViewChanged,
    this.onNext,
    this.account,
    this.onTag,
    this.onQuery,
    this.onViewPublisher,
    this.shareAction = shareClip,
    this.initialFreeView = false,
    this.initialPosition,
    this.initialReplayView,
    this.initialDiscovery,
    this.initialEventReplay = false,
    this.initialSharedPoster,
    this.sharedMoment,
    this.openEventPage = openEventLink,
    this.openEventList = openEventHighlights,
    super.key,
  });
  final Clip clip;
  final bool active, initialFreeView;
  final Duration? initialPosition;
  final SharedReplayView? initialReplayView;
  final String? initialDiscovery;
  final bool initialEventReplay;
  final ImageProvider? initialSharedPoster;
  final SharedMomentMeasurement? sharedMoment;
  final bool Function(Uri) openEventPage;
  final ValueChanged<Uri> openEventList;
  final ViewerFactory viewerFactory, sceneFactory;
  final ValueChanged<bool> onFreeViewChanged;
  final VoidCallback? onNext;
  final AccountController? account;
  final ValueChanged<String>? onTag;
  final ValueChanged<String>? onQuery;
  final ValueChanged<String>? onViewPublisher;
  final ClipShareAction shareAction;
  @override
  State<ClipCard> createState() => _ClipCardState();
}

class _ClipCardState extends State<ClipCard> {
  final _video = PlaybackController(), _scene = PlaybackController();
  final _openFreeViewFocus = FocusNode();
  final _openSharedViewFocus = FocusNode();
  final _openFeaturedReplayFocus = FocusNode();
  final _cancelFreeViewFocus = FocusNode();
  final _returnToVideoFocus = FocusNode();
  late final _videoPresentation = ViewerSelection(
    _video,
    (v) => (v.presentation, _sharedPosition(v)),
  );
  late final _scenePresentation = ViewerSelection(
    _scene,
    (v) => (
      v.presentation,
      _scene.supportsReplayFocus,
      _scene.ballReplayFocused,
      _scene.wideReplay,
    ),
  );
  late CheerController _cheers;
  late final AppLifecycleListener _entryLifecycle;
  Stopwatch? _entryWatch;
  bool _entryUsesSharedAngle = false;
  bool _freeView = false,
      _sceneRequested = false,
      _sceneReady = false,
      _sceneError = false;
  bool _entering = false, _alignmentRequested = false, _wasPlaying = false;
  bool? _playingOnHoldDown;
  bool _showEntireFrame = false;
  bool _hasEntered = false;
  bool _orbitHintDismissed = false;
  bool _returnToSharedControl = false;
  bool _returnToFeaturedControl = false;
  bool _usedOpeningCamera = false;
  bool _replayFocused = false;
  bool _videoRequested = true;
  Duration _entryPosition = Duration.zero, _sceneTarget = Duration.zero;
  SharedReplayView? _entryView;
  bool _captureReady = false, _pendingVideo = false;
  PlaybackState? _videoPlayback;
  bool _videoNeedsRetry = false;
  int _videoAttempt = 0;
  ViewerTimeline? _sceneTimeline;
  int _generation = 0;
  int _cheerPulse = 0;
  String? _userId;
  VoidCallback? _cancelPrewarm;
  Duration? _prewarmPosition;
  Timer? _holdManifestTimer;
  VoidCallback? _cancelHoldManifest;
  Duration? _previousPlayingPosition;
  bool _watchedPreview = false;
  int? _heldPointer, _heldOrbitFrame;
  Offset _pendingHeldOrbit = Offset.zero;
  Clip get clip => widget.clip;
  (String, String)? get _exhibitReplay {
    if (!const bool.fromEnvironment('RANGLE_EXHIBIT_PASS_PLAYER') ||
        !widget.active) {
      return null;
    }
    return switch (clip.id) {
      'pass-detail' => ('パスを49視点で見る', 'pass-replay'),
      'paintunicorn-brush' => ('筆先を3台のカメラで見る', 'brush-replay'),
      'guangzhou-shot' || 'aligned-orbit' => ('シュートの視点を選ぶ', 'shot-replay'),
      _ => null,
    };
  }

  PlaybackController get _current => _freeView ? _scene : _video;
  SharedMomentMeasurement? get _measurement =>
      widget.active &&
          !widget.initialFreeView &&
          clip.previewUrl != null &&
          widget.sharedMoment?.clipId == clip.id
      ? widget.sharedMoment
      : null;

  @override
  void initState() {
    super.initState();
    _entryLifecycle = AppLifecycleListener(
      onHide: _hideReplayEntry,
      onDetach: _hideReplayEntry,
    );
    _freeView =
        widget.initialFreeView && widget.active && clip.freeViewUrl != null;
    _sceneRequested = _freeView;
    _videoRequested = !_freeView;
    _videoPlayback = _initialVideoPlayback;
    _scene.addListener(_onSceneChanged);
    if (widget.sharedMoment != null) {
      _video.addListener(_observeSharedMomentPlayback);
      WidgetsBinding.instance.addPostFrameCallback(_recordLanding);
    }
    _createCheers();
    widget.account?.addListener(_accountChanged);
    _userId = widget.account?.user?.id;
  }

  void _recordLanding(Duration _) {
    if (mounted) {
      _measurement?.recordOpened(hasSharedView: _initialViewForClip != null);
    }
  }

  void _hideReplayEntry() {
    _entryWatch = null;
    _stopHoldManifest();
  }

  void _createCheers() {
    _cheers = CheerController(
      widget.account?.api,
      clip.id,
      onError: (e) {
        if (!mounted) return;
        if (e is CommunityFailure && e.code == 'not_authenticated') {
          widget.account?.expired();
          return;
        }
        if (mounted) _message('声援は送信待ちです。概要から再送できます。');
      },
    );
    if (widget.active) unawaited(_cheers.load());
  }

  void _accountChanged() {
    final id = widget.account?.user?.id;
    if (id == _userId) return;
    _userId = id;
    _cheers.dispose();
    setState(_createCheers);
  }

  @override
  void didUpdateWidget(ClipCard old) {
    super.didUpdateWidget(old);
    if (old.sharedMoment != widget.sharedMoment ||
        old.active != widget.active) {
      _entryWatch = null;
      _previousPlayingPosition = null;
      _watchedPreview = false;
      if (widget.sharedMoment != null && old.sharedMoment == null) {
        _video.addListener(_observeSharedMomentPlayback);
      } else if (widget.sharedMoment == null && old.sharedMoment != null) {
        _video.removeListener(_observeSharedMomentPlayback);
      }
      if (_measurement != null) {
        WidgetsBinding.instance.addPostFrameCallback(_recordLanding);
      }
    }
    if (!widget.active && old.active) unawaited(_cheers.flush());
    if (!widget.active ||
        old.clip.id != clip.id ||
        old.clip.freeViewUrl != clip.freeViewUrl ||
        old.clip.previewUrl != clip.previewUrl ||
        old.clip.revision != clip.revision ||
        old.clip.sharedViewRevision != clip.sharedViewRevision) {
      _stopScenePrewarm();
      final wasLocked = _freeView || _entering;
      _resetEntry();
      _freeView = false;
      _videoRequested = true;
      _sceneRequested = false;
      _sceneReady = false;
      _sceneError = false;
      _hasEntered = false;
      _watchedPreview = false;
      _previousPlayingPosition = null;
      _orbitHintDismissed = false;
      _returnToSharedControl = false;
      _returnToFeaturedControl = false;
      _replayFocused = false;
      _sceneTimeline = null;
      _videoPlayback = _initialVideoPlayback;
      _pendingVideo = false;
      _videoNeedsRetry = false;
      if (widget.active && wasLocked) {
        final generation = _generation;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.active && generation == _generation) {
            widget.onFreeViewChanged(false);
          }
        });
      }
    }
    if (old.clip.id != clip.id) {
      _cheers.dispose();
      _createCheers();
    }
    if (widget.active && !old.active) unawaited(_cheers.load());
    if (old.account != widget.account) {
      old.account?.removeListener(_accountChanged);
      widget.account?.addListener(_accountChanged);
      _cheers.dispose();
      _createCheers();
    }
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 170),
        ),
      );
    }
  }

  void _resetEntry() {
    _generation++;
    _entryWatch = null;
    _entering = false;
    _alignmentRequested = false;
    _captureReady = false;
    _entryView = null;
    _usedOpeningCamera = false;
    _clearHeldDrag();
  }

  void _finishReplayEntry(
    ReplayEntryOutcome outcome, {
    bool replayAligned = true,
    bool sharedViewDrawn = false,
  }) {
    final watch = _entryWatch;
    _entryWatch = null;
    if (watch != null) {
      watch.stop();
      final measurement = _measurement;
      if (replayAligned) measurement?.recordReplayEntry(outcome, watch.elapsed);
      if (_entryUsesSharedAngle) {
        measurement?.recordReplayEntry(
          outcome == ReplayEntryOutcome.ready && !sharedViewDrawn
              ? ReplayEntryOutcome.failed
              : outcome,
          watch.elapsed,
          sharedView: true,
        );
      }
    }
  }

  void _clearHeldDrag() {
    _stopHoldManifest();
    _heldPointer = null;
    _pendingHeldOrbit = Offset.zero;
    if (_heldOrbitFrame case final frame?) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(frame);
      _heldOrbitFrame = null;
    }
  }

  void _moveHeldPointer(PointerMoveEvent event) {
    if (event.pointer != _heldPointer) return;
    _pendingHeldOrbit += event.localDelta;
    if (!_freeView || _heldOrbitFrame != null) return;
    _heldOrbitFrame = WidgetsBinding.instance.scheduleFrameCallback((_) {
      _heldOrbitFrame = null;
      _applyHeldOrbit();
    });
  }

  void _finishHeldPointer(PointerEvent event, {bool cancelled = false}) {
    if (event.pointer != _heldPointer) return;
    if (cancelled) _pendingHeldOrbit = Offset.zero;
    setState(() => _heldPointer = null);
    if (_returnToFeaturedControl) {
      if (_entering) {
        _cancelEntry();
      } else if (_freeView) {
        unawaited(_back(resumeAfterHold: _wasPlaying));
      }
    }
  }

  void _applyHeldOrbit() {
    final delta = _pendingHeldOrbit;
    _pendingHeldOrbit = Offset.zero;
    if (delta != Offset.zero && widget.active && _freeView) {
      _scene.orbitFromDrag(delta);
    }
  }

  FocusNode get _modeControlFocus => _entering
      ? _cancelFreeViewFocus
      : _freeView
      ? _returnToVideoFocus
      : _returnToSharedControl && _sharedPosition(_video.value) != null
      ? _openSharedViewFocus
      : _returnToFeaturedControl &&
            !_sceneError &&
            _featuredReplay(_video.value) != null &&
            _sharedPosition(_video.value) == null
      ? _openFeaturedReplayFocus
      : _openFreeViewFocus;

  void _transferModeControlFocus() {
    if (!_openFreeViewFocus.hasPrimaryFocus &&
        !_openSharedViewFocus.hasPrimaryFocus &&
        !_openFeaturedReplayFocus.hasPrimaryFocus &&
        !_cancelFreeViewFocus.hasPrimaryFocus &&
        !_returnToVideoFocus.hasPrimaryFocus) {
      return;
    }
    final next = _modeControlFocus;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          widget.active &&
          generation == _generation &&
          next == _modeControlFocus) {
        next.requestFocus();
      }
    });
  }

  Future<void> _beginEntry({
    int? heldPointer,
    bool? playingOnHoldDown,
    bool fromSharedLink = false,
    bool fromFeaturedReplay = false,
  }) async {
    final exhibit = _exhibitReplay;
    if (exhibit != null && clip.freeViewUrl == null) {
      var target = Uri.base.resolve('/demo/${exhibit.$2}/index.html');
      if (exhibit.$2 == 'shot-replay') {
        final seconds = _video.value.position.inMilliseconds / 1000;
        final orbit = clip.id == 'aligned-orbit';
        target = target.replace(
          queryParameters: {
            'time': orbit
                ? '205'
                : (seconds * 25).round().clamp(178, 213).toString(),
            if (orbit) 'angle': (seconds * 12).floor().clamp(0, 40).toString(),
          },
        );
      }
      widget.openEventList(target);
      return;
    }
    final video = _video.value;
    final sharedPosition = fromSharedLink ? _sharedPosition(video) : null;
    final featured = fromFeaturedReplay ? _featuredReplay(video) : null;
    final selectedPosition = sharedPosition ?? featured?.position;
    final enterBeforeVideo =
        sharedPosition != null &&
        video.status != ViewerStatus.ready &&
        _sharedPoster(sharedPosition) != null;
    if (!widget.active ||
        _freeView ||
        _entering ||
        clip.freeViewUrl == null ||
        (fromSharedLink && sharedPosition == null) ||
        (fromFeaturedReplay && featured == null) ||
        (clip.previewUrl != null &&
            video.status != ViewerStatus.ready &&
            !enterBeforeVideo)) {
      return;
    }
    _generation++;
    final generation = _generation;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final measurement = _measurement;
    _entryUsesSharedAngle = fromSharedLink && _initialViewForClip != null;
    if ((measurement?.canRecordReplayEntry == true ||
            (_entryUsesSharedAngle &&
                measurement?.canRecordSharedViewEntry == true)) &&
        lifecycle != AppLifecycleState.hidden &&
        lifecycle != AppLifecycleState.paused &&
        lifecycle != AppLifecycleState.detached) {
      _entryWatch = Stopwatch()..start();
    }
    _entryPosition = selectedPosition ?? video.position;
    final holdPlayback = fromFeaturedReplay ? playingOnHoldDown : null;
    _wasPlaying = holdPlayback ?? (!enterBeforeVideo && video.playing);
    if (sharedPosition != null) {
      if (_prewarmPosition != null && _prewarmPosition != sharedPosition) {
        _stopScenePrewarm();
      }
      _warmScene(sharedPosition: sharedPosition);
    }
    setState(() {
      _heldPointer = heldPointer;
      _returnToSharedControl = fromSharedLink;
      _returnToFeaturedControl = fromFeaturedReplay;
      _entering = true;
      _sceneError = false;
      _sceneReady = false;
      _sceneRequested = true;
      _alignmentRequested = false;
    });
    _transferModeControlFocus();
    widget.onFreeViewChanged(true);
    haptics.pulse(18);
    final captured = enterBeforeVideo
        ? PlaybackState(sharedPosition, false)
        : await _video.capture();
    if (!mounted || generation != _generation || !_entering) return;
    _entryPosition = selectedPosition ?? captured.position;
    _entryView = fromSharedLink
        ? _initialViewForClip
        : fromFeaturedReplay
        ? null
        : _sharedViewAt(captured.position);
    if (_entryView != null) {
      _measurement?.record(SharedMomentStage.sharedViewRequested);
    }
    _wasPlaying = holdPlayback ?? captured.playing;
    if (!enterBeforeVideo) {
      await _video.pausePlayback();
      if (!mounted || generation != _generation || !_entering) return;
      if (selectedPosition != null && selectedPosition != captured.position) {
        await _video.seek(selectedPosition);
        if (!mounted || generation != _generation || !_entering) return;
      }
    }
    _captureReady = true;
    if (_scene.value.status == ViewerStatus.ready || _sceneTimeline != null) {
      unawaited(_alignScene());
    }
  }

  void _cancelEntry() {
    if (!_entering) return;
    _finishReplayEntry(ReplayEntryOutcome.cancelled);
    _stopScenePrewarm();
    final resume = _wasPlaying;
    setState(() {
      _resetEntry();
      _sceneRequested = false;
      _sceneReady = false;
      _sceneTimeline = null;
      _replayFocused = false;
    });
    _transferModeControlFocus();
    widget.onFreeViewChanged(false);
    if (resume && widget.active) unawaited(_video.play());
  }

  Future<void> _alignScene() async {
    if (!_entering ||
        !_captureReady ||
        _alignmentRequested ||
        (_scene.value.status != ViewerStatus.ready && _sceneTimeline == null)) {
      return;
    }
    final generation = _generation;
    _alignmentRequested = true;
    final timeline = _sceneTimeline;
    final mapped = timeline?.mapping?.toScene(_entryPosition);
    final exactFrame =
        timeline != null &&
        mapped != null &&
        !mapped.isNegative &&
        (timeline.sample(mapped) - mapped).abs() <=
            const Duration(microseconds: 500);
    if (_returnToFeaturedControl && !exactFrame) {
      _onSceneStatus(ViewerStatus.error);
      return;
    }
    _sceneTarget = timeline != null
        ? timeline.sample(mapped ?? Duration.zero)
        : Duration(
            microseconds: math.min(
              _entryPosition.inMicroseconds,
              _scene.value.duration.inMicroseconds,
            ),
          );
    final feature = clip.featuredReplay;
    final useOpeningCamera =
        exactFrame &&
        feature?.position == _entryPosition &&
        (_returnToFeaturedControl ||
            (_returnToSharedControl && widget.initialEventReplay));
    final openingCamera = useOpeningCamera && _entryView == null
        ? feature?.camera
        : null;
    _usedOpeningCamera = openingCamera != null;
    final camera = _entryView?.camera ?? openingCamera;
    final restored = await _scene.restore(
      PlaybackState(_sceneTarget, false, camera: camera),
    );
    if (mounted && generation == _generation) {
      if (!restored) return;
      _sceneTarget = _scene.value.position;
      if (timeline == null) {
        _checkAlignment();
      } else {
        _sceneReady = true;
        _openSceneIfReady();
      }
    }
  }

  void _onSceneReady() {
    if (!mounted || !widget.active || !_sceneRequested) return;
    if (_entering) {
      unawaited(_alignScene());
    } else if (_freeView) {
      setState(() => _sceneReady = true);
    }
  }

  void _checkAlignment() {
    // Timelined viewers acknowledge restoration only after the target is drawn.
    if (_sceneTimeline != null) return;
    if (!_entering || !_alignmentRequested || _sceneReady) return;
    final value = _scene.value;
    if (value.status == ViewerStatus.ready &&
        !value.buffering &&
        (value.position - _sceneTarget).abs() <=
            const Duration(milliseconds: 80)) {
      _sceneReady = true;
      _openSceneIfReady();
    }
  }

  void _onSceneChanged() {
    _checkAlignment();
    _observeOrbit();
    _observePausedReplay();
  }

  void _observePausedReplay() {
    if (!widget.active ||
        !_freeView ||
        _sceneTimeline?.mapping == null ||
        (_entryUsesSharedAngle && !_scene.sharedViewDrawn)) {
      return;
    }
    final progress = _scene.pausedReplayProgress;
    if (progress != null) {
      _measurement?.recordPausedReplay(
        sharedAngle: _entryUsesSharedAngle,
        orbited: progress.orbited,
        motionRequested: progress.motionRequested,
        motionDrawn: progress.motionDrawn,
      );
    }
  }

  void _observeOrbit() {
    if (!widget.active || !_freeView || !_scene.hasOrbited) return;
    if (!_orbitHintDismissed) setState(() => _orbitHintDismissed = true);
    _measurement?.record(SharedMomentStage.freeViewOrbited);
  }

  void _openSceneIfReady() {
    if (!mounted || !_entering || !_sceneReady) return;
    _stopScenePrewarm();
    setState(() {
      _entering = false;
      _freeView = true;
      _hasEntered = true;
    });
    _applyHeldOrbit();
    final replayAligned = _sceneTimeline?.mapping != null;
    final sharedViewDrawn =
        replayAligned && _entryView != null && _scene.sharedViewDrawn;
    if (_entryWatch != null) {
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation && _freeView) {
          _finishReplayEntry(
            ReplayEntryOutcome.ready,
            replayAligned: replayAligned,
            sharedViewDrawn: sharedViewDrawn,
          );
        }
      });
    }
    if (replayAligned) {
      _measurement?.record(
        SharedMomentStage.freeViewOpened,
        tracksOrbit: _scene.tracksOrbit,
      );
      _observeOrbit();
      if (sharedViewDrawn) {
        _measurement?.record(SharedMomentStage.sharedViewDrawn);
      }
      _observePausedReplay();
    }
    _transferModeControlFocus();
    widget.onFreeViewChanged(true);
  }

  void _observeSharedMomentPlayback() {
    final measurement = _measurement;
    final value = _video.value;
    if (measurement == null ||
        _freeView ||
        _entering ||
        value.status != ViewerStatus.ready ||
        value.buffering ||
        !value.playing) {
      _previousPlayingPosition = null;
      return;
    }
    final previous = _previousPlayingPosition;
    _previousPlayingPosition = value.position;
    if (previous == null) return;
    final elapsed = value.position - previous;
    if (elapsed > Duration.zero && elapsed <= const Duration(seconds: 1)) {
      measurement.record(SharedMomentStage.videoPlaying);
      final event = clip.context?.event;
      if (!_watchedPreview &&
          measurement.source == SharePilotSource.share &&
          event != null &&
          measurement.nextReplay(event.entity.id) != null) {
        setState(() => _watchedPreview = true);
      }
    }
  }

  Future<void> _back({bool? resumeAfterHold}) async {
    if (!_freeView || _pendingVideo) return;
    final generation = _generation;
    final captured = await _scene.capture();
    if (!mounted || !widget.active || generation != _generation || !_freeView) {
      return;
    }
    final timeline = _sceneTimeline;
    final position = timeline == null
        ? captured.position
        : timeline.mapping?.toPreview(captured.position) ?? _entryPosition;
    final play =
        timeline == null ||
            (timeline.mapping != null && timeline.frameCount > 1)
        ? captured.playing
        : _wasPlaying;
    setState(() {
      if (_videoNeedsRetry || _video.value.status == ViewerStatus.error) {
        _videoAttempt++;
      }
      _videoNeedsRetry = false;
      _pendingVideo = true;
      _videoRequested = true;
      _videoPlayback = PlaybackState(position, resumeAfterHold ?? play);
    });
  }

  void _videoRestored() {
    if (!mounted || !widget.active || !_pendingVideo) return;
    setState(() {
      if (_usedOpeningCamera) {
        // Leave the authored camera behind when someone next holds the video.
        _sceneRequested = false;
        _sceneReady = false;
        _sceneTimeline = null;
        _replayFocused = false;
      }
      _resetEntry();
      _freeView = false;
      _pendingVideo = false;
    });
    _transferModeControlFocus();
    widget.onFreeViewChanged(false);
  }

  void _onSceneStatus(ViewerStatus status) {
    if (status != ViewerStatus.error || !widget.active || !_sceneRequested) {
      return;
    }
    _finishReplayEntry(ReplayEntryOutcome.failed);
    final wasPlaying = _wasPlaying;
    _stopScenePrewarm();
    setState(() {
      _resetEntry();
      _freeView = false;
      _videoRequested = true;
      _pendingVideo = false;
      _sceneRequested = false;
      _sceneReady = false;
      _sceneError = true;
      _sceneTimeline = null;
      _replayFocused = false;
    });
    _transferModeControlFocus();
    widget.onFreeViewChanged(false);
    if (wasPlaying) unawaited(_video.play());
    _message('別の角度を読み込めませんでした。');
  }

  void _toggleReplayFocus() {
    final ballFocused = _scene.ballReplayFocused;
    final focused = !(ballFocused ?? _replayFocused);
    _scene.setReplayFocus(focused);
    if (ballFocused == null) setState(() => _replayFocused = focused);
  }

  Future<void> _cheer() async {
    if (_current.value.duration <= Duration.zero) return;
    if (widget.account?.user == null) {
      if (!await showAccountDialog(context, widget.account) || !mounted) return;
    }
    if (_cheers.cheer(_current.value.position, _current.value.duration)) {
      setState(() => _cheerPulse++);
      haptics.pulse(12);
    }
  }

  PlaybackState? get _initialVideoPlayback {
    final position = widget.initialPosition;
    return position == null ? null : PlaybackState(position, false);
  }

  SharedReplayView? get _initialViewForClip {
    final view = widget.initialReplayView;
    return view != null &&
            clip.acceptsSharedView(view.revision) &&
            widget.initialPosition != null &&
            clip.manifestUrl != null &&
            clip.manifestUrl == clip.freeViewUrl
        ? view
        : null;
  }

  SharedReplayView? _sharedViewAt(Duration position) {
    final initial = widget.initialPosition;
    if (_hasEntered ||
        initial == null ||
        (position - initial).abs() > const Duration(milliseconds: 50)) {
      return null;
    }
    return _initialViewForClip;
  }

  Duration? _sharedPosition(ViewerValue video) {
    final initial = widget.initialPosition;
    return initial != null &&
            clip.previewUrl != null &&
            clip.freeViewUrl != null &&
            (_initialViewForClip != null || clip.playbackMapping != null) &&
            (video.status != ViewerStatus.ready || initial <= video.duration)
        ? initial
        : null;
  }

  FeaturedReplay? _featuredReplay(ViewerValue video) {
    final feature = clip.featuredReplay;
    return feature != null &&
            video.status == ViewerStatus.ready &&
            feature.position <= video.duration &&
            clip.playbackMapping != null &&
            clip.manifestUrl != null &&
            clip.manifestUrl == clip.freeViewUrl
        ? feature
        : null;
  }

  ImageProvider? _sharedPoster(Duration position) {
    if (clip.playbackMapping == null ||
        clip.manifestUrl == null ||
        clip.manifestUrl != clip.freeViewUrl) {
      return null;
    }
    final path = sharedArrivalPoster(clip.id, clip.revision, position);
    return widget.initialSharedPoster ??
        (path == null ? null : NetworkImage(path));
  }

  Future<ShareMoment?> _captureShareMoment() async {
    final active = _current;
    if (clip.previewUrl == null || active.value.status != ViewerStatus.ready) {
      return null;
    }
    final generation = _generation;
    final captured = await active.captureForShare();
    if (!mounted ||
        !widget.active ||
        generation != _generation ||
        !identical(active, _current)) {
      return null;
    }
    final position = _freeView
        ? _sceneTimeline?.mapping?.toPreview(captured.position)
        : captured.position;
    if (position == null || position < Duration.zero) return null;
    final view =
        _freeView &&
            clip.manifestUrl != null &&
            clip.manifestUrl == clip.freeViewUrl &&
            captured.camera != null
        ? SharedReplayView(clip.sharedViewRevision, captured.camera!)
        : null;
    final encoded = view?.toParameter() == null ? null : view;
    if (position == Duration.zero && encoded == null) return null;
    return ShareMoment(
      position,
      view: encoded,
      captureImage:
          encoded != null && !captured.playing && active.supportsReplayImage
          ? () async =>
                mounted &&
                    widget.active &&
                    generation == _generation &&
                    identical(active, _current)
                ? active.captureReplayImage(captured)
                : null
          : null,
    );
  }

  void _openEventPage(Uri url) {
    final requested = widget.openEventPage(url);
    _measurement?.record(SharedMomentStage.eventLinkClicked);
    if (!requested) _message('案内ページを開けませんでした。');
  }

  void _showDetails(double width) {
    showFeedSheet(
      context,
      title: '概要',
      width: width,
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(clip.title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          if (widget.initialDiscovery case final note?) SelectableText(note),
          Text(clip.sport),
          Wrap(
            spacing: 8,
            children: clip.tags
                .map(
                  (tag) => TextButton(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onTag?.call(tag);
                    },
                    child: Text('#$tag'),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 12),
          SelectableText(clip.description, semanticsLabel: clip.description),
          if (clip.context case final details?)
            SportsContextDetails(
              context: details,
              onViewPublisher: widget.onViewPublisher == null
                  ? null
                  : (id) {
                      Navigator.pop(context);
                      widget.onViewPublisher!(id);
                    },
              onSearch: widget.onQuery == null
                  ? null
                  : (query) {
                      Navigator.pop(context);
                      widget.onQuery!(query);
                    },
            ),
          TextButton.icon(
            onPressed: () {
              Navigator.pop(context);
              showComments(this.context, clip.id, widget.account);
            },
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('コメントを見る'),
          ),
          if (_cheers.hasPending)
            TextButton(
              onPressed: () => _cheers.flush(),
              child: const Text('送信待ちの声援を再送'),
            ),
        ],
      ),
    );
  }

  Widget _videoSurface() => PreviewViewer(
    key: ValueKey((clip.id, clip.revision, clip.previewUrl, _videoAttempt)),
    source: clip.previewUrl!,
    previewFrameRate: clip.previewFrameRate,
    factory: widget.viewerFactory,
    controller: _video,
    showControls: false,
    interactive: false,
    playback: _videoPlayback,
    onReady: _warmScene,
    onPlaybackRestored: _videoRestored,
    onStatusChanged: (status) {
      if (status == ViewerStatus.error && _pendingVideo) {
        setState(() {
          _pendingVideo = false;
          _videoNeedsRetry = true;
        });
        _message('動画を表示できませんでした。もう一度戻る操作を試してください。');
      }
    },
    visible: (!_freeView || _pendingVideo) && widget.active,
  );

  // Keep the pointer target mounted across the video-to-iframe transition.
  Widget _videoInputSurface() => Positioned.fill(
    key: const Key('replay-video-input-layer'),
    child: PointerInterceptor(
      child: Listener(
        onPointerMove: _moveHeldPointer,
        onPointerUp: _finishHeldPointer,
        onPointerCancel: (event) => _finishHeldPointer(event, cancelled: true),
        child: GestureDetector(
          key: const Key('video-playback-surface'),
          onTap: _entering || _freeView
              ? null
              : () => unawaited(_video.toggle()),
          behavior: HitTestBehavior.opaque,
          child: clip.freeViewUrl != null || _exhibitReplay != null
              ? Semantics(
                  label: '長押しで角度を変える',
                  button: true,
                  onLongPress: _freeView ? null : _beginEntry,
                  child: RawGestureDetector(
                    key: const Key('immersive-hold-area'),
                    behavior: HitTestBehavior.translucent,
                    gestures: {
                      LongPressGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            LongPressGestureRecognizer
                          >(
                            () => LongPressGestureRecognizer(
                              duration: const Duration(milliseconds: 350),
                            ),
                            (instance) {
                              instance.onLongPressDown = (_) {
                                _playingOnHoldDown = _video.value.playing;
                                _prepareHoldManifest();
                              };
                              instance.onLongPressCancel = _stopHoldManifest;
                              instance.onLongPressStart = (_) {
                                unawaited(
                                  _beginEntry(
                                    heldPointer: instance.primaryPointer,
                                    playingOnHoldDown: _playingOnHoldDown,
                                    fromFeaturedReplay:
                                        _featuredReplay(_video.value) != null,
                                  ),
                                );
                              };
                            },
                          ),
                    },
                    child: const SizedBox.expand(),
                  ),
                )
              : const SizedBox.expand(),
        ),
      ),
    ),
  );

  void _prepareHoldManifest() {
    final manifest = clip.manifestUrl;
    final codec = clip.codec;
    final preview = clip.previewUrl;
    if (!widget.active ||
        _sceneRequested ||
        _cancelPrewarm != null ||
        _holdManifestTimer != null ||
        _cancelHoldManifest != null ||
        _video.value.status != ViewerStatus.ready ||
        manifest == null ||
        manifest != clip.freeViewUrl ||
        codec == null ||
        preview == null) {
      return;
    }
    // Give a tap or scroll time to win. The video clock still determines the
    // exact replay sample only when the long press is actually recognized.
    _holdManifestTimer = Timer(const Duration(milliseconds: 120), () {
      _holdManifestTimer = null;
      if (_sceneRequested || _cancelPrewarm != null) return;
      _cancelHoldManifest = prewarmFreeView(
        manifest,
        clip.id,
        clip.revision,
        codec,
        preview: preview,
        position: _video.value.position,
        metadataOnly: true,
      );
    });
  }

  void _stopHoldManifest() {
    _holdManifestTimer?.cancel();
    _holdManifestTimer = null;
    _cancelHoldManifest?.call();
    _cancelHoldManifest = null;
  }

  void _warmScene({Duration? sharedPosition}) {
    final manifest = clip.manifestUrl;
    final codec = clip.codec;
    final preview = clip.previewUrl;
    final initial = widget.initialPosition;
    if (!widget.active ||
        _sceneRequested ||
        _cancelPrewarm != null ||
        manifest == null ||
        manifest != clip.freeViewUrl ||
        codec == null ||
        preview == null) {
      return;
    }
    final video = _video.value;
    final pausedModel =
        initial != null && (sharedPosition == null || sharedPosition == initial)
        ? sharedArrivalPausedModel(clip.id, clip.revision, initial)
        : null;
    if (sharedPosition == null &&
        (initial == null || video.playing || pausedModel != null)) {
      return;
    }
    _cancelPrewarm = prewarmFreeView(
      manifest,
      clip.id,
      clip.revision,
      codec,
      preview: preview,
      position: sharedPosition ?? video.position,
      mapping: clip.playbackMapping,
      pausedModel: pausedModel,
    );
    if (sharedPosition == null && _cancelPrewarm != null) {
      _prewarmPosition = video.position;
      _video.addListener(_checkScenePrewarmPosition);
    }
  }

  void _checkScenePrewarmPosition() {
    final video = _video.value;
    if (video.status == ViewerStatus.error ||
        video.playing ||
        (video.status == ViewerStatus.ready &&
            video.position != _prewarmPosition)) {
      _stopScenePrewarm();
    }
  }

  void _stopScenePrewarm() {
    _cancelPrewarm?.call();
    _cancelPrewarm = null;
    if (_prewarmPosition != null) {
      _prewarmPosition = null;
      _video.removeListener(_checkScenePrewarmPosition);
    }
  }

  @override
  void dispose() {
    _entryLifecycle.dispose();
    _clearHeldDrag();
    _stopScenePrewarm();
    widget.account?.removeListener(_accountChanged);
    unawaited(_cheers.finish());
    _scene.removeListener(_onSceneChanged);
    _videoPresentation.dispose();
    _scenePresentation.dispose();
    _openFreeViewFocus.dispose();
    _openSharedViewFocus.dispose();
    _openFeaturedReplayFocus.dispose();
    _cancelFreeViewFocus.dispose();
    _returnToVideoFocus.dispose();
    _video.dispose();
    _scene.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxHeight < 500;
      final portrait =
          !compact && constraints.maxWidth < constraints.maxHeight * .8;
      final desktopStage = constraints.maxWidth >= 700 && !compact;
      return AnimatedBuilder(
        animation: Listenable.merge([
          _videoPresentation,
          _scenePresentation,
          _cheers,
        ]),
        builder: (context, _) {
          final current = _current.value,
              ready = current.status == ViewerStatus.ready;
          final canFocusReplay =
              _freeView &&
              _heldPointer == null &&
              ready &&
              !_pendingVideo &&
              _scene.wideReplay != true &&
              _scene.supportsReplayFocus;
          final wideReplay = _scene.wideReplay;
          final canFrameReplay =
              _freeView &&
              _heldPointer == null &&
              ready &&
              !_pendingVideo &&
              wideReplay != null &&
              !(_scene.ballReplayFocused ?? _replayFocused);
          final exhibitReplay = _exhibitReplay;
          final linkedPosition = _sharedPosition(_video.value);
          final featured =
              widget.active && !_sceneError && linkedPosition == null
              ? _featuredReplay(_video.value)
              : null;
          final poster = linkedPosition == null || _freeView || ready
              ? null
              : _sharedPoster(linkedPosition);
          final event = clip.context?.event;
          final eventLink = widget.active ? event?.informationUrl : null;
          final measurement = _measurement;
          final landingEventList = event == null
              ? null
              : measurement?.eventHighlights(event.entity.id);
          final eventList =
              landingEventList ??
              (widget.active ? clip.eventHighlightsUrl : null);
          final nextReplay = landingEventList == null
              ? null
              : measurement?.nextReplay(event!.entity.id);
          final replayProgress = landingEventList == null
              ? null
              : measurement?.eventReplayProgress(event!.entity.id);
          final lastReplay =
              replayProgress != null &&
              replayProgress.position == replayProgress.total;
          final moreHighlightsLabel = lastReplay
              ? '大会の映像に戻る'
              : nextReplay == null
              ? '同じ大会のほかのプレー'
              : '次のプレー';
          final moreHighlights =
              landingEventList != null &&
                  (measurement?.source == SharePilotSource.share
                      ? (_hasEntered || _sceneError || _watchedPreview) &&
                            (_freeView || linkedPosition != null)
                      : nextReplay != null || lastReplay) &&
                  ready &&
                  !_entering &&
                  !_pendingVideo &&
                  _heldPointer == null
              ? () {
                  measurement?.record(
                    nextReplay == null
                        ? SharedMomentStage.relatedHighlightsClicked
                        : SharedMomentStage.nextReplayClicked,
                  );
                  widget.openEventList(nextReplay?.url ?? landingEventList);
                }
              : null;
          final firstEventReplay =
              landingEventList != null &&
              measurement?.source == SharePilotSource.event &&
              linkedPosition == null &&
              clip.freeViewUrl != null &&
              !_hasEntered &&
              !_sceneError;
          final modeLabel = switch ((landingEventList != null, _sceneError)) {
            (true, true) => '別角度を再試行',
            (true, false) => '別角度で見る',
            (false, true) => '自由視点を再試行',
            (false, false) => '自由視点で見る',
          };
          return ColoredBox(
            color: const Color(0xff141615),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  top: compact
                      ? 0
                      : desktopStage
                      ? 124
                      : 145,
                  bottom: compact
                      ? 0
                      : desktopStage
                      ? 135
                      : 200,
                  child: ClipRect(
                    child: OverflowBox(
                      minWidth: constraints.maxWidth,
                      maxWidth:
                          constraints.maxWidth *
                          (portrait && !_showEntireFrame ? 1.60 : 1),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_sceneRequested &&
                              widget.active &&
                              clip.freeViewUrl != null)
                            KeyedSubtree(
                              key: ValueKey(
                                '${clip.id}-${clip.revision}-${clip.freeViewUrl}-scene',
                              ),
                              child: ExcludeFocus(
                                key: const Key('entry-scene-content'),
                                excluding: !_freeView,
                                child: ExcludeSemantics(
                                  excluding: !_freeView,
                                  child: IgnorePointer(
                                    ignoring: !_freeView,
                                    child: PreviewViewer(
                                      source: clip.freeViewUrl!,
                                      factory: widget.sceneFactory,
                                      transportIdentity:
                                          clip.manifestUrl != null &&
                                              clip.freeViewUrl ==
                                                  clip.manifestUrl
                                          ? {
                                              'clipId': clip.id,
                                              'revision': clip.revision,
                                              'codec': clip.codec!,
                                            }
                                          : null,
                                      freeView: true,
                                      thumbnailSource: clip.previewUrl,
                                      previewFrameRate: clip.previewFrameRate,
                                      startupPreviewPosition: _entering
                                          ? _entryPosition
                                          : null,
                                      continuity: true,
                                      mapping: clip.playbackMapping,
                                      // Direct result links have no video handoff to
                                      // request the first frame after preparation.
                                      playback: _freeView && !_hasEntered
                                          ? const PlaybackState(
                                              Duration.zero,
                                              false,
                                            )
                                          : null,
                                      onPrepared: (timeline) {
                                        _sceneTimeline = timeline;
                                        if (_entering) unawaited(_alignScene());
                                      },
                                      visible: _freeView || _entering,
                                      controller: _scene,
                                      showControls: false,
                                      onReady: _onSceneReady,
                                      onStatusChanged: _onSceneStatus,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (widget.active &&
                              _videoRequested &&
                              clip.previewUrl != null)
                            Visibility(
                              key: ValueKey('${clip.id}-retained-video'),
                              visible: !_freeView,
                              maintainState: true,
                              child: ColoredBox(
                                key: ValueKey('${clip.id}-video-layer'),
                                color: Colors.black,
                                child: _videoSurface(),
                              ),
                            ),
                          if (widget.active &&
                              poster != null &&
                              _video.value.status != ViewerStatus.error)
                            IgnorePointer(
                              child: Image(
                                key: const Key('shared-arrival-poster'),
                                image: poster,
                                fit: BoxFit.contain,
                                semanticLabel: '共有された場面',
                                errorBuilder: (context, error, stack) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                          if (widget.active &&
                              clip.previewUrl != null &&
                              (_heldPointer != null ||
                                  (!_freeView &&
                                      _video.value.status ==
                                          ViewerStatus.ready)))
                            _videoInputSurface(),
                          if (clip.previewUrl == null && !_freeView)
                            const ViewerMessage(
                              icon: Icons.video_library_outlined,
                              title: '映像を準備しています',
                              description: '公開されたハイライトがここに表示されます。',
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (portrait && !_entering && !_freeView)
                  Positioned(
                    bottom: 94,
                    left: 12,
                    child: TextButton.icon(
                      icon: Icon(
                        _showEntireFrame
                            ? Icons.zoom_in
                            : Icons.fit_screen_outlined,
                        size: 19,
                      ),
                      label: Text(_showEntireFrame ? '拡大表示' : '全体表示'),
                      onPressed: () =>
                          setState(() => _showEntireFrame = !_showEntireFrame),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ),
                if (!_entering)
                  Positioned(
                    right: 8,
                    bottom: compact
                        ? null
                        : desktopStage
                        ? 78
                        : 91,
                    top: compact ? 72 : null,
                    child: PointerInterceptor(
                      intercepting: _freeView,
                      child: ClipActions(
                        clip: clip,
                        active: widget.active,
                        account: widget.account,
                        share: widget.shareAction,
                        eventShareChannel: measurement?.eventChannel,
                        captureShareMoment: _captureShareMoment,
                        shareCurrentAngle:
                            _freeView &&
                            ready &&
                            clip.previewUrl != null &&
                            clip.manifestUrl != null &&
                            clip.manifestUrl == clip.freeViewUrl &&
                            _sceneTimeline?.mapping != null,
                        onMomentShareResult: measurement?.recordMomentShare,
                        compact: compact,
                        sheetWidth: constraints.maxWidth,
                        onCheer: () => unawaited(_cheer()),
                        cheers: _cheers.total,
                        cheerPulse: _cheerPulse,
                        showCommentsButton: widget.account != null,
                      ),
                    ),
                  ),
                if (!_entering)
                  Positioned(
                    left: 16,
                    right: compact ? 16 : 80,
                    top: compact ? null : 75,
                    bottom: compact ? 106 : null,
                    child: PointerInterceptor(
                      intercepting: _freeView,
                      child: Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: () => _showDetails(constraints.maxWidth),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 48,
                                ),
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (widget.initialDiscovery
                                              case final note?)
                                            Text(
                                              note,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          Text(
                                            clip.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: compact ? 16 : 25,
                                              height: 1.2,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (replayProgress != null) ...[
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          '${replayProgress.total}本中${replayProgress.position}本目',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ),
                                    ] else if (!_freeView) ...[
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          clip.sport,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (eventList != null &&
                              (moreHighlights == null || nextReplay != null))
                            Tooltip(
                              message:
                                  landingEventList == null ||
                                      measurement?.source ==
                                          SharePilotSource.share
                                  ? '同じ大会のほかの映像を見る'
                                  : '大会の映像一覧に戻る',
                              child: TextButton(
                                key: const Key('clip-event-highlights'),
                                onPressed: () {
                                  if (moreHighlights != null) {
                                    measurement?.record(
                                      SharedMomentStage
                                          .relatedHighlightsClicked,
                                    );
                                  }
                                  widget.openEventList(eventList);
                                },
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                child: const Text('大会の映像', maxLines: 1),
                              ),
                            ),
                          if (eventLink != null)
                            Tooltip(
                              message: '別タブで開く（${eventLink.host}）',
                              child: TextButton(
                                key: const Key('clip-event-link'),
                                onPressed: () => _openEventPage(eventLink),
                                child: Text(
                                  event!.kind == 'match' ? '大会案内' : 'イベント案内',
                                  style: const TextStyle(fontSize: 12),
                                  maxLines: 1,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (!_entering)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 52,
                    child: ValueListenableBuilder<ViewerValue>(
                      valueListenable: _current,
                      builder: (context, value, _) =>
                          value.duration > Duration.zero
                          ? CheerSeekBar(
                              bins: _cheers.bins,
                              position: value.position,
                              duration: value.duration,
                              intercepting: _freeView,
                              thumbnailSource: clip.previewUrl,
                              onTogglePlayback:
                                  value.status == ViewerStatus.ready &&
                                      value.canPlay
                                  ? () => unawaited(_current.toggle())
                                  : null,
                              onSeek: value.status == ViewerStatus.ready
                                  ? (p) {
                                      _previousPlayingPosition = null;
                                      unawaited(_current.seek(p));
                                    }
                                  : null,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                if (!_entering)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 4,
                    child: PointerInterceptor(
                      intercepting: _freeView,
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: current.playing ? '一時停止' : '再生',
                            onPressed: ready && current.canPlay
                                ? () => unawaited(_current.toggle())
                                : null,
                            icon: Icon(
                              current.playing ? Icons.pause : Icons.play_arrow,
                            ),
                          ),
                          if (_freeView)
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  focusNode: _returnToVideoFocus,
                                  onPressed: _back,
                                  child: const Text(
                                    '動画に戻る',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            )
                          else if (clip.freeViewUrl != null &&
                              !firstEventReplay)
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  focusNode: _openFreeViewFocus,
                                  onPressed: ready || clip.previewUrl == null
                                      ? _beginEntry
                                      : null,
                                  onLongPress: ready || clip.previewUrl == null
                                      ? _beginEntry
                                      : null,
                                  child: Text(
                                    modeLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            )
                          else
                            const Spacer(),
                          IconButton(
                            tooltip: '概要',
                            onPressed: () => _showDetails(constraints.maxWidth),
                            icon: const Icon(Icons.info_outline),
                          ),
                          if (!_freeView)
                            IconButton(
                              tooltip: current.muted ? 'ミュート解除' : 'ミュート',
                              onPressed: ready
                                  ? () => unawaited(_video.mute())
                                  : null,
                              icon: Icon(
                                current.muted
                                    ? Icons.volume_off
                                    : Icons.volume_up,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (widget.active &&
                    !_entering &&
                    !_freeView &&
                    linkedPosition != null)
                  Positioned(
                    bottom: desktopStage ? 78 : 152,
                    left: 16,
                    right: 16,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: PointerInterceptor(
                        child: Wrap(
                          alignment: WrapAlignment.start,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            FilledButton(
                              focusNode: _openSharedViewFocus,
                              onPressed: ready || poster != null
                                  ? () => unawaited(
                                      _beginEntry(fromSharedLink: true),
                                    )
                                  : null,
                              child: Text(
                                '${_initialViewForClip == null ? 'この瞬間を別角度で見る' : 'この角度で見る'}  ${sharedPositionLabel(linkedPosition)}',
                              ),
                            ),
                            if (moreHighlights != null)
                              _MoreHighlightsButton(
                                onPressed: moreHighlights,
                                label: moreHighlightsLabel,
                                replay: nextReplay,
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if ((exhibitReplay != null ||
                        firstEventReplay ||
                        featured != null ||
                        moreHighlights != null) &&
                    !_entering &&
                    !_freeView)
                  Positioned(
                    bottom: desktopStage ? 78 : 152,
                    left: 16,
                    right: 16,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: Wrap(
                        alignment: WrapAlignment.start,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (exhibitReplay != null)
                            PointerInterceptor(
                              child: FilledButton(
                                onPressed: () => widget.openEventList(
                                  Uri.base.resolve(
                                    '/demo/${exhibitReplay.$2}/index.html',
                                  ),
                                ),
                                child: Text(exhibitReplay.$1),
                              ),
                            )
                          else if (firstEventReplay || featured != null)
                            PointerInterceptor(
                              child: FilledButton(
                                focusNode: featured == null
                                    ? _openFreeViewFocus
                                    : _openFeaturedReplayFocus,
                                onPressed: !ready
                                    ? null
                                    : featured == null
                                    ? _beginEntry
                                    : () => unawaited(
                                        _beginEntry(fromFeaturedReplay: true),
                                      ),
                                child: Text(
                                  featured == null
                                      ? '別角度で見る'
                                      : '${featured.label}を別角度で見る',
                                ),
                              ),
                            ),
                          if (moreHighlights != null)
                            PointerInterceptor(
                              child: _MoreHighlightsButton(
                                onPressed: moreHighlights,
                                label: moreHighlightsLabel,
                                replay: nextReplay,
                              ),
                            )
                          else if (ready)
                            ColoredBox(
                              color: Color(0xD9101010),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                child: Text(
                                  featured == null
                                      ? '長押しでも角度を変えられます'
                                      : '長押しして左右にドラッグ',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  )
                else if (_entering ||
                    (_freeView &&
                        (!_orbitHintDismissed ||
                            canFocusReplay ||
                            canFrameReplay ||
                            moreHighlights != null)) ||
                    (widget.active &&
                        ready &&
                        !_hasEntered &&
                        !_sceneError &&
                        clip.freeViewUrl != null))
                  Positioned(
                    bottom: _entering ? 24 : 153,
                    left: 16,
                    right: 16,
                    child: Align(
                      alignment: _entering
                          ? Alignment.bottomCenter
                          : Alignment.bottomLeft,
                      child: _ViewHint(
                        entering: _entering,
                        freeView: _freeView,
                        holding: _heldPointer != null,
                        showOrbitHint: !_orbitHintDismissed,
                        replayFocused:
                            _scene.ballReplayFocused ?? _replayFocused,
                        focusLabel: _scene.ballReplayFocused == null
                            ? '${clip.replayFocusSubject ?? "プレー"}に寄る'
                            : 'ボールに寄る',
                        onReplayFocus: canFocusReplay
                            ? _toggleReplayFocus
                            : null,
                        wideReplay: wideReplay == true,
                        onReplayFraming: canFrameReplay
                            ? () => _scene.setWideReplay(wideReplay != true)
                            : null,
                        onMoreHighlights: moreHighlights,
                        moreHighlightsLabel: moreHighlightsLabel,
                        nextReplay: nextReplay,
                        onCancel: _cancelEntry,
                        cancelFocus: _cancelFreeViewFocus,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    },
  );
}

class _ViewHint extends StatelessWidget {
  const _ViewHint({
    required this.entering,
    required this.freeView,
    required this.holding,
    required this.showOrbitHint,
    required this.replayFocused,
    required this.focusLabel,
    this.onReplayFocus,
    required this.wideReplay,
    this.onReplayFraming,
    this.onMoreHighlights,
    required this.moreHighlightsLabel,
    this.nextReplay,
    required this.onCancel,
    required this.cancelFocus,
  });

  final bool entering, freeView, holding, showOrbitHint, replayFocused;
  final String focusLabel;
  final VoidCallback? onReplayFocus;
  final bool wideReplay;
  final VoidCallback? onReplayFraming;
  final VoidCallback? onMoreHighlights;
  final String moreHighlightsLabel;
  final NextEventReplay? nextReplay;
  final VoidCallback onCancel;
  final FocusNode cancelFocus;

  @override
  Widget build(BuildContext context) => PointerInterceptor(
    intercepting:
        entering ||
        onReplayFocus != null ||
        onReplayFraming != null ||
        onMoreHighlights != null,
    child: ColoredBox(
      color: const Color(0xD9101010),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            if (!freeView || showOrbitHint)
              Semantics(
                liveRegion: entering,
                child: Text(
                  entering
                      ? '別の角度を読み込み中'
                      : freeView
                      ? holding
                            ? '押したまま動かす'
                            : 'ドラッグで角度を変える'
                      : '長押しして、そのまま横へ',
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                ),
              ),
            if (entering)
              TextButton(
                focusNode: cancelFocus,
                onPressed: onCancel,
                child: const Text('キャンセル'),
              ),
            if (onReplayFocus != null)
              TextButton(
                onPressed: onReplayFocus,
                child: Text(replayFocused ? '元の画角に戻す' : focusLabel),
              ),
            if (onReplayFraming != null)
              TextButton(
                onPressed: onReplayFraming,
                child: Text(wideReplay ? '元の広さに戻す' : '広く見る'),
              ),
            if (onMoreHighlights != null)
              _MoreHighlightsButton(
                onPressed: onMoreHighlights!,
                label: moreHighlightsLabel,
                replay: nextReplay,
              ),
          ],
        ),
      ),
    ),
  );
}

class _MoreHighlightsButton extends StatelessWidget {
  const _MoreHighlightsButton({
    required this.onPressed,
    required this.label,
    this.replay,
  });

  final VoidCallback onPressed;
  final String label;
  final NextEventReplay? replay;

  @override
  Widget build(BuildContext context) {
    final title = replay?.title;
    final poster = replay?.poster;
    return FilledButton.tonalIcon(
      key: const Key('continue-event-highlights'),
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFF2A2522),
        foregroundColor: Colors.white,
        side: const BorderSide(color: Color(0xFF60534B)),
      ),
      label: title == null
          ? Text(label)
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (poster != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: Image.network(
                          Uri.base.resolveUri(poster).toString(),
                          width: 52,
                          height: 32,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 176),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white70,
                            ),
                          ),
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
      icon: Icon(
        Icons.chevron_right,
        size: 18,
        color: Theme.of(context).colorScheme.primary,
      ),
      iconAlignment: IconAlignment.end,
    );
  }
}
