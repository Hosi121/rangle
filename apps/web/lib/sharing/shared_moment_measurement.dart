import 'dart:async';

import 'share_clip.dart';
import 'share_pilot_stub.dart'
    if (dart.library.js_interop) 'share_pilot_web.dart'
    as platform;

enum SharedMomentStage {
  opened('opened'),
  videoPlaying('video_playing'),
  freeViewOpened('free_view_opened'),
  freeViewOrbited('free_view_orbited'),
  sharedViewRequested('shared_view_requested'),
  sharedViewDrawn('shared_view_drawn'),
  sharedPausedDrawn('shared_paused_drawn'),
  sharedPausedOrbited('shared_paused_orbited'),
  sharedPausedMotionRequested('shared_paused_motion_requested'),
  sharedPausedMotionDrawn('shared_paused_motion_drawn'),
  replayPausedDrawn('replay_paused_drawn'),
  replayPausedOrbited('replay_paused_orbited'),
  replayPausedMotionRequested('replay_paused_motion_requested'),
  replayPausedMotionDrawn('replay_paused_motion_drawn'),
  eventLinkClicked('event_link_clicked'),
  relatedHighlightsClicked('related_highlights_clicked'),
  nextReplayClicked('next_replay_clicked'),
  momentLinkCopied('moment_link_copied', shareTarget: 'moment'),
  momentLinkHandedOff('moment_link_handed_off', shareTarget: 'moment'),
  angleLinkCopied('moment_link_copied', shareTarget: 'angle'),
  angleLinkHandedOff('moment_link_handed_off', shareTarget: 'angle');

  const SharedMomentStage(this.wireValue, {this.shareTarget});
  final String wireValue;
  final String? shareTarget;
}

enum SharePilotSource { share, event }

enum SharePilotEntry { clip, moment, angle }

enum ReplayEntryOutcome { ready, cancelled, failed }

typedef NextEventReplay = ({Uri url, String? title, Uri? poster});
typedef EventReplayProgress = ({int position, int total});

typedef SharedMomentReporter = Future<void> Function(
  String clipId,
  SharedMomentStage stage,
  SharePilotSource source,
  SharePilotEntry entry,
);

typedef ReplayEntryReporter = Future<void> Function(
  String clipId,
  SharePilotSource source,
  SharePilotEntry entry,
  ReplayEntryOutcome outcome,
  String? waitBucket,
);

/// Binds one browser landing to one clip and reports each stage at most once.
class SharedMomentMeasurement {
  SharedMomentMeasurement._(
    this.clipId,
    this.source,
    this.eventChannel,
    this._relatedEventId,
    this._nextReplay,
    this._eventReplayProgress,
    this._hasTimestamp,
    this._report,
    this._reportReplayEntry,
    this._reportSharedViewEntry,
  );

  static SharedMomentMeasurement? forCurrentPage(Uri link) => forLanding(
    link,
    configuredClips:
        platform.configuredPilotClip() ??
        const String.fromEnvironment('RANGLE_SHARE_PILOT_CLIPS'),
    relatedEventId: platform.configuredRelatedEvent(),
    nextReplay: platform.configuredNextReplay(),
    nextReplayTitle: platform.configuredNextReplayTitle(),
    nextReplayPoster: platform.configuredNextReplayPoster(),
    replayProgress: platform.configuredEventReplayProgress(),
  );

  static SharedMomentMeasurement? forLanding(
    Uri link, {
    required String configuredClips,
    String? relatedEventId,
    String? nextReplay,
    String? nextReplayTitle,
    String? nextReplayPoster,
    String? replayProgress,
    SharedMomentReporter? report,
    ReplayEntryReporter? reportReplayEntry,
    ReplayEntryReporter? reportSharedViewEntry,
  }) {
    if (configuredClips.isEmpty) return null;
    final markers = link.queryParametersAll['via'];
    final ids = link.queryParametersAll['clip'];
    final params = link.queryParameters;
    final hasTimestamp = parseSharedPosition(link) != null;
    final source = switch (markers) {
      ['share'] => SharePilotSource.share,
      ['event'] => SharePilotSource.event,
      _ => null,
    };
    if (link.path != '/demo/' ||
        params.containsKey('live') ||
        params.containsKey('organization') ||
        params['generate'] == '1' ||
        params['publisher'] == '1' ||
        source == null ||
        ids == null ||
        ids.length != 1 ||
        ((source == SharePilotSource.share || params.containsKey('t')) &&
            !hasTimestamp)) {
      return null;
    }
    final clipId = ids.single;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(clipId) ||
        !configuredClips.split(',').map((id) => id.trim()).contains(clipId)) {
      return null;
    }
    final eventChannel = shareEventChannel(link.queryParametersAll['channel']);
    final nextUrl = _validatedNextReplay(nextReplay, clipId);
    return SharedMomentMeasurement._(
      clipId,
      source,
      eventChannel,
      relatedEventId,
      nextUrl == null
          ? null
          : (
              url: nextUrl,
              title: _validatedNextReplayTitle(nextReplayTitle),
              poster: _validatedNextReplayPoster(
                nextReplayPoster,
                nextUrl.queryParameters['clip']!,
              ),
            ),
      _validatedReplayProgress(
        replayProgress,
        continuing: source == SharePilotSource.event && eventChannel == 'next',
        hasNext: nextUrl != null,
      ),
      hasTimestamp,
      report,
      reportReplayEntry ?? _reportResultAs('free_view_entry_result'),
      reportSharedViewEntry ?? _reportResultAs('shared_view_entry_result'),
    );
  }

  static ReplayEntryReporter _reportResultAs(String stage) =>
      (id, source, entry, outcome, waitBucket) => platform.reportStage(
        id,
        stage,
        source.name,
        entry.name,
        outcome: outcome.name,
        waitBucket: waitBucket,
      );

  final String clipId;
  final SharePilotSource source;
  final String? eventChannel;
  final String? _relatedEventId;
  final NextEventReplay? _nextReplay;
  final EventReplayProgress? _eventReplayProgress;
  final bool _hasTimestamp;
  final SharedMomentReporter? _report;
  final ReplayEntryReporter _reportReplayEntry;
  final ReplayEntryReporter _reportSharedViewEntry;
  final _reported = <SharedMomentStage>{};
  SharePilotEntry? _entry;
  bool _replayEntryReported = false;
  bool _sharedViewEntryReported = false;
  bool _tracksOrbit = false;

  bool get canRecordReplayEntry =>
      _reported.contains(SharedMomentStage.opened) && !_replayEntryReported;

  bool get canRecordSharedViewEntry =>
      source == SharePilotSource.share &&
      _entry == SharePilotEntry.angle &&
      _reported.contains(SharedMomentStage.opened) &&
      !_sharedViewEntryReported;

  Uri? eventHighlights(String eventId) {
    final sharedReplay = source == SharePilotSource.share;
    if (!RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(eventId) ||
        (sharedReplay && _relatedEventId != eventId)) {
      return null;
    }
    final channel = sharedReplay || eventChannel == 'next'
        ? 'share'
        : eventChannel;
    return Uri(
      path: '/event/$eventId',
      queryParameters: channel == null
          ? null
          : {
              'channel': channel,
              if (channel == 'share' || channel == 'feed') 'after': clipId,
            },
    );
  }

  static Uri? _validatedNextReplay(String? value, String currentClip) {
    if (value == null || value.length > 256) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.hasScheme ||
        uri.hasAuthority ||
        uri.hasFragment ||
        uri.path != '/demo/') {
      return null;
    }
    final params = uri.queryParametersAll;
    final clip = params['clip']?.singleOrNull;
    final start = params['start']?.singleOrNull;
    return clip != null &&
            clip != currentClip &&
            RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(clip) &&
            params['via']?.singleOrNull == 'event' &&
            params['channel']?.singleOrNull == 'next' &&
            !params.keys.any(
              (key) =>
                  !const {'clip', 'via', 'channel', 't', 'start'}.contains(key),
            ) &&
            (!params.containsKey('start') ||
                (start != null &&
                    start != clip &&
                    RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(start))) &&
            (!params.containsKey('t') || parseSharedPosition(uri) != null)
        ? uri
        : null;
  }

  static String? _validatedNextReplayTitle(String? value) {
    final title = value?.trim();
    return title == null || title.isEmpty || title.length > 160 ? null : title;
  }

  static Uri? _validatedNextReplayPoster(String? value, String clipId) {
    if (value == null ||
        !RegExp(
          '^/demo/share/$clipId/[a-zA-Z0-9_-]{1,64}(?:-[0-9]{1,8}ms)?[.]jpg\$',
        ).hasMatch(value)) {
      return null;
    }
    return Uri.parse(value);
  }

  NextEventReplay? nextReplay(String eventId) =>
      eventId == _relatedEventId ? _nextReplay : null;

  EventReplayProgress? eventReplayProgress(String eventId) =>
      eventId == _relatedEventId ? _eventReplayProgress : null;

  static EventReplayProgress? _validatedReplayProgress(
    String? value, {
    required bool continuing,
    required bool hasNext,
  }) {
    if (value == null) return null;
    final match = RegExp(r'^([1-9][0-9]{0,3})/([1-9][0-9]{0,3})$')
        .firstMatch(value);
    if (match == null) return null;
    final position = int.parse(match[1]!);
    final total = int.parse(match[2]!);
    if (total < 2 ||
        position > total ||
        continuing != (position > 1) ||
        hasNext != (position < total)) {
      return null;
    }
    return (position: position, total: total);
  }

  void recordOpened({required bool hasSharedView}) {
    _entry ??= !_hasTimestamp
        ? SharePilotEntry.clip
        : hasSharedView
        ? SharePilotEntry.angle
        : SharePilotEntry.moment;
    record(SharedMomentStage.opened);
  }

  void recordMomentShare(ShareResult result, {required bool includesAngle}) {
    final stage = switch ((result, includesAngle)) {
      (ShareResult.copied, true) => SharedMomentStage.angleLinkCopied,
      (ShareResult.copied, false) => SharedMomentStage.momentLinkCopied,
      (ShareResult.shared, true) => SharedMomentStage.angleLinkHandedOff,
      (ShareResult.shared, false) => SharedMomentStage.momentLinkHandedOff,
      (ShareResult.cancelled, _) => null,
    };
    if (stage != null) record(stage);
  }

  void recordPausedReplay({
    required bool sharedAngle,
    required bool orbited,
    required bool motionRequested,
    required bool motionDrawn,
  }) {
    final (displayed, rotated, requested, resumed) =
        sharedAngle &&
            source == SharePilotSource.share &&
            _entry == SharePilotEntry.angle
        ? (
            SharedMomentStage.sharedPausedDrawn,
            SharedMomentStage.sharedPausedOrbited,
            SharedMomentStage.sharedPausedMotionRequested,
            SharedMomentStage.sharedPausedMotionDrawn,
          )
        : (
            SharedMomentStage.replayPausedDrawn,
            SharedMomentStage.replayPausedOrbited,
            SharedMomentStage.replayPausedMotionRequested,
            SharedMomentStage.replayPausedMotionDrawn,
          );
    record(displayed);
    if (orbited) record(rotated);
    if (motionRequested) record(requested);
    if (motionDrawn) record(resumed);
  }

  void recordReplayEntry(
    ReplayEntryOutcome outcome,
    Duration elapsed, {
    bool sharedView = false,
  }) {
    final entry = _entry;
    if (entry == null) return;
    if (sharedView) {
      if (!canRecordSharedViewEntry) return;
      _sharedViewEntryReported = true;
    } else {
      if (!canRecordReplayEntry) return;
      _replayEntryReported = true;
    }
    final waitBucket = outcome != ReplayEntryOutcome.ready
        ? null
        : switch (elapsed.inMilliseconds) {
            < 1000 => 'lt_1s',
            < 3000 => '1_to_3s',
            < 8000 => '3_to_8s',
            _ => 'gte_8s',
          };
    final report = sharedView ? _reportSharedViewEntry : _reportReplayEntry;
    unawaited(_sendReplayEntry(report, entry, outcome, waitBucket));
  }

  Future<void> _sendReplayEntry(
    ReplayEntryReporter report,
    SharePilotEntry entry,
    ReplayEntryOutcome outcome,
    String? waitBucket,
  ) async {
    try {
      await report(clipId, source, entry, outcome, waitBucket);
    } catch (_) {
      // Measurement is best-effort and does not change playback state.
    }
  }

  void record(SharedMomentStage stage, {bool tracksOrbit = false}) {
    final entry = _entry;
    if (entry == null) return;
    if (stage != SharedMomentStage.opened &&
        !_reported.contains(SharedMomentStage.opened)) {
      return;
    }
    if ((stage == SharedMomentStage.sharedViewRequested ||
            stage == SharedMomentStage.sharedViewDrawn) &&
        entry != SharePilotEntry.angle) {
      return;
    }
    if (stage == SharedMomentStage.sharedViewDrawn &&
        !_reported.contains(SharedMomentStage.freeViewOpened)) {
      return;
    }
    final prerequisite = switch (stage) {
      SharedMomentStage.sharedPausedDrawn => SharedMomentStage.sharedViewDrawn,
      SharedMomentStage.sharedPausedOrbited ||
      SharedMomentStage.sharedPausedMotionRequested =>
        SharedMomentStage.sharedPausedDrawn,
      SharedMomentStage.sharedPausedMotionDrawn =>
        SharedMomentStage.sharedPausedMotionRequested,
      SharedMomentStage.replayPausedDrawn => SharedMomentStage.freeViewOpened,
      SharedMomentStage.replayPausedOrbited ||
      SharedMomentStage.replayPausedMotionRequested =>
        SharedMomentStage.replayPausedDrawn,
      SharedMomentStage.replayPausedMotionDrawn =>
        SharedMomentStage.replayPausedMotionRequested,
      _ => null,
    };
    final sharedPause = switch (stage) {
      SharedMomentStage.sharedPausedDrawn ||
      SharedMomentStage.sharedPausedOrbited ||
      SharedMomentStage.sharedPausedMotionRequested ||
      SharedMomentStage.sharedPausedMotionDrawn => true,
      _ => false,
    };
    if ((sharedPause &&
            (source != SharePilotSource.share ||
                entry != SharePilotEntry.angle)) ||
        (prerequisite != null && !_reported.contains(prerequisite))) {
      return;
    }
    if (stage == SharedMomentStage.freeViewOrbited && !_tracksOrbit) return;
    if (stage == SharedMomentStage.relatedHighlightsClicked &&
        (source != SharePilotSource.share || _relatedEventId == null)) {
      return;
    }
    if (stage == SharedMomentStage.nextReplayClicked &&
        (_relatedEventId == null || _nextReplay == null)) {
      return;
    }
    if (stage.shareTarget != null &&
        _reported.any((reported) => reported.shareTarget != null)) {
      return;
    }
    if (!_reported.add(stage)) return;
    final orbitTracking =
        stage == SharedMomentStage.freeViewOpened && tracksOrbit;
    if (orbitTracking) _tracksOrbit = true;
    unawaited(_send(stage, entry, orbitTracking));
  }

  Future<void> _send(
    SharedMomentStage stage,
    SharePilotEntry entry,
    bool orbitTracking,
  ) async {
    try {
      final report = _report;
      if (report != null) {
        await report(clipId, stage, source, entry);
      } else {
        await platform.reportStage(
          clipId,
          stage.wireValue,
          source.name,
          entry.name,
          shareTarget: stage.shareTarget,
          orbitTracking: orbitTracking,
        );
      }
    } catch (_) {
      // Measurement is best-effort and does not change playback state.
    }
  }
}
