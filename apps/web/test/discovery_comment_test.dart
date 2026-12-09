import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rangle_web/community/account_controller.dart';
import 'package:rangle_web/community/community_api.dart';
import 'package:rangle_web/community/comments_sheet.dart';
import 'package:rangle_web/models/clip.dart';
import 'package:rangle_web/sharing/share_clip.dart';
import 'package:rangle_web/sharing/share_sheet.dart';

void main() {
  for (final replying in [false, true]) {
    testWidgets(
      'publish a discovery then open its recorded view as a guest (reply=$replying)',
      (tester) async {
        const parent = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
        const child = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
        const clip = Clip(
          id: 'stage',
          title: '舞台袖',
          sport: '演劇',
          description: '',
        );
        const token =
            'r1.AAAAAAAAAAAAAIA_AAAAAAAAAAAAAAAAAAAAAAAAgD8AAAAAAACAPw';
        final view = parseSharedReplayView(
          Uri.parse('/demo/?clip=stage&t=560&view=$token'),
        )!;
        Map<String, dynamic>? saved;
        final api = CommunityApi(
          endpoint: Uri.parse('https://example.test/api/v1/'),
          client: MockClient((request) async {
            if (request.url.path.endsWith('/comments/$parent')) {
              expect(request.method, 'GET');
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    ...saved!,
                    'id': parent,
                    'replay_time': '250',
                    'text': '元の合図',
                  }),
                ),
                200,
              );
            }
            expect(request.url.path, '/api/v1/clips/stage/comments');
            if (request.method == 'POST') {
              expect(saved, isNull);
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              expect(body['reply_to'], replying ? parent : null);
              expect(body['replay_time'], '560');
              expect(body['replay_view'], token);
              saved = {
                ...body,
                'id': child,
                'created_at': '2026-12-01T00:00:00Z',
                'author': {'id': 'actor', 'name': 'Actor'},
              };
              return http.Response.bytes(utf8.encode(jsonEncode(saved)), 201);
            }
            expect(request.url.queryParameters['kind'], 'discovery');
            if (!request.url.queryParameters.containsKey('cursor')) {
              final later = {
                ...saved!,
                'id': 'later',
                'reply_to': null,
                'text': 'カーテンが開く',
                'replay_time': '1200',
              };
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'comments': [later],
                    'next_cursor': 'older',
                  }),
                ),
                200,
              );
            }
            expect(request.url.queryParameters['cursor'], 'older');
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'comments': [saved],
                  'next_cursor': '',
                }),
              ),
              200,
            );
          }),
        );
        final account = AccountController(api)
          ..user = const AccountUser('actor', 'Actor');
        addTearDown(account.dispose);
        Uri? opened;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextButton(
                      onPressed: () => showClipShare(
                        context,
                        clip: clip,
                        share: shareClip,
                        width: 390,
                        arrivalLink: replying
                            ? Uri.parse(
                                '/demo/?clip=stage&t=250&via=share&post=$parent',
                              )
                            : null,
                        account: account,
                        position: const Duration(milliseconds: 560),
                        view: view,
                      ),
                      child: const Text('共有'),
                    ),
                    TextButton(
                      onPressed: () => showComments(
                        context,
                        clip.id,
                        account,
                        discoveriesOnly: true,
                        openReplay: (uri) => opened = uri,
                      ),
                      child: const Text('一覧'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('共有'));
        await tester.pumpAndSettle();
        final input = find.byType(TextField);
        await tester.ensureVisible(input);
        await tester.enterText(input, '袖の合図');
        await tester.pumpAndSettle();
        final publish = find.text(replying ? 'この視点で返信' : 'この場面のコメントに公開');
        await tester.ensureVisible(publish);
        await tester.tap(publish);
        await tester.pumpAndSettle();
        expect(
          find.text(replying ? '元の発見に返信しました' : 'この場面のコメントに発見を投稿しました'),
          findsOneWidget,
        );
        String? copied;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            final arguments = call.arguments as Map<Object?, Object?>;
            copied = arguments['text'] as String?;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        Future<Uri> copyLink() async {
          final button = find.text('リンクをコピー');
          await tester.ensureVisible(button);
          await tester.tap(button);
          await tester.pumpAndSettle();
          return Uri.parse(copied!);
        }

        final sent = await copyLink();
        expect(discoveryReplyTarget(sent, 'stage'), child);
        expect(parseSharedReplayView(sent)?.toParameter(), token);
        expect(parseSharedDiscovery(sent), '袖の合図');
        await tester.ensureVisible(input);
        await tester.enterText(input, '別の発見');
        await tester.pumpAndSettle();
        final draft = await copyLink();
        expect(discoveryReplyTarget(draft, 'stage'), isNull);
        expect(parseSharedDiscovery(draft), '別の発見');
        await tester.tap(find.byTooltip('閉じる'));
        await tester.pumpAndSettle();
        account.expired();
        await tester.tap(find.text('一覧'));
        await tester.pumpAndSettle();
        expect(find.text('カーテンが開く'), findsOneWidget);
        expect(find.text('この場面にはまだ発見がありません'), findsNothing);
        await tester.tap(find.text('発見をもっと見る'));
        await tester.pumpAndSettle();
        expect(find.text('袖の合図'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('袖の合図')).dy,
          lessThan(tester.getTopLeft(find.text('カーテンが開く')).dy),
        );
        await tester.tap(find.text('0.56秒の発見を見る'));
        expect(discoveryReplyTarget(opened!, 'stage'), child);
        expect(discoveryReplyTarget(opened!, 'other'), isNull);
        expect(parseSharedDiscovery(opened!), '袖の合図');
        expect(parseSharedReplayView(opened!)?.toParameter(), token);
        if (replying) {
          final original = find.text('元の発見を見る');
          await tester.ensureVisible(original);
          await tester.tap(original);
          await tester.pumpAndSettle();
          expect(discoveryReplyTarget(opened!, 'stage'), parent);
          expect(
            parseSharedPosition(opened!),
            const Duration(milliseconds: 250),
          );
          expect(parseSharedDiscovery(opened!), '元の合図');
        }
      },
    );
  }
}
