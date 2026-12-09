import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rangle_web/models/clip.dart';
import 'package:rangle_web/models/sports_context.dart';
import 'package:rangle_web/sharing/share_clip.dart';
import 'package:rangle_web/sharing/shared_moment_measurement.dart';
import 'package:rangle_web/viewer/replay_camera.dart';
import 'package:rangle_web/viewer/viewer_adapter.dart';
import 'package:rangle_web/widgets/clip_card.dart';

class _ReplayImageFixture implements ReplayShareImage {
  int downloads = 0;
  ShareResult result = ShareResult.shared;
  final shared = <Uri>[];

  @override
  Future<Uint8List?> previewBytes() async => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGNcHqHCwMDAxAAGAA5RASdXUAjNAAAAAElFTkSuQmCC',
  );

  @override
  bool canShare(String title, Uri link) => true;

  @override
  Future<ShareResult> share(String title, Uri link) async {
    shared.add(link);
    return result;
  }

  @override
  void download() => downloads++;
}

class HandoffViewer extends ViewerAdapter {
  HandoffViewer({
    this.scene = false,
    this.focusAvailable = false,
    bool loading = false,
    Duration position = Duration.zero,
    bool playing = false,
  }) : _value = ViewerValue(
         status: scene || loading ? ViewerStatus.loading : ViewerStatus.ready,
         position: position,
         duration: const Duration(milliseconds: 800),
         playing: playing,
       );
  final bool scene;
  final bool focusAvailable;
  ViewerValue _value;
  PreviewSceneMapping? mapping;
  (Duration?, double?)? replayStartup;
  final requests = <PlaybackState>[];
  final completions = <Completer<bool>>[];
  final drawn = <int>[];
  final orbitDirections = <ViewerOrbitDirection>[];
  final dragOrbits = <Offset>[];
  final focusActions = <bool>[];
  bool disposed = false, paused = false;
  bool reportedSharedView = false;
  bool orbitTrackingAvailable = false;
  bool _orbited = false;
  PausedReplayProgress? _pausedReplay;
  bool _ballFocusAvailable = false;
  bool? _ballReplayFocused;
  PlaybackState? captureOverride;
  int shareCaptures = 0;
  bool imageExportAvailable = false;
  final imageCaptures = <PlaybackState>[];
  final replayImage = _ReplayImageFixture();
  int frames = 20;
  @override
  ViewerValue get value => _value;
  @override
  bool get sharedViewDrawn => reportedSharedView;
  @override
  bool get supportsReplayImage => imageExportAvailable;
  @override
  Future<ReplayShareImage?> captureReplayImage(PlaybackState expected) async {
    imageCaptures.add(expected);
    return replayImage;
  }

  @override
  bool get tracksOrbit => orbitTrackingAvailable;
  @override
  bool get hasOrbited => _orbited;
  @override
  PausedReplayProgress? get pausedReplayProgress => _pausedReplay;

  void emitPausedReplay(PausedReplayProgress value) {
    _pausedReplay = value;
    notifyListeners();
  }

  void emitOrbit() {
    _orbited = true;
    notifyListeners();
  }

  @override
  Future<void> initialize() async {}
  @override
  bool get supportsKeyboardOrbit => scene;
  @override
  void orbitWithKeyboard(ViewerOrbitDirection direction) =>
      orbitDirections.add(direction);
  @override
  void orbitFromDrag(Offset delta) => dragOrbits.add(delta);
  @override
  bool get supportsReplayFocus => focusAvailable || _ballFocusAvailable;
  @override
  void setReplayFocus(bool focused) => focusActions.add(focused);
  @override
  bool? get ballReplayFocused => _ballReplayFocused;
  void emitBallFocus({required bool available, bool focused = false}) {
    _ballFocusAvailable = available;
    _ballReplayFocused = focused;
    notifyListeners();
  }

  @override
  Future<PlaybackState> capturePlayback() async =>
      captureOverride ?? await super.capturePlayback();
  @override
  Future<PlaybackState> captureSharePlayback() {
    shareCaptures++;
    return capturePlayback();
  }

  @override
  void configureContinuity(Uri preview, PreviewSceneMapping? declared) =>
      mapping = declared;
  @override
  void configureReplayStartup(Duration? position, double? previewFrameRate) =>
      replayStartup = (position, previewFrameRate);
  ViewerTimeline get timeline =>
      ViewerTimeline(frameCount: frames, frameRate: 25, mapping: mapping);
  void prepared() {
    _value = ViewerValue(prepared: true, timeline: timeline);
    notifyListeners();
  }

  void emit(Duration position, bool playing) {
    _value = ViewerValue(
      status: ViewerStatus.ready,
      position: position,
      playing: playing,
      duration: scene
          ? const Duration(milliseconds: 760)
          : const Duration(milliseconds: 800),
      prepared: scene,
      canPlay: !scene || frames > 1,
      timeline: scene ? timeline : null,
    );
    notifyListeners();
  }

  @override
  Future<bool> restorePlayback(PlaybackState state) {
    requests.add(state);
    final completion = Completer<bool>();
    completions.add(completion);
    return completion.future;
  }

  void complete([int? index]) {
    final target = index ?? requests.length - 1;
    final request = requests[target];
    if (scene) drawn.add(timeline.frameAt(request.position));
    emit(request.position, request.playing);
    completions[target].complete(true);
  }

  void fail() {
    _value = const ViewerValue(status: ViewerStatus.error);
    notifyListeners();
  }

  @override
  Future<void> togglePlayback() async => emit(value.position, !value.playing);
  @override
  Future<void> seek(Duration position) async => emit(position, value.playing);
  @override
  Future<void> toggleMute() async {}
  @override
  Future<void> pause() async {
    paused = true;
  }

  @override
  Future<void> resume() async {
    paused = false;
  }

  @override
  Widget buildView() => ColoredBox(
    key: Key(scene ? 'handoff-scene' : 'handoff-video'),
    color: Colors.black,
  );
  @override
  void dispose() {
    disposed = true;
    for (final completion in completions) {
      if (!completion.isCompleted) completion.complete(false);
    }
    super.dispose();
  }
}

Clip clip({
  String id = 'game',
  String revision = 'r1',
  String? replayViewRevision,
  FeaturedReplay? featuredReplay,
  double? previewFrameRate,
  PreviewSceneMapping? mapping = const PreviewSceneMapping(),
  SportsContext? context,
  Uri? eventHighlightsUrl,
  bool published = false,
}) => Clip(
  id: id,
  revision: revision,
  replayViewRevision: replayViewRevision,
  featuredReplay: featuredReplay,
  previewFrameRate: previewFrameRate,
  title: 'バスケットボール',
  sport: 'バスケットボール',
  description: '',
  previewUrl: Uri.parse('https://example.test/$id/$revision/preview.webm'),
  sceneUrl: Uri.parse('https://example.test/$id/$revision/scene.json'),
  manifestUrl: published
      ? Uri.parse('https://example.test/manifests/$id/$revision.json')
      : null,
  codec: published ? 'rangle-temporal-rgs1' : null,
  playbackMapping: mapping,
  context: context,
  eventHighlightsUrl: eventHighlightsUrl,
);

Future<void> mount(
  WidgetTester tester,
  Clip source,
  List<HandoffViewer> videos,
  List<HandoffViewer> scenes, {
  bool active = true,
  bool initialFreeView = false,
  bool focusAvailable = false,
  bool videoLoading = false,
  Duration? initialPosition,
  SharedReplayView? initialReplayView,
  bool initialEventReplay = false,
  ImageProvider? initialSharedPoster,
  SharedMomentMeasurement? sharedMoment,
  ValueChanged<bool>? changed,
  bool Function(Uri)? openEventPage,
  ValueChanged<Uri>? openEventList,
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Scaffold(
        body: ClipCard(
          key: const ValueKey('active-slot'),
          clip: source,
          active: active,
          initialFreeView: initialFreeView,
          initialPosition: initialPosition,
          initialReplayView: initialReplayView,
          initialEventReplay: initialEventReplay,
          initialSharedPoster: initialSharedPoster,
          sharedMoment: sharedMoment,
          openEventPage: openEventPage ?? (_) => false,
          openEventList: openEventList ?? (_) {},
          viewerFactory: (_) {
            final viewer = HandoffViewer(
              loading: videoLoading,
              position: const Duration(milliseconds: 560),
            );
            videos.add(viewer);
            return viewer;
          },
          sceneFactory: (_) {
            final viewer = HandoffViewer(
              scene: true,
              focusAvailable: focusAvailable,
            );
            scenes.add(viewer);
            return viewer;
          },
          onFreeViewChanged: changed ?? (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  test(
    'camera share parameters round-trip only with a single valid timestamp',
    () {
      final camera = ReplayCamera.fromValues([
        -.125,
        .5,
        -1,
        0,
        .25,
        .125,
        0,
        -1,
        0,
        1.625,
      ])!;
      final base = Uri.parse('https://rangle.test/demo/');
      final view = SharedReplayView('r1', camera);
      final url = clipLink(
        base,
        'game',
        position: Duration.zero,
        fromShare: true,
        view: view,
      );
      final parsed = parseSharedReplayView(url)!;
      expect(parsed.camera.values, camera.values);
      expect(parsed.revision, 'r1');
      expect(parseSharedPosition(url), Duration.zero);
      expect(
        parseSharedReplayView(
          url.replace(query: '${url.query}&view=${view.toParameter()}'),
        ),
        isNull,
      );
      expect(
        parseSharedReplayView(
          base.replace(
            queryParameters: {'clip': 'game', 'view': view.toParameter()},
          ),
        ),
        isNull,
      );
      expect(ReplayCamera.fromValues([0, 0, 0, 0, 0, 0, 0, 1, 0, 1]), isNull);
    },
  );

  testWidgets('an exact shared poster opens the angle while video is loading', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const when = Duration(milliseconds: 560);
    final view = SharedReplayView(
      'r1',
      ReplayCamera.fromValues([-.25, .25, -1, 0, .25, 0, 0, -1, 0, 1.5])!,
    );
    final poster = MemoryImage(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jfwQAAAAASUVORK5CYII=',
      ),
    );
    final video = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final stages = <SharedMomentStage>[];
    final sharedResults = <(ReplayEntryOutcome, String?)>[];
    final measurement = SharedMomentMeasurement.forLanding(
      clipLink(
        Uri.parse('https://rangle.test/demo/'),
        'game',
        position: when,
        fromShare: true,
        view: view,
      ),
      configuredClips: 'game',
      report: (_, stage, _, _) async => stages.add(stage),
      reportSharedViewEntry: (_, _, _, outcome, bucket) async =>
          sharedResults.add((outcome, bucket)),
    );
    await mount(
      tester,
      clip(published: true, previewFrameRate: 25),
      video,
      scenes,
      videoLoading: true,
      initialPosition: when,
      initialReplayView: view,
      initialSharedPoster: poster,
      sharedMoment: measurement,
      size: const Size(320, 640),
    );
    expect(find.byKey(const Key('shared-arrival-poster')), findsOneWidget);
    expect(scenes, isEmpty);
    expect(stages, isNot(contains(SharedMomentStage.freeViewOpened)));
    measurement!.recordReplayEntry(ReplayEntryOutcome.ready, Duration.zero);
    expect(measurement.canRecordReplayEntry, isFalse);
    expect(sharedResults, isEmpty);
    await tap(tester, 'この角度で見る  0.56秒');
    expect(video.single.value.status, ViewerStatus.loading);
    expect(scenes.single.replayStartup, (when, 25.0));
    scenes.single.prepared();
    await tester.pumpAndSettle();
    final request = scenes.single.requests.single;
    expect(request.position, when);
    expect(request.camera?.values, view.camera.values);
    expect(stages, contains(SharedMomentStage.sharedViewRequested));
    expect(stages, isNot(contains(SharedMomentStage.sharedViewDrawn)));
    expect(sharedResults, isEmpty);
    scenes.single.reportedSharedView = true;
    scenes.single.emitPausedReplay((
      orbited: false,
      motionRequested: false,
      motionDrawn: false,
    ));
    expect(stages, isNot(contains(SharedMomentStage.sharedPausedDrawn)));
    scenes.single.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shared-arrival-poster')), findsNothing);
    expect(stages, contains(SharedMomentStage.sharedViewDrawn));
    expect(stages, contains(SharedMomentStage.sharedPausedDrawn));
    final requested = (
      orbited: true,
      motionRequested: true,
      motionDrawn: false,
    );
    scenes.single.emitPausedReplay(requested);
    scenes.single.emitPausedReplay(requested);
    await tester.pumpAndSettle();
    expect(
      stages.where((stage) => stage == SharedMomentStage.sharedPausedOrbited),
      hasLength(1),
    );
    expect(
      stages.where(
        (stage) => stage == SharedMomentStage.sharedPausedMotionRequested,
      ),
      hasLength(1),
    );
    expect(stages, isNot(contains(SharedMomentStage.sharedPausedMotionDrawn)));
    scenes.single.emitPausedReplay((
      orbited: true,
      motionRequested: true,
      motionDrawn: true,
    ));
    await tester.pumpAndSettle();
    expect(
      stages.where(
        (stage) => stage == SharedMomentStage.sharedPausedMotionDrawn,
      ),
      hasLength(1),
    );
    expect(sharedResults.single.$1, ReplayEntryOutcome.ready);
    expect(sharedResults.single.$2, isNotNull);
    video.single.fail();
    await tester.pumpAndSettle();
    await tap(tester, '動画に戻る');
    expect(video, hasLength(2));
    expect(video.first.disposed, isTrue);
    expect(video.last.requests.single.position, when);
    video.last.complete();
    await tester.pumpAndSettle();
    expect(find.text('動画に戻る'), findsNothing);
    expect(find.text('この角度で見る  0.56秒'), findsOneWidget);
  });

  testWidgets('a featured replay opens its exact frame and can be reopened', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final camera = ReplayCamera.fromValues([
      .5,
      .25,
      -1,
      0,
      .25,
      0,
      0,
      -1,
      0,
      1.45,
    ]);
    final featured = FeaturedReplay(
      position: const Duration(milliseconds: 560),
      label: 'シュートの瞬間',
      camera: camera,
    );
    final video = <HandoffViewer>[], scenes = <HandoffViewer>[];
    await mount(
      tester,
      clip(published: true, previewFrameRate: 25, featuredReplay: featured),
      video,
      scenes,
      size: const Size(320, 640),
    );
    video.single.emit(const Duration(milliseconds: 120), true);
    await tester.pumpAndSettle();
    const label = 'シュートの瞬間を別角度で見る';
    final button = find.widgetWithText(FilledButton, label);
    final featuredFocus = tester.widget<FilledButton>(button).focusNode!;
    featuredFocus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(video.single.value.position, featured.position);
    expect(video.single.value.playing, isFalse);
    expect(scenes.single.replayStartup, (featured.position, 25.0));
    scenes.single.prepared();
    await tester.pumpAndSettle();
    expect(scenes.single.requests.single.position, featured.position);
    expect(scenes.single.requests.single.playing, isFalse);
    expect(scenes.single.requests.single.camera, same(camera));
    scenes.single.complete();
    await tester.pumpAndSettle();
    expect(scenes.single.drawn, [14]);
    expect(find.text(label), findsNothing);
    final returnButton = find.widgetWithText(TextButton, '動画に戻る');
    expect(
      tester.widget<TextButton>(returnButton).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(video.single.requests.single.position, featured.position);
    video.single.complete();
    await tester.pumpAndSettle();
    expect(find.text(label), findsOneWidget);
    expect(featuredFocus.hasPrimaryFocus, isTrue);
    video.single.emit(const Duration(milliseconds: 240), false);
    final hold = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('immersive-hold-area'))),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(scenes, hasLength(2));
    expect(scenes.first.disposed, isTrue);
    scenes.last.prepared();
    await tester.pumpAndSettle();
    expect(scenes.last.requests.single.position, featured.position);
    expect(scenes.last.requests.single.camera, same(camera));
    await hold.up();
    await tester.pumpAndSettle();
    expect(scenes.last.disposed, isTrue);
  });

  testWidgets('a shared moment takes priority over the featured replay', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final video = <HandoffViewer>[], scenes = <HandoffViewer>[];
    const shared = Duration(milliseconds: 240);
    await mount(
      tester,
      clip(
        published: true,
        previewFrameRate: 25,
        featuredReplay: const FeaturedReplay(
          position: Duration(milliseconds: 560),
          label: 'シュートの瞬間',
        ),
      ),
      video,
      scenes,
      initialPosition: shared,
    );
    expect(find.text('シュートの瞬間を別角度で見る'), findsNothing);
    expect(find.text('この瞬間を別角度で見る  0.24秒'), findsOneWidget);
  });

  testWidgets(
    'a featured event poster opens its moment before the video is ready',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const position = Duration(milliseconds: 560);
      final camera = ReplayCamera.fromValues([
        .5,
        .25,
        -1,
        0,
        .25,
        0,
        0,
        -1,
        0,
        1.45,
      ]);
      final video = <HandoffViewer>[], scenes = <HandoffViewer>[];
      final entries = <(SharePilotSource, SharePilotEntry)>[];
      final measurement = SharedMomentMeasurement.forLanding(
        Uri.parse(
          'https://rangle.test/demo/?clip=game&via=event&channel=qr&t=560',
        ),
        configuredClips: 'game',
        report: (_, stage, source, entry) async {
          if (stage == SharedMomentStage.freeViewOpened) {
            entries.add((source, entry));
          }
        },
      );
      await mount(
        tester,
        clip(
          published: true,
          previewFrameRate: 25,
          featuredReplay: FeaturedReplay(
            position: position,
            label: 'シュートの瞬間',
            camera: camera,
          ),
        ),
        video,
        scenes,
        sharedMoment: measurement,
        videoLoading: true,
        initialPosition: position,
        initialEventReplay: true,
        initialSharedPoster: MemoryImage(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jfwQAAAAASUVORK5CYII=',
          ),
        ),
      );
      expect(find.byKey(const Key('shared-arrival-poster')), findsOneWidget);
      await tap(tester, 'この瞬間を別角度で見る  0.56秒');
      expect(video.single.value.status, ViewerStatus.loading);
      scenes.single.prepared();
      await tester.pumpAndSettle();
      final request = scenes.single.requests.single;
      expect(request.position, position);
      expect(request.camera, same(camera));
      scenes.single.reportedSharedView = true;
      scenes.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.drawn, [14]);
      expect(entries, [(SharePilotSource.event, SharePilotEntry.moment)]);
    },
  );

  testWidgets('event replay counts a paused display and its actions once', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final video = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final stages = <SharedMomentStage>[];
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=game&via=event&channel=qr'),
      configuredClips: 'game',
      report: (_, stage, source, entry) async {
        expect(source, SharePilotSource.event);
        expect(entry, SharePilotEntry.clip);
        stages.add(stage);
      },
    )!;
    await mount(
      tester,
      clip(published: true, previewFrameRate: 25),
      video,
      scenes,
      sharedMoment: measurement,
    );
    await tester.longPress(find.byKey(const Key('immersive-hold-area')));
    await tester.pumpAndSettle();
    final scene = scenes.single;
    scene.prepared();
    await tester.pumpAndSettle();
    scene.emitPausedReplay((
      orbited: false,
      motionRequested: false,
      motionDrawn: false,
    ));
    expect(stages, [SharedMomentStage.opened]);
    scene.complete();
    await tester.pumpAndSettle();
    expect(stages, [
      SharedMomentStage.opened,
      SharedMomentStage.freeViewOpened,
      SharedMomentStage.replayPausedDrawn,
    ]);
    final requested = (
      orbited: true,
      motionRequested: true,
      motionDrawn: false,
    );
    scene.emitPausedReplay(requested);
    scene.emitPausedReplay(requested);
    await tester.pumpAndSettle();
    expect(stages, contains(SharedMomentStage.replayPausedOrbited));
    expect(
      stages.where(
        (stage) => stage == SharedMomentStage.replayPausedMotionRequested,
      ),
      hasLength(1),
    );
    expect(stages, isNot(contains(SharedMomentStage.replayPausedMotionDrawn)));
    scene.emitPausedReplay((
      orbited: true,
      motionRequested: true,
      motionDrawn: true,
    ));
    await tester.pumpAndSettle();
    expect(stages, [
      SharedMomentStage.opened,
      SharedMomentStage.freeViewOpened,
      SharedMomentStage.replayPausedDrawn,
      SharedMomentStage.replayPausedOrbited,
      SharedMomentStage.replayPausedMotionRequested,
      SharedMomentStage.replayPausedMotionDrawn,
    ]);
  });

  testWidgets('a fallback view does not count as drawing a shared angle', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const when = Duration(milliseconds: 560);
    final view = SharedReplayView(
      'r1',
      ReplayCamera.fromValues([-.25, .25, -1, 0, .25, 0, 0, -1, 0, 1.5])!,
    );
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final ordinary = <ReplayEntryOutcome>[];
    final shared = <(ReplayEntryOutcome, String?)>[];
    final measurement = SharedMomentMeasurement.forLanding(
      clipLink(
        Uri.parse('https://rangle.test/demo/'),
        'game',
        position: when,
        fromShare: true,
        view: view,
      ),
      configuredClips: 'game',
      reportReplayEntry: (_, _, _, outcome, _) async => ordinary.add(outcome),
      reportSharedViewEntry: (_, _, _, outcome, wait) async =>
          shared.add((outcome, wait)),
    );
    await mount(
      tester,
      clip(published: true),
      videos,
      scenes,
      initialPosition: when,
      initialReplayView: view,
      sharedMoment: measurement,
    );
    videos.single.complete();
    await tester.pumpAndSettle();
    await tap(tester, 'この角度で見る  0.56秒');
    scenes.single.prepared();
    await tester.pumpAndSettle();
    scenes.single.complete();
    await tester.pumpAndSettle();
    expect(ordinary, [ReplayEntryOutcome.ready]);
    expect(shared, [(ReplayEntryOutcome.failed, null)]);
  });

  testWidgets(
    'the shared angle survives a preview revision and can be reopened after scrubbing',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final video = <HandoffViewer>[], scenes = <HandoffViewer>[];
      final incoming = ReplayCamera.fromValues([
        -.25,
        .25,
        -1,
        0,
        .25,
        0,
        0,
        -1,
        0,
        1.5,
      ])!;
      final outgoing = ReplayCamera.fromValues([
        .5,
        .25,
        -1,
        0,
        .25,
        0,
        0,
        -1,
        0,
        1.75,
      ])!;
      const when = Duration(milliseconds: 560);
      const action = 'この角度で見る  0.56秒';
      final stages = <SharedMomentStage>[];
      final replayResults = <ReplayEntryOutcome>[];
      final angle = SharedReplayView('r1', incoming);
      final measurement = SharedMomentMeasurement.forLanding(
        clipLink(
          Uri.parse('https://rangle.test/demo/'),
          'game',
          position: when,
          fromShare: true,
          view: angle,
        ),
        configuredClips: 'game',
        report: (_, stage, _, entry) async {
          expect(entry, SharePilotEntry.angle);
          stages.add(stage);
        },
        reportReplayEntry: (id, source, entry, outcome, waitBucket) async {
          expect(id, 'game');
          expect(source, SharePilotSource.share);
          expect(entry, SharePilotEntry.angle);
          expect(waitBucket, isNotNull);
          replayResults.add(outcome);
        },
      );
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await mount(
        tester,
        clip(published: true, revision: 'r2', replayViewRevision: 'r1'),
        video,
        scenes,
        initialPosition: when,
        initialReplayView: angle,
        sharedMoment: measurement,
        size: const Size(320, 640),
      );
      video.single.complete();
      await tester.pumpAndSettle();
      expect(scenes, isEmpty);
      await video.single.seek(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text(action), findsOneWidget);
      expect(find.text('自由視点で見る'), findsOneWidget);
      final linkedFocus = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, action))
          .focusNode!;
      linkedFocus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(video.single.value.position, when);
      expect(video.single.value.playing, isFalse);
      final scene = scenes.single..prepared();
      await tester.pumpAndSettle();
      expect(scene.requests.single.position, when);
      expect(scene.requests.single.camera, incoming);
      expect(stages, [
        SharedMomentStage.opened,
        SharedMomentStage.sharedViewRequested,
      ]);
      expect(replayResults, isEmpty);
      scene.reportedSharedView = true;
      scene.complete();
      await tester.pumpAndSettle();
      expect(replayResults, [ReplayEntryOutcome.ready]);
      expect(stages, [
        SharedMomentStage.opened,
        SharedMomentStage.sharedViewRequested,
        SharedMomentStage.freeViewOpened,
        SharedMomentStage.sharedViewDrawn,
      ]);
      scene.captureOverride = PlaybackState(when, false, camera: outgoing);
      await tester.tap(find.byTooltip('角度を共有'));
      await tester.pumpAndSettle();
      final copy = find.widgetWithText(FilledButton, 'リンクをコピー');
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(parseSharedPosition(Uri.parse(copied!)), when);
      expect(parseSharedReplayView(Uri.parse(copied!))!.revision, 'r1');
      expect(stages.where((stage) => stage.shareTarget != null), [
        SharedMomentStage.angleLinkCopied,
      ]);
      expect(
        parseSharedReplayView(Uri.parse(copied!))!.camera.values,
        outgoing.values,
      );
      await tester.ensureVisible(find.text('この瞬間'));
      await tap(tester, 'この瞬間');
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(parseSharedPosition(Uri.parse(copied!)), when);
      expect(parseSharedReplayView(Uri.parse(copied!)), isNull);
      await tester.ensureVisible(find.text('動画の先頭'));
      await tap(tester, '動画の先頭');
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(Uri.parse(copied!).queryParameters, {'clip': 'game'});
      expect(stages.where((stage) => stage.shareTarget != null), [
        SharedMomentStage.angleLinkCopied,
      ]);

      await tester.tap(find.byTooltip('閉じる'));
      await tester.pumpAndSettle();
      await tap(tester, '動画に戻る');
      video.single.complete();
      await tester.pumpAndSettle();
      expect(find.text(action), findsOneWidget);
      await tap(tester, action);
      await tester.pumpAndSettle();
      expect(scene.requests.last.position, when);
      expect(scene.requests.last.camera, incoming);
      expect(
        stages.where((stage) => stage == SharedMomentStage.sharedViewRequested),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'a moment-only link returns to its exact shared time after scrubbing',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      const time = Duration(milliseconds: 561);
      const action = 'この瞬間を別角度で見る  0.561秒';
      final stages = <SharedMomentStage>[];
      final measurement = SharedMomentMeasurement.forLanding(
        Uri.parse('https://rangle.test/demo/?clip=game&t=561&via=share'),
        configuredClips: 'game',
        report: (_, stage, _, entry) async {
          expect(entry, SharePilotEntry.moment);
          stages.add(stage);
        },
      );
      await mount(
        tester,
        clip(published: true),
        videos,
        scenes,
        initialPosition: time,
        sharedMoment: measurement,
        size: const Size(320, 640),
      );
      final video = videos.single..complete();
      await tester.pumpAndSettle();
      await video.seek(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('自由視点で見る'), findsOneWidget);
      await tap(tester, action);
      final scene = scenes.single..prepared();
      await tester.pumpAndSettle();
      expect(video.value.position, time);
      expect(scene.requests.single.position, const Duration(milliseconds: 560));
      expect(scene.requests.single.camera, isNull);
      scene.complete();
      await tester.pumpAndSettle();
      expect(stages, [
        SharedMomentStage.opened,
        SharedMomentStage.freeViewOpened,
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  test('shared moment measurement is opt-in for one exact marked link', () {
    SharedMomentMeasurement? measurement(
      String query, [
      String clips = 'game',
    ]) => SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?$query'),
      configuredClips: clips,
    );
    const exact = 'clip=game&t=560&via=share';
    expect(measurement(exact)?.clipId, 'game');
    expect(measurement(exact)?.source, SharePilotSource.share);
    const organizer = 'clip=game&via=event';
    expect(measurement(organizer)?.source, SharePilotSource.event);
    expect(measurement('$organizer&t=560')?.source, SharePilotSource.event);
    expect(measurement('$organizer&t=bad'), isNull);
    expect(measurement('$organizer&via=share'), isNull);
    expect(measurement('$organizer&publisher=1'), isNull);
    expect(measurement(exact, ''), isNull);
    expect(measurement(exact, 'another'), isNull);
    expect(measurement('clip=game&t=560'), isNull);
    expect(measurement('clip=game&via=share'), isNull);
    expect(measurement('$exact&via=share'), isNull);
    expect(measurement('$exact&clip=game'), isNull);
    expect(measurement('$exact&live=another'), isNull);
  });

  testWidgets('shared moment distinguishes playback from aligned 3D drawing', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final stages = <SharedMomentStage>[];
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=game&t=560&via=share'),
      configuredClips: 'game',
      report: (clipId, stage, source, entry) async {
        expect(clipId, 'game');
        expect(source, SharePilotSource.share);
        expect(entry, SharePilotEntry.moment);
        stages.add(stage);
      },
    );
    const position = Duration(milliseconds: 560);
    await mount(
      tester,
      clip(),
      videos,
      scenes,
      initialPosition: position,
      sharedMoment: measurement,
      focusAvailable: true,
    );
    final video = videos.single..complete();
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened]);
    await video.togglePlayback();
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened]);
    video.emit(const Duration(milliseconds: 600), true);
    video.emit(const Duration(milliseconds: 640), true);
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened, SharedMomentStage.videoPlaying]);
    await tap(tester, '自由視点で見る');
    final scene = scenes.single
      ..orbitTrackingAvailable = true
      ..prepared();
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened, SharedMomentStage.videoPlaying]);
    scene.complete();
    await tester.pumpAndSettle();
    expect(scene.drawn, [16]);
    const viewed = [
      SharedMomentStage.opened,
      SharedMomentStage.videoPlaying,
      SharedMomentStage.freeViewOpened,
    ];
    expect(stages, viewed);
    measurement!.record(SharedMomentStage.freeViewOpened);
    expect(stages, viewed);
    expect(find.text('ドラッグで角度を変える'), findsOneWidget);
    expect(find.text('プレーに寄る'), findsOneWidget);
    scene.emitOrbit();
    await tester.pumpAndSettle();
    expect(stages, [...viewed, SharedMomentStage.freeViewOrbited]);
    expect(find.text('ドラッグで角度を変える'), findsNothing);
    expect(find.text('プレーに寄る'), findsOneWidget);
    scene.emitOrbit();
    await tester.pumpAndSettle();
    expect(stages, [...viewed, SharedMomentStage.freeViewOrbited]);
  });

  testWidgets('a reviewed event link opens its destination and reports once', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final stages = <SharedMomentStage>[];
    final destinations = <Uri>[];
    final destination = Uri.parse('https://organizer.example/cup?day=1');
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=game&t=560&via=share'),
      configuredClips: 'game',
      report: (_, stage, _, _) async => stages.add(stage),
    );
    final visibleLink = find.byKey(const Key('clip-event-link'));
    await mount(
      tester,
      clip(),
      videos,
      scenes,
      sharedMoment: measurement,
      initialPosition: const Duration(milliseconds: 560),
      size: const Size(320, 640),
    );
    expect(visibleLink, findsNothing);
    await mount(
      tester,
      clip(
        context: SportsContext(
          event: SportsEvent(
            entity: const SportsEntity('cup', '大会'),
            kind: 'match',
            informationUrl: destination,
          ),
        ),
      ),
      videos,
      scenes,
      sharedMoment: measurement,
      initialPosition: const Duration(milliseconds: 560),
      openEventPage: (url) {
        destinations.add(url);
        return true;
      },
      size: const Size(320, 640),
    );
    expect(visibleLink, findsOneWidget);
    expect(find.byKey(const Key('clip-event-highlights')), findsNothing);
    expect(find.text('大会案内'), findsOneWidget);
    expect(find.byTooltip('別タブで開く（organizer.example）'), findsOneWidget);
    await tester.tap(visibleLink);
    await tester.tap(visibleLink);
    await tester.pumpAndSettle();
    expect(destinations, [destination, destination]);
    expect(stages, [
      SharedMomentStage.opened,
      SharedMomentStage.eventLinkClicked,
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a QR landing has one first replay action and returns to its event',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      final stages = <SharedMomentStage>[];
      final destinations = <Uri>[];
      final measurement = SharedMomentMeasurement.forLanding(
        Uri.parse('https://rangle.test/demo/?clip=game&via=event&channel=qr'),
        configuredClips: 'game',
        report: (_, stage, _, _) async => stages.add(stage),
      )!;
      const event = SportsContext(
        event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
      );
      await mount(
        tester,
        clip(published: true, context: event),
        videos,
        scenes,
        sharedMoment: measurement,
        openEventList: destinations.add,
        size: const Size(320, 640),
      );
      final first = find.widgetWithText(FilledButton, '別角度で見る');
      expect(first, findsOneWidget);
      expect(find.text('別角度で見る'), findsOneWidget);
      expect(find.text('長押しでも角度を変えられます'), findsOneWidget);
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(find.text('キャンセル'), findsOneWidget);
      final scene = scenes.single..prepared();
      await tester.pumpAndSettle();
      expect(scene.requests.single.position, const Duration(milliseconds: 560));
      scene.complete();
      await tester.pumpAndSettle();
      await tap(tester, '動画に戻る');
      videos.single.complete();
      await tester.pumpAndSettle();
      expect(first, findsNothing);
      expect(find.text('別角度で見る'), findsOneWidget);
      expect(find.byKey(const Key('continue-event-highlights')), findsNothing);
      await tester.tap(find.byKey(const Key('clip-event-highlights')));
      await tester.pumpAndSettle();
      expect(destinations, [Uri.parse('/event/cup?channel=qr')]);
      expect(stages, [
        SharedMomentStage.opened,
        SharedMomentStage.freeViewOpened,
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a shared moment opens other highlights in the same event', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final destinations = <Uri>[];
    final stages = <SharedMomentStage>[];
    final clickCountsBeforeNavigation = <int>[];
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse(
        'https://rangle.test/demo/?clip=game&t=560&via=share&channel=qr',
      ),
      configuredClips: 'game',
      relatedEventId: 'cup',
      report: (_, stage, _, _) async => stages.add(stage),
    )!;
    expect(measurement.eventHighlights('another'), isNull);
    const event = SportsContext(
      event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
    );
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    await mount(
      tester,
      clip(published: true, context: event),
      videos,
      scenes,
      initialPosition: const Duration(milliseconds: 560),
      focusAvailable: true,
      sharedMoment: measurement,
      openEventList: (destination) {
        destinations.add(destination);
        clickCountsBeforeNavigation.add(
          stages
              .where(
                (stage) => stage == SharedMomentStage.relatedHighlightsClicked,
              )
              .length,
        );
      },
      size: const Size(320, 640),
    );
    videos.single.complete();
    await tester.pumpAndSettle();
    final openReplay = find.text('この瞬間を別角度で見る  0.56秒');
    final inlineLink = find.byKey(const Key('clip-event-highlights'));
    final nextButton = find.byKey(const Key('continue-event-highlights'));
    expect(openReplay, findsOneWidget);
    expect(nextButton, findsNothing);
    expect(find.byTooltip('同じ大会のほかの映像を見る'), findsOneWidget);
    await tester.tap(inlineLink);
    await tester.pumpAndSettle();
    final related = Uri.parse('/event/cup?channel=share&after=game');
    expect(destinations, [related]);

    await tester.tap(openReplay);
    await tester.pumpAndSettle();
    final scene = scenes.single..prepared();
    await tester.pumpAndSettle();
    expect(nextButton, findsNothing);
    scene.complete();
    await tester.pumpAndSettle();
    expect(nextButton.hitTestable(), findsOneWidget);
    expect(inlineLink, findsNothing);
    expect(find.text('プレーに寄る'), findsOneWidget);
    scene.emitOrbit();
    await tester.pumpAndSettle();
    expect(find.text('ドラッグで角度を変える'), findsNothing);
    await tester.tap(nextButton);
    await tester.tap(nextButton);
    await tester.pumpAndSettle();
    expect(destinations, [related, related, related]);
    expect(clickCountsBeforeNavigation, [0, 1, 1]);

    await tap(tester, '動画に戻る');
    videos.single.complete();
    await tester.pumpAndSettle();
    expect(openReplay, findsOneWidget);
    expect(nextButton.hitTestable(), findsOneWidget);
    expect(inlineLink, findsNothing);

    final hold = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('immersive-hold-area'))),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    scene.complete();
    await tester.pumpAndSettle();
    expect(find.text('動画に戻る'), findsOneWidget);
    expect(nextButton, findsNothing);
    await hold.up();
    await tester.pumpAndSettle();
    expect(nextButton.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the active feed clip can open the rest of its tournament', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final destinations = <Uri>[];
    final url = Uri.parse('/event/cup?channel=feed&after=game');
    final source = clip(
      published: true,
      context: const SportsContext(
        event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
      ),
      eventHighlightsUrl: url,
    );
    await mount(
      tester,
      source,
      videos,
      scenes,
      openEventList: destinations.add,
      size: const Size(320, 640),
    );
    final discovery = find.byKey(const Key('clip-event-highlights'));
    expect(discovery.hitTestable(), findsOneWidget);
    expect(find.text('自由視点で見る'), findsOneWidget);
    expect(find.text('次のプレー'), findsNothing);
    await tester.tap(discovery);
    expect(destinations, [url]);
    await mount(tester, source, videos, scenes, active: false);
    expect(discovery, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shared replay offers the next play and keeps the event list', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stages = <SharedMomentStage>[];
    final destinations = <Uri>[];
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    const next = '/demo/?channel=next&clip=assist&start=game&t=1320&via=event';
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse(
        'https://rangle.test/demo/?clip=game&t=560&via=share&channel=qr',
      ),
      configuredClips: 'game',
      relatedEventId: 'cup',
      nextReplay: next,
      nextReplayTitle: '逆サイドへのパス',
      report: (_, stage, _, _) async => stages.add(stage),
    )!;
    expect(measurement.nextReplay('another-event'), isNull);
    const event = SportsContext(
      event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
    );
    await mount(
      tester,
      clip(published: true, context: event),
      videos,
      scenes,
      initialPosition: const Duration(milliseconds: 560),
      sharedMoment: measurement,
      openEventList: destinations.add,
      size: const Size(320, 640),
    );
    videos.single.complete();
    await tester.pumpAndSettle();
    expect(find.text('次のプレー'), findsNothing);
    await tap(tester, 'この瞬間を別角度で見る  0.56秒');
    final scene = scenes.single..prepared();
    await tester.pumpAndSettle();
    scene.complete();
    await tester.pumpAndSettle();
    expect(find.text('逆サイドへのパス').hitTestable(), findsOneWidget);
    await tap(tester, '次のプレー');
    await tap(tester, '次のプレー');
    await tester.tap(find.byKey(const Key('clip-event-highlights')));
    expect(destinations, [
      Uri.parse(next),
      Uri.parse(next),
      Uri.parse('/event/cup?channel=share&after=game'),
    ]);
    expect(
      stages.where((stage) => stage == SharedMomentStage.nextReplayClicked),
      hasLength(1),
    );
    expect(
      stages.where(
        (stage) => stage == SharedMomentStage.relatedHighlightsClicked,
      ),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shared video can continue without entering free view', (
    tester,
  ) async {
    final stages = <SharedMomentStage>[];
    final destinations = <Uri>[];
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    const next = '/demo/?channel=next&clip=assist&start=game&t=1320&via=event';
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=game&t=560&via=share'),
      configuredClips: 'game',
      relatedEventId: 'cup',
      nextReplay: next,
      nextReplayTitle: 'ゴール下で待っていた選手へつないだパス',
      report: (_, stage, _, _) async => stages.add(stage),
    )!;
    const event = SportsContext(
      event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
    );
    await mount(
      tester,
      clip(published: true, context: event),
      videos,
      scenes,
      initialPosition: const Duration(milliseconds: 560),
      sharedMoment: measurement,
      openEventList: destinations.add,
      size: const Size(320, 640),
    );
    final video = videos.single..complete();
    await tester.pumpAndSettle();
    expect(find.text('次のプレー'), findsNothing);
    video.emit(const Duration(milliseconds: 620), false);
    await tester.pumpAndSettle();
    expect(find.text('次のプレー'), findsNothing);
    video.emit(const Duration(milliseconds: 620), true);
    video.emit(const Duration(milliseconds: 660), true);
    await tester.pumpAndSettle();
    expect(stages, contains(SharedMomentStage.videoPlaying));
    final followup = find.text('ゴール下で待っていた選手へつないだパス');
    expect(followup.hitTestable(), findsOneWidget);
    expect(find.text('この瞬間を別角度で見る  0.56秒'), findsOneWidget);
    await tester.tap(followup);
    expect(destinations, [Uri.parse(next)]);
    expect(stages, contains(SharedMomentStage.nextReplayClicked));
    expect(scenes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('QR replays can continue while still in ordinary video', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stages = <SharedMomentStage>[];
    final destinations = <Uri>[];
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    const next = '/demo/?channel=next&clip=assist&start=game&t=1320&via=event';
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=game&via=event&channel=qr'),
      configuredClips: 'game',
      relatedEventId: 'cup',
      nextReplay: next,
      replayProgress: '1/3',
      report: (_, stage, _, _) async => stages.add(stage),
    )!;
    const event = SportsContext(
      event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
    );
    await mount(
      tester,
      clip(published: true, context: event),
      videos,
      scenes,
      sharedMoment: measurement,
      openEventList: destinations.add,
      size: const Size(320, 640),
    );
    await tester.pumpAndSettle();
    expect(find.text('3本中1本目'), findsOneWidget);
    await tap(tester, '次のプレー');
    expect(destinations, [Uri.parse(next)]);
    expect(stages, contains(SharedMomentStage.nextReplayClicked));
    expect(scenes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the last replay returns to the tournament instead of repeating', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final destinations = <Uri>[];
    final stages = <SharedMomentStage>[];
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final link = Uri.parse(
      'https://rangle.test/demo/?clip=game&via=event&channel=next&start=assist',
    );
    final measurement = SharedMomentMeasurement.forLanding(
      link,
      configuredClips: 'game',
      relatedEventId: 'cup',
      replayProgress: '3/3',
      report: (_, stage, _, _) async => stages.add(stage),
    )!;
    const event = SportsContext(
      event: SportsEvent(entity: SportsEntity('cup', '大会'), kind: 'match'),
    );
    await mount(
      tester,
      clip(published: true, context: event),
      videos,
      scenes,
      sharedMoment: measurement,
      openEventList: destinations.add,
      size: const Size(320, 640),
    );
    await tester.pumpAndSettle();
    expect(find.text('3本中3本目'), findsOneWidget);
    expect(find.text('次のプレー'), findsNothing);
    await tap(tester, '大会の映像に戻る');
    expect(destinations, [Uri.parse('/event/cup?channel=share&after=game')]);
    expect(stages, isNot(contains(SharedMomentStage.nextReplayClicked)));
    expect(tester.takeException(), isNull);
    for (final invalid in ['1/3', '2/3', '4/3', '3/3/1', '03/03']) {
      final result = SharedMomentMeasurement.forLanding(
        link,
        configuredClips: 'game',
        relatedEventId: 'cup',
        replayProgress: invalid,
      )!;
      expect(result.eventReplayProgress('cup'), isNull);
    }
    expect(measurement.eventReplayProgress('other'), isNull);
  });

  test(
    'next play metadata is restricted to another clip on the event route',
    () {
      final current = Uri.parse(
        'https://rangle.test/demo/?clip=game&t=560&via=share',
      );
      for (final value in [
        '//elsewhere.test/demo/?clip=assist&channel=next&via=event',
        '/demo/?clip=game&channel=next&via=event',
        '/demo/?clip=assist&clip=other&channel=next&via=event',
        '/demo/?clip=assist&channel=next&via=event&t=-1',
        '/demo/?clip=assist&channel=next&via=event&start=assist',
        '/demo/?clip=assist&channel=next&via=event&start=game&start=other',
      ]) {
        final measurement = SharedMomentMeasurement.forLanding(
          current,
          configuredClips: 'game',
          relatedEventId: 'cup',
          nextReplay: value,
        )!;
        expect(measurement.nextReplay('cup'), isNull);
      }
      final next = SharedMomentMeasurement.forLanding(
        Uri.parse(
          'https://rangle.test/demo/?clip=assist&t=1320&via=event&channel=next',
        ),
        configuredClips: 'assist',
      )!;
      expect(
        next.eventHighlights('cup'),
        Uri.parse('/event/cup?channel=share&after=assist'),
      );
      for (final poster in [
        '/demo/share/assist/r1-1320ms.jpg',
        '/demo/share/game/r1.jpg',
        '//elsewhere.test/demo/share/assist/r1.jpg',
        '/demo/share/assist/r1.jpg?variant=1',
        '/demo/share/assist/../r1.jpg',
      ]) {
        final next = SharedMomentMeasurement.forLanding(
          current,
          configuredClips: 'game',
          relatedEventId: 'cup',
          nextReplay: '/demo/?clip=assist&channel=next&via=event',
          nextReplayTitle: ' 逆サイドへのパス ',
          nextReplayPoster: poster,
        )!.nextReplay('cup')!;
        expect(next.title, '逆サイドへのパス');
        expect(
          next.poster,
          poster == '/demo/share/assist/r1-1320ms.jpg'
              ? Uri.parse(poster)
              : null,
        );
      }
    },
  );

  testWidgets('generated scene-only results do not report a share landing', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stages = <SharedMomentStage>[];
    const id = 'generated-abcdef0123456789abcdef0123456789';
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=$id&t=560&via=share'),
      configuredClips: id,
      report: (_, stage, _, _) async => stages.add(stage),
    );
    final scenes = <HandoffViewer>[];
    await mount(
      tester,
      Clip(
        id: id,
        revision: 'r1',
        title: '生成映像',
        sport: 'バスケットボール',
        description: '',
        sceneUrl: Uri.parse('https://rangle.test/reconstruction.json'),
      ),
      <HandoffViewer>[],
      scenes,
      initialFreeView: true,
      initialPosition: const Duration(milliseconds: 560),
      sharedMoment: measurement,
    );
    scenes.single.emit(Duration.zero, false);
    await tester.pumpAndSettle();
    expect(stages, isEmpty);
  });

  testWidgets('keyboard focus follows free view, cancellation and return', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    await mount(tester, clip(), videos, scenes);

    FocusNode control(String label) => tester
        .widget<TextButton>(find.widgetWithText(TextButton, label))
        .focusNode!;
    Future<void> activate() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    control('自由視点で見る').requestFocus();
    await tester.pumpAndSettle();
    await activate();
    expect(control('キャンセル').hasPrimaryFocus, isTrue);
    await activate();
    expect(control('自由視点で見る').hasPrimaryFocus, isTrue);

    await activate();
    final scene = scenes.last..prepared();
    await tester.pumpAndSettle();
    expect(scene.requests.single.position, const Duration(milliseconds: 560));
    expect(scene.requests.single.playing, isFalse);
    scene.complete();
    await tester.pumpAndSettle();
    expect(control('動画に戻る').hasPrimaryFocus, isTrue);

    final cameraFocus = tester
        .widget<Focus>(find.byKey(const Key('media-playback')))
        .focusNode!;
    for (var tab = 0; tab < 16 && !cameraFocus.hasPrimaryFocus; tab++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(cameraFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(scene.orbitDirections, [
      ViewerOrbitDirection.left,
      ViewerOrbitDirection.up,
    ]);
    expect(scene.value.position, const Duration(milliseconds: 560));
    expect(scene.value.playing, isFalse);

    control('動画に戻る').requestFocus();
    await tester.pumpAndSettle();
    await activate();
    expect(
      videos.single.requests.single.position,
      const Duration(milliseconds: 560),
    );
    videos.single.complete();
    await tester.pumpAndSettle();
    expect(control('自由視点で見る').hasPrimaryFocus, isTrue);
  });

  testWidgets('one held gesture orbits only after the sampled frame is drawn', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    await mount(tester, clip(), videos, scenes);
    final area = find.byKey(const Key('immersive-hold-area'));
    final gesture = await tester.startGesture(tester.getCenter(area));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    final scene = scenes.single..prepared();
    await tester.pumpAndSettle();

    await gesture.moveBy(const Offset(32, -8));
    await tester.pump();
    expect(scene.dragOrbits, isEmpty);
    expect(scene.requests.single.position, const Duration(milliseconds: 560));
    expect(scene.requests.single.playing, isFalse);

    scene.complete();
    await tester.pumpAndSettle();
    expect(scene.drawn, [14]);
    expect(scene.dragOrbits, [const Offset(32, -8)]);
    expect(scene.value.playing, isFalse);
    expect(find.text('動画に戻る'), findsOneWidget);

    await gesture.moveBy(const Offset(12, 1));
    await gesture.moveBy(const Offset(18, -4));
    expect(scene.dragOrbits, hasLength(1));
    await tester.pump();
    expect(scene.dragOrbits, [const Offset(32, -8), const Offset(30, -3)]);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(area, findsNothing);
    expect(find.text('動画に戻る'), findsOneWidget);
  });

  testWidgets(
    'authored focus controls preserve the frozen frame at phone width',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      await mount(
        tester,
        clip(),
        videos,
        scenes,
        focusAvailable: true,
        size: const Size(320, 640),
      );
      expect(find.text('プレーに寄る'), findsNothing);
      await tap(tester, '自由視点で見る');
      final scene = scenes.single..prepared();
      await tester.pumpAndSettle();
      expect(find.text('プレーに寄る'), findsNothing);
      scene.complete();
      await tester.pumpAndSettle();
      await tap(tester, 'プレーに寄る');
      await tap(tester, '元の画角に戻す');
      expect(scene.focusActions, [true, false]);
      expect(scene.drawn, [14]);
      expect(scene.value.playing, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one share button saves the replay angle with or without ball focus',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await mount(
        tester,
        clip(published: true),
        videos,
        scenes,
        size: const Size(320, 640),
      );
      await tap(tester, '自由視点で見る');
      final scene = scenes.single
        ..imageExportAvailable = true
        ..prepared();
      await tester.pumpAndSettle();
      scene.complete();
      await tester.pumpAndSettle();

      final shareAngle = find.byTooltip('角度を共有');
      expect(shareAngle.hitTestable(), findsOneWidget);
      expect(find.byTooltip('共有'), findsNothing);
      expect(find.text('ボールに寄る'), findsNothing);
      scene.emitOrbit();
      await tester.pumpAndSettle();
      final camera = ReplayCamera.fromValues([
        .5,
        .25,
        -1,
        0,
        .25,
        0,
        0,
        -1,
        0,
        1.65,
      ])!;
      scene.captureOverride = PlaybackState(
        scene.value.position,
        false,
        camera: camera,
      );
      await tester.tap(shareAngle);
      await tester.pumpAndSettle();
      final preview = find.bySemanticsLabel('共有する画角のプレビュー');
      expect(preview, findsOneWidget);
      expect(scene.imageCaptures.single, same(scene.captureOverride));
      final copy = find.widgetWithText(FilledButton, 'リンクをコピー');
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      final link = Uri.parse(copied!);
      expect(parseSharedPosition(link), const Duration(milliseconds: 560));
      expect(
        parseSharedReplayView(link)?.toParameter(),
        SharedReplayView('r1', camera).toParameter(),
      );
      expect(scene.shareCaptures, 1);
      final copyMessage = find.widgetWithText(TextButton, 'メッセージとリンクをコピー');
      await tester.ensureVisible(copyMessage);
      await tester.tap(copyMessage);
      await tester.pumpAndSettle();
      expect(copied, 'この角度から見て。0.56秒のところ。\n$link');
      final discovery = find.widgetWithText(TextField, '見どころを一言（任意）');
      await tester.ensureVisible(discovery);
      await tester.enterText(discovery, '  奥の二人の目配せ  ');
      await tester.ensureVisible(copyMessage);
      await tester.tap(copyMessage);
      await tester.pumpAndSettle();
      final annotated = Uri.parse(copied!.split('\n').last);
      expect(
        annotated.replace(
          queryParameters: Map.of(annotated.queryParameters)..remove('note'),
        ),
        link,
      );
      expect(parseSharedDiscovery(annotated), '奥の二人の目配せ');
      expect(copied!.split('\n').first, '奥の二人の目配せ');
      await tester.enterText(discovery, '');
      final image = find.widgetWithText(TextButton, '画像を保存');
      await tester.ensureVisible(image);
      await tester.tap(image);
      await tester.pumpAndSettle();
      expect(scene.imageCaptures.single, same(scene.captureOverride));
      expect(scene.replayImage.downloads, 1);
      expect(find.text('画像のダウンロードを開始しました'), findsOneWidget);
      final withImage = find.widgetWithText(OutlinedButton, '画像とリンクを共有');
      await tester.ensureVisible(withImage);
      await tester.tap(withImage);
      await tester.pumpAndSettle();
      expect(scene.replayImage.shared, [link]);
      expect(scene.imageCaptures, hasLength(1));
      expect(find.text('端末の共有に画像とリンクを渡しました'), findsOneWidget);
      scene.replayImage.result = ShareResult.cancelled;
      await tester.ensureVisible(withImage);
      await tester.tap(withImage);
      await tester.pumpAndSettle();
      expect(find.text('端末の共有に画像とリンクを渡しました'), findsNothing);
      expect(scene.replayImage.downloads, 1);
      final timeOnly = find.text('この瞬間');
      await tester.ensureVisible(timeOnly);
      await tester.tap(timeOnly);
      await tester.pumpAndSettle();
      expect(preview, findsNothing);
      await tester.ensureVisible(copyMessage);
      await tester.tap(copyMessage);
      await tester.pumpAndSettle();
      final momentMessage = copied!.split('\n');
      expect(momentMessage.first, 'この瞬間を見て。0.56秒から。');
      expect(parseSharedReplayView(Uri.parse(momentMessage.last)), isNull);
      expect(image, findsNothing);
      expect(withImage, findsNothing);
      await tester.tap(find.byTooltip('閉じる'));
      await tester.pumpAndSettle();

      scene.emitBallFocus(available: true);
      await tester.pumpAndSettle();
      await tap(tester, 'ボールに寄る');
      expect(scene.focusActions, [true]);
      scene.emitBallFocus(available: true, focused: true);
      await tester.pumpAndSettle();
      expect(find.text('元の画角に戻す'), findsOneWidget);
      expect(shareAngle.hitTestable(), findsOneWidget);
      scene.emitBallFocus(available: false);
      await tester.pumpAndSettle();
      expect(find.text('元の画角に戻す'), findsNothing);
      expect(find.text('ボールに寄る'), findsNothing);

      scene.captureOverride = null;
      await tester.tap(shareAngle);
      await tester.pumpAndSettle();
      expect(find.text('角度を保存できませんでした。'), findsOneWidget);
      expect(find.text('この角度'), findsNothing);
      expect(image, findsNothing);
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      final fallback = Uri.parse(copied!);
      expect(parseSharedPosition(fallback), const Duration(milliseconds: 560));
      expect(parseSharedReplayView(fallback), isNull);
      expect(scene.shareCaptures, 2);
      expect(scene.drawn, [14]);
    },
  );

  testWidgets(
    'release preserves queued drag but pointer cancellation clears it',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      for (final cancelled in [false, true]) {
        await tester.pumpWidget(const SizedBox());
        await mount(tester, clip(), videos, scenes);
        final area = find.byKey(const Key('immersive-hold-area'));
        final gesture = await tester.startGesture(tester.getCenter(area));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        await gesture.moveBy(const Offset(34, 0));
        if (cancelled) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        final scene = scenes.last..prepared();
        await tester.pumpAndSettle();
        scene.complete();
        await tester.pumpAndSettle();
        expect(scene.dragOrbits, cancelled ? isEmpty : [const Offset(34, 0)]);
        expect(area, findsNothing);
        expect(find.text('動画に戻る'), findsOneWidget);
      }
    },
  );

  testWidgets('featured hold restores playback intent from finger down', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final wasPlaying in [true, false]) {
      await tester.pumpWidget(const SizedBox());
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      const moment = Duration(milliseconds: 560);
      await mount(
        tester,
        clip(
          published: true,
          previewFrameRate: 25,
          featuredReplay: const FeaturedReplay(position: moment, label: '筆先'),
        ),
        videos,
        scenes,
      );
      videos.single.emit(const Duration(milliseconds: 680), wasPlaying);
      await tester.pump();
      final surface = find.byKey(const Key('immersive-hold-area'));
      final gesture = await tester.startGesture(tester.getCenter(surface));
      await tester.pump(const Duration(milliseconds: 120));
      videos.single.emit(const Duration(milliseconds: 800), false);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      scenes.single.prepared();
      await tester.pumpAndSettle();
      scenes.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.drawn, [14]);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(videos.single.requests.single.position, moment);
      expect(videos.single.requests.single.playing, wasPlaying);
      videos.single.complete();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a direct free-view load error opens the clip video', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    await mount(tester, clip(), videos, scenes, initialFreeView: true);
    expect(videos, isEmpty);
    scenes.single.fail();
    await tester.pumpAndSettle();
    expect(videos, hasLength(1));
    expect(find.text('自由視点を再試行'), findsOneWidget);
  });

  for (final frames in [1, 20]) {
    testWidgets(
      'direct $frames-frame result presents its first frame and retains later handoff time',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
        await mount(
          tester,
          clip(id: 'generated-0123456789abcdef0123456789abcdef'),
          videos,
          scenes,
          initialFreeView: true,
        );
        expect(videos, isEmpty);
        final scene = scenes.single..frames = frames;
        scene.prepared();
        await tester.pumpAndSettle();
        expect(scene.requests, hasLength(1));
        expect(scene.requests.single.position, Duration.zero);
        expect(scene.requests.single.playing, isFalse);
        expect(scene.drawn, isEmpty);
        expect(find.text('自由視点を読み込んでいます'), findsOneWidget);
        scene.complete();
        await tester.pumpAndSettle();
        expect(scene.drawn, [0]);
        expect(find.text('自由視点を読み込んでいます'), findsNothing);
        if (frames == 1) {
          final cameraFocus = tester
              .widget<Focus>(find.byKey(const Key('media-playback')))
              .focusNode!;
          cameraFocus.requestFocus();
          await tester.pumpAndSettle();
          expect(cameraFocus.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          expect(scene.orbitDirections, [ViewerOrbitDirection.right]);
          expect(scene.value.position, Duration.zero);
          expect(scene.value.playing, isFalse);
        }

        final position = frames > 1
            ? const Duration(milliseconds: 400)
            : Duration.zero;
        scene.emit(position, frames > 1);
        await tap(tester, '動画に戻る');
        expect(videos.single.requests.single.position, position);
        expect(videos.single.requests.single.playing, frames > 1);
        videos.single.complete();
        await tester.pumpAndSettle();
        await tap(tester, '自由視点で見る');
        expect(scene.requests, hasLength(2));
        expect(scene.requests.last.position, position);
        scene.complete();
        await tester.pumpAndSettle();
        expect(scene.requests, hasLength(2));
        expect(scene.value.position, position);
        expect(scene.value.playing, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  test('anchors map seconds directly, round to source samples and clamp the last sample rather than normalize durations', () {
    const timeline = ViewerTimeline(frameCount: 20, frameRate: 25);
    expect(timeline.frameAt(const Duration(milliseconds: 560)), 14);
    expect(
      timeline.sample(const Duration(milliseconds: 800)),
      const Duration(milliseconds: 760),
    );
    const mapping = PreviewSceneMapping(previewStart: Duration(seconds: 2));
    expect(
      timeline.sample(mapping.toScene(const Duration(milliseconds: 2560))),
      const Duration(milliseconds: 560),
    );
    expect(
      mapping.toPreview(const Duration(milliseconds: 560)),
      const Duration(milliseconds: 2560),
    );
    expect(
      const ViewerTimeline(
        frameCount: 1,
        frameRate: 25,
      ).sample(const Duration(seconds: 20)),
      Duration.zero,
    );
  });
  testWidgets(
    'missing mapping starts scene at zero and preserves the original preview time and intent',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      await mount(tester, clip(mapping: null), videos, scenes);
      videos.single.emit(const Duration(milliseconds: 560), true);
      await tap(tester, '自由視点で見る');
      scenes.single.prepared();
      await tester.pumpAndSettle();
      expect(scenes.single.requests.single.position, Duration.zero);
      scenes.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.value.playing, isFalse);
      expect(find.textContaining('時刻の対応情報なし'), findsNothing);
      scenes.single.emit(const Duration(milliseconds: 400), false);
      await tap(tester, '動画に戻る');
      expect(
        videos.single.requests.single.position,
        const Duration(milliseconds: 560),
      );
      expect(videos.single.requests.single.playing, isTrue);
      videos.single.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'captured native time selects sample14; return awaits video restoration without remounting',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      await mount(tester, clip(), videos, scenes);
      videos.single.captureOverride = const PlaybackState(
        Duration(milliseconds: 560),
        false,
      );
      await tap(tester, '自由視点で見る');
      scenes.single.prepared();
      await tester.pumpAndSettle();
      expect(
        scenes.single.requests.single.position,
        const Duration(milliseconds: 560),
      );
      expect(scenes.single.requests.single.playing, isFalse);
      expect(scenes.single.drawn, isEmpty);
      expect(find.text('動画に戻る'), findsNothing);
      scenes.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.drawn, [14]);
      expect(
        videos.single.disposed,
        isFalse,
        reason: 'immersive design retains the same native player',
      );
      expect(videos.single.paused, isTrue);
      scenes.single.emit(const Duration(milliseconds: 400), false);
      scenes.single.captureOverride = const PlaybackState(
        Duration(milliseconds: 760),
        false,
      );
      await tap(tester, '動画に戻る');
      expect(videos, hasLength(1));
      expect(
        videos.single.requests.single.position,
        const Duration(milliseconds: 760),
      );
      expect(videos.single.requests.single.playing, isFalse);
      expect(
        scenes.single.paused,
        isFalse,
        reason: 'GS stays visible until native restoration is acknowledged',
      );
      videos.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.paused, isTrue);
      expect(find.text('動画に戻る'), findsNothing);
      videos.single.captureOverride = const PlaybackState(
        Duration(milliseconds: 800),
        false,
      );
      await tap(tester, '自由視点で見る');
      expect(scenes, hasLength(1), reason: 'model and camera are retained');
      expect(
        scenes.single.requests.last.position,
        const Duration(milliseconds: 760),
      );
      scenes.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.drawn, [14, 19]);
      expect(find.textContaining('0.76秒へ調整'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(scenes.single.disposed, isTrue);
    },
  );

  testWidgets(
    'entry keeps the same frame paused until the viewer chooses to play',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      await mount(tester, clip(), videos, scenes);
      videos.single.emit(const Duration(milliseconds: 560), true);
      await tap(tester, '自由視点で見る');
      scenes.single.prepared();
      await tester.pumpAndSettle();
      expect(
        videos.single.value.playing,
        isFalse,
        reason: 'video holds its frame during the transformation',
      );
      expect(
        scenes.single.requests.single.playing,
        isFalse,
        reason: 'scene cannot advance behind the reveal',
      );
      videos.single.emit(const Duration(milliseconds: 640), false);
      await tester.pumpAndSettle();
      expect(
        scenes.single.requests,
        hasLength(1),
        reason: 'progress cannot starve the first draw',
      );
      scenes.single.complete();
      await tester.pumpAndSettle();
      expect(scenes.single.value.position, const Duration(milliseconds: 560));
      expect(scenes.single.value.playing, isFalse);
      scenes.single.emit(const Duration(milliseconds: 400), true);
      await tap(tester, '動画に戻る');
      expect(
        videos.single.requests.single.position,
        const Duration(milliseconds: 400),
      );
      expect(videos.single.requests.single.playing, isTrue);
      videos.single.complete();
      await tester.pumpAndSettle();
      expect(videos.single.value.playing, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'cancel, failure and revision changes ignore old acknowledgements',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
      await mount(tester, clip(), videos, scenes);
      await tap(tester, '自由視点で見る');
      scenes.single.prepared();
      await tester.pumpAndSettle();
      await tap(tester, 'キャンセル');
      expect(scenes.first.disposed, isTrue);
      expect(find.text('自由視点で見る'), findsOneWidget);
      videos.single.emit(const Duration(milliseconds: 200), false);
      await tap(tester, '自由視点で見る');
      scenes.last.prepared();
      await tester.pumpAndSettle();
      expect(
        scenes.last.requests.single.position,
        const Duration(milliseconds: 200),
      );
      scenes.last.fail();
      await tester.pumpAndSettle();
      expect(videos.single.disposed, isFalse);
      await tap(tester, '自由視点を再試行');
      scenes.last.prepared();
      await tester.pumpAndSettle();
      expect(
        scenes.last.requests.single.position,
        const Duration(milliseconds: 200),
      );
      await mount(tester, clip(revision: 'r2'), videos, scenes);
      expect(scenes.every((scene) => scene.disposed), isTrue);
      expect(videos.first.disposed, isTrue);
      expect(find.text('自由視点で見る'), findsOneWidget);
      expect(videos.last.requests, isEmpty);
      await mount(tester, clip(id: 'next'), videos, scenes);
      expect(videos.last.requests, isEmpty);
      await mount(tester, clip(id: 'next'), videos, scenes, active: false);
      expect(videos.every((video) => video.disposed), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final outcome in [
    ReplayEntryOutcome.cancelled,
    ReplayEntryOutcome.failed,
  ]) {
    testWidgets(
      'replay measurement records $outcome once and still counts a later opening',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
        final stages = <SharedMomentStage>[];
        final results = <(ReplayEntryOutcome, String?)>[];
        final measurement = SharedMomentMeasurement.forLanding(
          Uri.parse('https://rangle.test/demo/?clip=game&via=event'),
          configuredClips: 'game',
          report: (_, stage, _, _) async => stages.add(stage),
          reportReplayEntry: (_, _, _, result, wait) async =>
              results.add((result, wait)),
        );
        await mount(tester, clip(), videos, scenes, sharedMoment: measurement);
        await tap(tester, '自由視点で見る');
        scenes.single.prepared();
        await tester.pumpAndSettle();
        expect(results, isEmpty);
        if (outcome == ReplayEntryOutcome.cancelled) {
          await tap(tester, 'キャンセル');
        } else {
          scenes.single.fail();
          await tester.pumpAndSettle();
        }
        expect(results, [(outcome, null)]);
        expect(stages, isNot(contains(SharedMomentStage.freeViewOpened)));

        await tap(
          tester,
          outcome == ReplayEntryOutcome.cancelled ? '自由視点で見る' : '自由視点を再試行',
        );
        scenes.last.prepared();
        await tester.pumpAndSettle();
        scenes.last.complete();
        await tester.pumpAndSettle();
        expect(results, [(outcome, null)]);
        expect(stages, contains(SharedMomentStage.freeViewOpened));
      },
    );
  }

  testWidgets('opening a hidden tab drops the pending replay timing', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videos = <HandoffViewer>[], scenes = <HandoffViewer>[];
    final results = <ReplayEntryOutcome>[];
    final stages = <SharedMomentStage>[];
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse('https://rangle.test/demo/?clip=game&via=event'),
      configuredClips: 'game',
      report: (_, stage, _, _) async => stages.add(stage),
      reportReplayEntry: (_, _, _, result, _) async => results.add(result),
    );
    final changeState = tester.binding.handleAppLifecycleStateChanged;
    changeState(AppLifecycleState.resumed);
    await mount(tester, clip(), videos, scenes, sharedMoment: measurement);
    await tap(tester, '自由視点で見る');
    scenes.single.prepared();
    await tester.pumpAndSettle();
    changeState(AppLifecycleState.inactive);
    changeState(AppLifecycleState.hidden);
    changeState(AppLifecycleState.inactive);
    changeState(AppLifecycleState.resumed);
    scenes.single.complete();
    await tester.pumpAndSettle();
    expect(stages, contains(SharedMomentStage.freeViewOpened));
    expect(results, isEmpty);
  });

  test('replay wait buckets turn over at 1, 3 and 8 seconds', () {
    for (final (millis, expected) in [
      (999, 'lt_1s'),
      (1000, '1_to_3s'),
      (2999, '1_to_3s'),
      (3000, '3_to_8s'),
      (7999, '3_to_8s'),
      (8000, 'gte_8s'),
    ]) {
      final buckets = <String?>[];
      final measurement = SharedMomentMeasurement.forLanding(
        Uri.parse('https://rangle.test/demo/?clip=game&via=event'),
        configuredClips: 'game',
        reportReplayEntry: (_, _, _, _, bucket) async => buckets.add(bucket),
      )!;
      measurement.recordReplayEntry(ReplayEntryOutcome.ready, Duration.zero);
      expect(buckets, isEmpty);
      measurement.recordOpened(hasSharedView: false);
      measurement.recordReplayEntry(
        ReplayEntryOutcome.ready,
        Duration(milliseconds: millis),
      );
      expect(buckets, [expected]);
    }
  });
}
