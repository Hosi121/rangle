import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;

import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';

import '../sharing/share_clip.dart' show ReplayShareImage;
import 'viewer_adapter.dart';

/// Borrows a viewer; PreviewViewer remains responsible for its lifetime.
class PlaybackController extends ChangeNotifier
    implements ValueListenable<ViewerValue> {
  ViewerAdapter? _adapter;
  ViewerValue _lastValue = const ViewerValue();
  (bool, bool, bool?, bool?, PausedReplayProgress?) _lastControls = (
    false,
    false,
    null,
    null,
    null,
  );
  @override
  ViewerValue get value => _adapter?.value ?? const ViewerValue();
  void attach(ViewerAdapter adapter) {
    _adapter?.removeListener(_changed);
    _adapter = adapter;
    _lastValue = adapter.value;
    _lastControls = (
      hasOrbited,
      supportsReplayFocus,
      ballReplayFocused,
      wideReplay,
      pausedReplayProgress,
    );
    adapter.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_adapter, adapter)) notifyListeners();
    });
  }

  void detach(ViewerAdapter adapter) {
    if (!identical(_adapter, adapter)) return;
    adapter.removeListener(_changed);
    _adapter = null;
  }

  void _changed() {
    final next = value;
    final controls = (
      hasOrbited,
      supportsReplayFocus,
      ballReplayFocused,
      wideReplay,
      pausedReplayProgress,
    );
    if (next == _lastValue && controls == _lastControls) return;
    _lastValue = next;
    _lastControls = controls;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      final adapter = _adapter;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (adapter != null && identical(adapter, _adapter)) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  Future<void> seek(Duration position) async => _adapter?.seek(position);
  Future<PlaybackState> capture() async =>
      await _adapter?.capturePlayback() ??
      PlaybackState(value.position, value.playIntent ?? value.playing);
  Future<PlaybackState> captureForShare() async =>
      await _adapter?.captureSharePlayback() ??
      PlaybackState(value.position, value.playIntent ?? value.playing);
  bool get supportsReplayImage => _adapter?.supportsReplayImage ?? false;
  Future<ReplayShareImage?> captureReplayImage(PlaybackState expected) async =>
      await _adapter?.captureReplayImage(expected);
  Future<bool> restore(PlaybackState state) async =>
      await _adapter?.restorePlayback(state) ?? false;
  Future<void> pausePlayback() async {
    if (value.playing) await _adapter?.togglePlayback();
  }

  Future<void> play() async {
    if (!value.playing && value.canPlay) await _adapter?.togglePlayback();
  }

  Future<void> toggle() async => _adapter?.togglePlayback();
  Future<void> mute() async => _adapter?.toggleMute();
  void orbitFromDrag(Offset delta) => _adapter?.orbitFromDrag(delta);
  bool get supportsReplayFocus => _adapter?.supportsReplayFocus ?? false;
  bool? get ballReplayFocused => _adapter?.ballReplayFocused;
  bool? get wideReplay => _adapter?.wideReplay;
  bool get sharedViewDrawn => _adapter?.sharedViewDrawn ?? false;
  PausedReplayProgress? get pausedReplayProgress =>
      _adapter?.pausedReplayProgress;
  bool get tracksOrbit => _adapter?.tracksOrbit ?? false;
  bool get hasOrbited => _adapter?.hasOrbited ?? false;
  void setReplayFocus(bool focused) => _adapter?.setReplayFocus(focused);
  void setWideReplay(bool wide) => _adapter?.setWideReplay(wide);

  @override
  void dispose() {
    _adapter?.removeListener(_changed);
    _adapter = null;
    super.dispose();
  }
}
