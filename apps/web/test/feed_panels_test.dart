import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rangle_web/data/clip_repository.dart';
import 'package:rangle_web/main.dart';
import 'package:rangle_web/models/clip.dart';
import 'package:rangle_web/sharing/share_clip.dart';
import 'package:rangle_web/sharing/shared_moment_measurement.dart';

import 'support/fake_viewer.dart';

class _PanelRepository implements ClipRepository {
  @override
  Future<List<Clip>> load({
    String query = '',
    String tag = '',
    String? clipId,
  }) async => [
    Clip(
      id: 'basketball',
      title: 'スポーツの決定的瞬間を、自由な視点で追体験するハイライト',
      sport: 'バスケットボール',
      tags: ['とても長いハッシュタグでも画面からはみ出さずに表示します'],
      description: '${'出典と再構成に関する詳細な説明。\n' * 40}CC BY 4.0',
      previewUrl: Uri.parse('https://example.invalid/video.webm'),
    ),
  ];
}

Future<void> _pumpFeed(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  ClipShareAction? share,
  FakeViewer? video,
  Duration? initialPosition,
  String? initialDiscovery,
  SharedMomentMeasurement? sharedMoment,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    RangleApp(
      repository: _PanelRepository(),
      viewerFactory: (_) => video ?? FakeViewer(),
      sceneFactory: (_) => FakeViewer(),
      shareAction:
          share ??
          (_, {position, view, eventChannel, discovery}) async =>
              ShareResult.cancelled,
      initialClipId:
          sharedMoment?.clipId ??
          (initialPosition == null ? null : 'basketball'),
      initialClipPosition: initialPosition,
      initialDiscovery: initialDiscovery,
      sharedMoment: sharedMoment,
    ),
  );
  await tester.pumpAndSettle();
}

void _expectPlayerWidth(WidgetTester tester) {
  final sheet = tester.getRect(
    find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Material),
        )
        .first,
  );
  final player = tester.getRect(find.byKey(const Key('feed-player')));
  expect(sheet.width, closeTo(player.width, .01));
  expect(sheet.center.dx, closeTo(player.center.dx, .01));
}

void main() {
  testWidgets('shared discovery opens on its clip and exposes the full note', (
    tester,
  ) async {
    final url = clipLink(
      Uri.parse('https://example.test'),
      'basketball',
      position: const Duration(seconds: 1),
      fromShare: true,
      discovery: '奥の二人の目配せ',
    );
    await _pumpFeed(
      tester,
      initialPosition: parseSharedPosition(url),
      initialDiscovery: parseSharedDiscovery(url),
    );
    await tester.tap(find.text('奥の二人の目配せ'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SelectableText, '奥の二人の目配せ'), findsOneWidget);
    for (final suffix in ['&note=YQ', '&via=share', '&t=1']) {
      expect(parseSharedDiscovery(Uri.parse('$url$suffix')), isNull);
    }
    expect(
      parseSharedDiscovery(
        url.replace(queryParameters: {...url.queryParameters, 'note': '____'}),
      ),
      isNull,
    );
  });
  test('shared timestamps round trip and reject malformed query values', () {
    final base = Uri.parse('https://rangle.test/demo/?live=ab#other');
    final url = clipLink(
      base,
      'basketball',
      position: const Duration(milliseconds: 1320),
    );
    expect(url.queryParameters, {'clip': 'basketball', 't': '1320'});
    expect(url.fragment, isEmpty);
    expect(parseSharedPosition(url), const Duration(milliseconds: 1320));
    for (final query in [
      't=1320',
      'clip=x&t=-1',
      'clip=x&t=1.32',
      'clip=x&t=86400001',
      'clip=x&t=1&t=2',
      'clip=x&t=abc',
    ]) {
      expect(parseSharedPosition(base.replace(query: query)), isNull);
    }
  });

  testWidgets(
    'moment links open paused and sharing keeps one captured timestamp',
    (tester) async {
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
      final video = FakeViewer();
      const position = Duration(milliseconds: 1320);
      await _pumpFeed(tester, video: video, initialPosition: position);
      expect(video.lastSeek, position);
      expect(video.value.playing, isFalse);
      await tester.tap(find.byTooltip('共有'));
      await tester.pumpAndSettle();
      expect(find.text('この瞬間'), findsOneWidget);
      expect(find.text('この角度'), findsNothing);
      await video.seek(const Duration(seconds: 7));
      await tester.tap(find.widgetWithText(FilledButton, 'リンクをコピー'));
      await tester.pumpAndSettle();
      expect(Uri.parse(copied!).queryParameters['t'], '1320');
      expect(Uri.parse(copied!).queryParameters['via'], 'share');
      await tester.tap(find.text('動画の先頭'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'リンクをコピー'));
      await tester.pumpAndSettle();
      expect(Uri.parse(copied!).queryParameters, {'clip': 'basketball'});
    },
  );

  testWidgets('an organizer landing reports a successful moment copy only', (
    tester,
  ) async {
    final stages = <SharedMomentStage>[];
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse(
        'https://rangle.test/demo/?clip=basketball&via=event&channel=qr',
      ),
      configuredClips: 'basketball',
      report: (id, stage, source, entry) async {
        expect(id, 'basketball');
        expect(source, SharePilotSource.event);
        expect(entry, SharePilotEntry.clip);
        stages.add(stage);
      },
    )!;
    final video = FakeViewer();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var failCopy = true;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (failCopy) throw PlatformException(code: 'clipboard-blocked');
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _pumpFeed(tester, video: video, sharedMoment: measurement);
    expect(video.lastSeek, isNull);
    expect(stages, [SharedMomentStage.opened]);

    await video.togglePlayback();
    await video.seek(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened, SharedMomentStage.videoPlaying]);
    await tester.tap(find.byTooltip('共有'));
    await tester.pumpAndSettle();
    final copy = find.widgetWithText(FilledButton, 'リンクをコピー');
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, isNull);
    expect(stages, isNot(contains(SharedMomentStage.momentLinkCopied)));

    failCopy = false;
    await tester.tap(find.text('動画の先頭'));
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(Uri.parse(copied!).queryParameters, {'clip': 'basketball'});
    expect(stages, isNot(contains(SharedMomentStage.momentLinkCopied)));

    await tester.tap(find.text('この瞬間'));
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(Uri.parse(copied!).queryParameters, {
      'clip': 'basketball',
      't': '300',
      'via': 'share',
      'channel': 'qr',
    });
    expect(stages, [
      SharedMomentStage.opened,
      SharedMomentStage.videoPlaying,
      SharedMomentStage.momentLinkCopied,
    ]);
  });

  testWidgets('the first timed share is counted after a device handoff', (
    tester,
  ) async {
    final stages = <SharedMomentStage>[];
    final measurement = SharedMomentMeasurement.forLanding(
      Uri.parse(
        'https://rangle.test/demo/?clip=basketball&via=share&t=200&channel=sns',
      ),
      configuredClips: 'basketball',
      report: (_, stage, _, _) async => stages.add(stage),
    )!;
    final video = FakeViewer();
    final positions = <Duration?>[];
    final channels = <String?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _pumpFeed(
      tester,
      video: video,
      sharedMoment: measurement,
      share: (_, {position, view, eventChannel, discovery}) async {
        positions.add(position);
        channels.add(eventChannel);
        return positions.length == 2
            ? ShareResult.cancelled
            : ShareResult.shared;
      },
    );
    const time = Duration(milliseconds: 320);
    await video.seek(time);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('共有'));
    await tester.pumpAndSettle();
    final device = find.widgetWithText(OutlinedButton, '端末の共有を開く');
    await tester.tap(find.text('動画の先頭'));
    await tester.pumpAndSettle();
    await tester.tap(device);
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened]);
    await tester.tap(find.text('この瞬間'));
    await tester.pumpAndSettle();
    await tester.tap(device);
    await tester.pumpAndSettle();
    expect(stages, [SharedMomentStage.opened]);
    await tester.tap(device);
    await tester.pumpAndSettle();
    expect(positions, [null, time, time]);
    expect(channels, [null, 'sns', 'sns']);
    expect(find.text('端末の共有にリンクを渡しました'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'リンクをコピー'));
    await tester.pumpAndSettle();
    expect(find.text('リンクをコピーしました'), findsOneWidget);
    expect(stages, [
      SharedMomentStage.opened,
      SharedMomentStage.momentLinkHandedOff,
    ]);
  });

  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(1440, 900),
  ]) {
    testWidgets('sharing at $size opens an app panel before native sharing', (
      tester,
    ) async {
      var nativeCalls = 0;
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
      await _pumpFeed(
        tester,
        size: size,
        share: (clip, {position, view, eventChannel, discovery}) async {
          nativeCalls++;
          expect(clip.id, 'basketball');
          return ShareResult.shared;
        },
      );
      await tester.tap(find.byTooltip('共有'));
      await tester.pumpAndSettle();
      _expectPlayerWidth(tester);
      expect(find.text('ハイライトを共有'), findsOneWidget);
      expect(nativeCalls, 0);
      await tester.tap(find.widgetWithText(FilledButton, 'リンクをコピー'));
      await tester.pumpAndSettle();
      expect(Uri.parse(copied!).path, '/demo/');
      expect(Uri.parse(copied!).queryParameters, {'clip': 'basketball'});
      expect(find.text('リンクをコピーしました'), findsOneWidget);
      expect(nativeCalls, 0);
      await tester.tap(find.widgetWithText(OutlinedButton, '端末の共有を開く'));
      await tester.pumpAndSettle();
      expect(nativeCalls, 1);
      expect(find.text('端末の共有にリンクを渡しました'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shows the selectable URL only when sharing fails', (
    tester,
  ) async {
    var attempts = 0;
    await _pumpFeed(
      tester,
      share: (_, {position, view, eventChannel, discovery}) async {
        if (++attempts == 1) return ShareResult.cancelled;
        throw PlatformException(code: 'unavailable');
      },
    );
    await tester.tap(find.byTooltip('共有'));
    await tester.pumpAndSettle();
    final link = find.byKey(const Key('share-link'));
    expect(link, findsNothing);
    final native = find.widgetWithText(OutlinedButton, '端末の共有を開く');
    await tester.tap(native);
    await tester.pumpAndSettle();
    expect(find.text('端末の共有にリンクを渡しました'), findsNothing);
    expect(link, findsNothing);
    await tester.tap(native);
    await tester.pumpAndSettle();
    expect(find.text('リンクを選択してコピーしてください。'), findsOneWidget);
    expect(link, findsOneWidget);
    await tester.tap(find.byTooltip('閉じる'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(844, 390),
    const Size(1440, 900),
  ]) {
    testWidgets(
      'details at $size fit the player and keep close visible at 2x',
      (tester) async {
        await _pumpFeed(tester, size: size, textScale: 2);
        await tester.tap(find.byTooltip('概要'));
        await tester.pumpAndSettle();
        _expectPlayerWidth(tester);
        final close = tester.getRect(find.byTooltip('閉じる'));
        final viewport = Offset.zero & size;
        expect(viewport.contains(close.topLeft), isTrue);
        expect(viewport.contains(close.bottomRight), isTrue);
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byTooltip('閉じる')), close);
        final scrollable = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(scrollable.position.pixels, greaterThan(0));
        expect(find.textContaining('CC BY 4.0'), findsOneWidget);
        await tester.tap(find.byTooltip('閉じる'));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
