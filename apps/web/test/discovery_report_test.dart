import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rangle_web/community/community_api.dart';
import 'package:rangle_web/publishers/discovery_report.dart';

void main() {
  testWidgets(
    'partial report survives a failed page and deduplicates overlapping discoveries',
    (tester) async {
      var retry = false;
      Map<String, dynamic> row(String id, String ms) => {
        'id': id,
        'text': '秘密の本文',
        'author': {'name': '作者', 'id': 'sender'},
        'created_at': id == 'a'
            ? '2020-12-01T14:59:59Z'
            : id == 'b'
            ? '2020-12-01T15:00:00Z'
            : '2020-12-02T14:59:59Z',
        'replay_time': ms,
        if (id != 'b') 'reply_to': 'older-discovery',
        if (id == 'b')
          'replay_view':
              'r1.AAAAAAAAAAAAAIA_AAAAAAAAAAAAAAAAAAAAAAAAgD8AAAAAAACAPw',
      };
      final api = CommunityApi(
        endpoint: Uri.parse('https://example.test/api/v1/'),
        client: MockClient((req) async {
          expect(req.url.path, '/api/v1/clips/generated-demo/comments');
          expect(req.url.queryParameters['kind'], 'discovery');
          final more = req.url.queryParameters['cursor'] == 'p2';
          if (more && !retry) {
            retry = true;
            return http.Response('{}', 503);
          }
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'comments': more
                    ? [row('b', '1900'), row('c', '100')]
                    : [row('a', '1000'), row('b', '1900')],
                'next_cursor': more ? '' : 'p2',
              }),
            ),
            200,
          );
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DiscoveryReport(api: api, clipId: 'generated-demo'),
        ),
      );
      await tester.pumpAndSettle();
      String report() =>
          tester.widget<SelectableText>(find.byType(SelectableText)).data!;
      expect(report(), contains('途中集計'));
      await tester.tap(find.text('次の20件を集計'));
      await tester.pumpAndSettle();
      expect(report(), contains('2件（角度付き 1件）'));
      await tester.tap(find.text('再試行'));
      await tester.pumpAndSettle();
      expect(report(), contains('全ページ取得済み'));
      expect(report(), contains('3件（角度付き 1件）'));
      expect(report(), contains('うち返信投稿　2件（投稿者 1アカウント・返信先 1投稿）'));
      expect(report(), contains('1秒台　2件\n0秒台　1件'));
      expect(report(), isNot(contains('秘密の本文')));
      expect(report(), isNot(contains('sender')));
      Future<void> chooseDay(int day) async {
        await tester.tap(find.text('会期を選ぶ'));
        await tester.pumpAndSettle();
        final date = DateTime(2020, 12, day);
        Navigator.of(tester.element(find.byType(DateRangePickerDialog)))
            .pop(DateTimeRange(start: date, end: date));
        await tester.pumpAndSettle();
      }

      await chooseDay(2);
      expect(report(), contains('2件（角度付き 1件）'));
      expect(report(), contains('うち返信投稿　1件（投稿者 1アカウント・返信先 1投稿）'));
      expect(report(), contains('0秒台　1件\n1秒台　1件'));
      await chooseDay(3);
      expect(report(), contains('うち返信投稿　0件（投稿者 0アカウント・返信先 0投稿）'));
      expect(find.text('この会期に投稿された発見はありません。'), findsOneWidget);
      await tester.tap(find.text('全期間に戻す'));
      await tester.pumpAndSettle();
      expect(report(), contains('3件（角度付き 1件）'));
    },
  );
}
