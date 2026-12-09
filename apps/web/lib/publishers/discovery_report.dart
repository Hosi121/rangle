import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../community/community_api.dart';

class DiscoveryReport extends StatefulWidget {
  const DiscoveryReport({super.key, required this.api, required this.clipId});
  final CommunityApi api;
  final String clipId;

  @override
  State<DiscoveryReport> createState() => _DiscoveryReportState();
}

class _DiscoveryReportState extends State<DiscoveryReport> {
  final _posts =
      <
        String,
        ({DateTime day, int second, bool angle, String? parent, String author})
      >{};
  DateTimeRange? _period;
  String _cursor = '';
  bool _loading = false, _finished = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nextPage();
  }

  Future<void> _nextPage() async {
    if (_loading || _finished) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.api.comments(
        widget.clipId,
        discoveriesOnly: true,
        cursor: _cursor,
      );
      if (!mounted) return;
      for (final row in page.comments) {
        final ms = int.tryParse(row.replayTime ?? '');
        if (ms == null || ms < 0) continue;
        _posts.putIfAbsent(
          row.id,
          () => (
            day: _japanDay(row.createdAt),
            second: ms ~/ 1000,
            angle: row.replayView?.isNotEmpty == true,
            parent: row.replyTo,
            author: row.author.id,
          ),
        );
      }
      _cursor = page.nextCursor;
      _finished = _cursor.isEmpty;
    } catch (e) {
      if (mounted) _error = communityMessage(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // The date picker uses civil dates. Derive those dates in the venue's
  // reporting timezone regardless of the browser's local timezone.
  DateTime _japanDay(DateTime instant) {
    final jst = instant.toUtc().add(const Duration(hours: 9));
    return DateTime(jst.year, jst.month, jst.day);
  }

  Future<void> _choosePeriod() async {
    final today = _japanDay(DateTime.now());
    final chosen = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1970),
      lastDate: today,
      currentDate: today,
      initialDateRange: _period,
      helpText: '集計する会期（日本時間）',
    );
    if (mounted && chosen != null) setState(() => _period = chosen);
  }

  @override
  Widget build(BuildContext context) {
    final period = _period;
    final seconds = <int, int>{};
    final replyingAccounts = <String>{};
    final repliedToPosts = <String>{};
    var total = 0, angles = 0, replies = 0;
    for (final post in _posts.values) {
      if (period != null &&
          (post.day.isBefore(period.start) || post.day.isAfter(period.end))) {
        continue;
      }
      total++;
      if (post.angle) angles++;
      if (post.parent case final parent? when parent.isNotEmpty) {
        replies++;
        replyingAccounts.add(post.author);
        repliedToPosts.add(parent);
      }
      seconds.update(post.second, (count) => count + 1, ifAbsent: () => 1);
    }
    final dates = MaterialLocalizations.of(context);
    final periodLabel = period == null
        ? '全期間'
        : '${dates.formatCompactDate(period.start)} 〜 ${dates.formatCompactDate(period.end)}';
    final ranked = seconds.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    final report = [
      '作品ID　${widget.clipId}',
      '投稿期間　$periodLabel（日本時間）',
      _finished ? '全ページ取得済み' : '取得済みページの途中集計',
      '発見投稿　$total件（角度付き $angles件）',
      'うち返信投稿　$replies件（投稿者 ${replyingAccounts.length}アカウント・返信先 ${repliedToPosts.length}投稿）',
      if (ranked.isNotEmpty) '発見が集まった瞬間（上位5区間）',
      for (final bucket in ranked.take(5)) '${bucket.key}秒台　${bucket.value}件',
    ].join('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('発見の集計')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Wrap(
            children: [
              TextButton.icon(
                onPressed: _choosePeriod,
                icon: const Icon(Icons.date_range),
                label: const Text('会期を選ぶ'),
              ),
              if (period != null)
                TextButton(
                  onPressed: () => setState(() => _period = null),
                  child: const Text('全期間に戻す'),
                ),
            ],
          ),
          if (_posts.isNotEmpty || _finished) SelectableText(report),
          if (_finished && total == 0)
            Text(
              period == null ? 'この作品にはまだ発見の投稿がありません。' : 'この会期に投稿された発見はありません。',
            ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) Text(_error!),
          if (!_loading && !_finished)
            OutlinedButton(
              onPressed: _nextPage,
              child: Text(_error == null ? '次の20件を集計' : '再試行'),
            ),
          if (_posts.isNotEmpty || _finished)
            TextButton.icon(
              icon: const Icon(Icons.copy),
              label: const Text('集計結果をコピー'),
              onPressed: () async {
                try {
                  await Clipboard.setData(ClipboardData(text: report));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('集計結果をコピーしました')),
                    );
                  }
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('集計結果を選択してコピーしてください')),
                    );
                  }
                }
              },
            ),
        ],
      ),
    );
  }
}
