import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rangle_web/community/community_api.dart';
import 'package:rangle_web/community/discovery_feed.dart';
import 'package:rangle_web/data/clip_repository.dart';
import 'package:rangle_web/models/clip.dart';
import 'package:rangle_web/sharing/share_clip.dart';

class _PublicCatalog implements ClipRepository {
  @override
  Future<List<Clip>> load({
    String query = '',
    String tag = '',
    String? clipId,
  }) async {
    expect(clipId, isNull);
    return [
      for (final name in ['舞台', '陶芸', '祭り', '練習', '工房'])
        Clip(
          id: 'w${name.codeUnitAt(0)}',
          title: name,
          sport: '',
          description: '',
          featuredReplay: name == '舞台'
              ? const FeaturedReplay(
                  position: Duration(milliseconds: 1350),
                  label: '袖からの合図',
                )
              : null,
        ),
    ];
  }
}

void main() {
  testWidgets('an empty discovery feed opens a work at its featured moment', (
    tester,
  ) async {
    Uri? opened;
    final catalog = _PublicCatalog();
    final works = await catalog.load();
    final api = CommunityApi(
      endpoint: Uri.parse('https://example.test/api/v1/'),
      client: MockClient(
        (_) async => http.Response('{"comments":[],"next_cursor":""}', 200),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DiscoveryFeed(
          api: api,
          repository: catalog,
          openReplay: (uri) => opened = uri,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('袖からの合図'));
    expect(opened!.queryParameters, {'clip': works.first.id, 't': '1350'});
    await tester.tap(find.text('陶芸'));
    expect(opened!.queryParameters, {'clip': works[1].id});
  });

  testWidgets('later works appear while the first is still loading', (
    tester,
  ) async {
    final catalog = _PublicCatalog();
    final works = await catalog.load();
    final first = Completer<void>();
    var active = 0, peak = 0;
    final api = CommunityApi(
      endpoint: Uri.parse('https://example.test/api/v1/'),
      client: MockClient((req) async {
        final id = req.url.pathSegments[3];
        active++;
        if (active > peak) peak = active;
        if (id == works.first.id) await first.future;
        active--;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'comments': [
                {
                  'id': 'one',
                  'text': '発見$id',
                  'author': {'id': 'actor', 'name': '役者'},
                  'created_at': '2026-12-01T00:00:00Z',
                  'replay_time': '560',
                },
              ],
              'next_cursor': '',
            }),
          ),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DiscoveryFeed(repository: catalog, api: api),
      ),
    );
    await tester.pump();
    expect(find.text('発見${works[1].id}'), findsOneWidget);
    expect(find.text('発見${works.first.id}'), findsNothing);
    expect(peak, 2);
    first.complete();
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('舞台')).dy,
      lessThan(tester.getTopLeft(find.text('陶芸')).dy),
    );
  });

  testWidgets('works remain readable while a failed work can be retried', (
    tester,
  ) async {
    final catalog = _PublicCatalog();
    final works = await catalog.load();
    var failed = false;
    final calls = <String>[];
    Uri? opened;
    Uri? shared;
    var shareAttempts = 0;
    const angle = 'r1.AAAAAAAAAAAAAIA_AAAAAAAAAAAAAAAAAAAAAAAAgD8AAAAAAACAPw';
    final api = CommunityApi(
      endpoint: Uri.parse('https://example.test/api/v1/'),
      client: MockClient((req) async {
        expect(req.url.queryParameters['kind'], 'discovery');
        final id = req.url.pathSegments[3];
        calls.add(id);
        if (!failed && id == works[1].id) {
          failed = true;
          return http.Response('{}', 503);
        }
        final rows = [
          if ([works.first.id, works[1].id, works.last.id].contains(id))
            {
              'id': 'one',
              'text': '見どころ$id',
              'author': {'id': 'actor', 'name': '役者'},
              'created_at': '2026-12-01T00:00:00Z',
              'replay_time': '560',
              'replay_view': angle,
            },
        ];
        return http.Response.bytes(
          utf8.encode(jsonEncode({'comments': rows, 'next_cursor': ''})),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DiscoveryFeed(
          repository: catalog,
          api: api,
          openReplay: (link) => opened = link,
          shareReplay: (title, link) async {
            expect(title, '工房 · @actor');
            shared = link;
            if (++shareAttempts == 2) throw StateError('Clipboard unavailable');
            return ShareResult.cancelled;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, works.take(4).map((clip) => clip.id));
    expect(find.text('舞台'), findsOneWidget);
    expect(find.text('祭り'), findsNothing);
    await tester.tap(find.text('この作品を再読み込み'));
    await tester.pumpAndSettle();
    expect(calls.last, works[1].id);
    await tester.tap(find.text('ほかの作品の発見を見る'));
    await tester.pumpAndSettle();
    final last = find.text('見どころ${works.last.id}');
    await tester.ensureVisible(last);
    await tester.tap(last);
    expect(opened!.queryParameters['clip'], works.last.id);
    expect(parseSharedDiscovery(opened!), '見どころ${works.last.id}');
    expect(parseSharedPosition(opened!), const Duration(milliseconds: 560));
    final share = find.descendant(
      of: find.widgetWithText(ListTile, '見どころ${works.last.id}'),
      matching: find.byTooltip('この発見を共有'),
    );
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(shared, opened);
    expect(parseSharedReplayView(shared!)?.toParameter(), angle);
    expect(replayShareMessage(shared!), '見どころ${works.last.id}');
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(SelectableText, shared.toString()),
      findsOneWidget,
    );
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();
    expect(last, findsOneWidget);
  });
}
