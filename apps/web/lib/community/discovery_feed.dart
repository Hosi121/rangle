import 'package:flutter/material.dart';

import '../data/clip_repository.dart';
import '../models/clip.dart';
import '../sharing/share_clip.dart';
import '../viewer/thumbnail_source.dart';
import '../widgets/clip_poster.dart';
import '../widgets/event_link_stub.dart'
    if (dart.library.js_interop) '../widgets/event_link_web.dart';
import 'community_api.dart';
import 'parent_discovery_button.dart';

class DiscoveryFeed extends StatefulWidget {
  const DiscoveryFeed({
    super.key,
    required this.repository,
    required this.api,
    this.openReplay = openEventHighlights,
    this.shareReplay = shareReplayLink,
  });

  final ClipRepository repository;
  final CommunityApi api;
  final ValueChanged<Uri> openReplay;
  final Future<ShareResult> Function(String, Uri) shareReplay;

  @override
  State<DiscoveryFeed> createState() => _DiscoveryFeedState();
}

class _DiscoveryFeedState extends State<DiscoveryFeed> {
  final _posters = ClipPosterQueue(createThumbnailSource);

  @override
  void dispose() {
    _posters.dispose();
    super.dispose();
  }

  final _clips = <String, Clip>{};
  final _rows = <String, List<ClipComment>>{};
  final _next = <String, String>{};
  final _failures = <String>{};
  final _loading = <String>{};
  List<Clip>? _localCatalog;
  int _localOffset = 0;
  String? _cursor;
  bool _busy = false, _hasMore = true, _catalogFailed = false;
  bool _sharing = false;

  Future<void> _share(Clip clip, ClipComment row) async {
    final link = row.discoveryLink(clip.id);
    if (_sharing || link == null) return;
    setState(() => _sharing = true);
    try {
      final result = await widget.shareReplay(
        '${clip.title} · @${row.author.id}',
        link,
      );
      if (mounted && result == ShareResult.copied) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('発見のリンクをコピーしました')));
      }
    } catch (_) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('リンクを選択してコピー'),
          content: SingleChildScrollView(
            child: SelectableText(link.toString()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('閉じる'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _loadWorks();
  }

  Future<void> _loadWorks() async {
    if (_busy || !_hasMore) return;
    setState(() {
      _busy = true;
      _catalogFailed = false;
    });
    try {
      final repo = widget.repository;
      final List<Clip> works;
      if (repo is PagedClipRepository) {
        final page = await repo.loadPage(cursor: _cursor, limit: 4);
        works = page.clips;
        _cursor = page.nextCursor;
        _hasMore = _cursor != null;
      } else {
        _localCatalog ??= await repo.load();
        works = _localCatalog!.skip(_localOffset).take(4).toList();
        _localOffset += works.length;
        _hasMore = _localOffset < _localCatalog!.length;
      }
      if (!mounted) return;
      final pending = <Clip>[];
      for (final clip in works) {
        if (_clips.containsKey(clip.id)) continue;
        _clips[clip.id] = clip;
        pending.add(clip);
      }
      var index = 0;
      Future<void> loadNext() async {
        while (mounted && index < pending.length) {
          await _loadClip(pending[index++]);
        }
      }

      await Future.wait([loadNext(), loadNext()]);
    } on StaleClipCursor {
      _cursor = null;
      _clips.clear();
      _rows.clear();
      _next.clear();
      _failures.clear();
      _catalogFailed = true;
    } catch (_) {
      _catalogFailed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadClip(Clip clip) async {
    if (!_loading.add(clip.id)) return;
    setState(() => _failures.remove(clip.id));
    try {
      final page = await widget.api.comments(
        clip.id,
        cursor: _next[clip.id] ?? '',
        discoveriesOnly: true,
      );
      if (!mounted) return;
      final rows = _rows.putIfAbsent(clip.id, () => []);
      final seen = rows.map((row) => row.id).toSet();
      rows.addAll(
        page.comments.where(
          (row) => row.discoveryLink(clip.id) != null && seen.add(row.id),
        ),
      );
      _next[clip.id] = page.nextCursor;
    } catch (_) {
      _failures.add(clip.id);
    } finally {
      _loading.remove(clip.id);
      if (mounted) setState(() {});
    }
  }

  Widget _poster(Clip clip, Duration? position) => SizedBox(
    width: 72,
    height: 48,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: ClipPoster(
        uri: clip.previewUrl,
        queue: _posters,
        position: position ?? const Duration(milliseconds: 1),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('発見をめぐる')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (final clip in _clips.values) ...[
            if (_rows[clip.id]?.isNotEmpty == true ||
                _failures.contains(clip.id))
              Text(clip.title, style: Theme.of(context).textTheme.titleMedium),
            for (final row in _rows[clip.id] ?? const <ClipComment>[]) ...[
              ListTile(
                title: Text(row.text),
                subtitle: Text(
                  '@${row.author.id} · ${sharedPositionLabel(Duration(milliseconds: int.parse(row.replayTime!)))}',
                ),
                leading: _poster(
                  clip,
                  Duration(milliseconds: int.parse(row.replayTime!)),
                ),
                trailing: IconButton(
                  tooltip: 'この発見を共有',
                  icon: const Icon(Icons.ios_share),
                  onPressed: _sharing ? null : () => _share(clip, row),
                ),
                onTap: () => widget.openReplay(row.discoveryLink(clip.id)!),
              ),
              if (row.replyTo case final parent?)
                Align(
                  key: ValueKey((clip.id, row.id, parent)),
                  alignment: Alignment.centerLeft,
                  child: ParentDiscoveryButton(
                    api: widget.api,
                    clip: clip.id,
                    parent: parent,
                    openReplay: widget.openReplay,
                  ),
                ),
            ],
            if (_failures.contains(clip.id) ||
                (_next[clip.id] ?? '').isNotEmpty)
              TextButton(
                onPressed: _busy || _loading.contains(clip.id)
                    ? null
                    : () => _loadClip(clip),
                child: Text(
                  _failures.contains(clip.id) ? 'この作品を再読み込み' : 'この作品の発見をもっと見る',
                ),
              ),
          ],
          if (_busy || _loading.isNotEmpty) const LinearProgressIndicator(),
          if (!_busy &&
              !_catalogFailed &&
              _failures.isEmpty &&
              _next.values.every((cursor) => cursor.isEmpty) &&
              _rows.values.every((rows) => rows.isEmpty)) ...[
            if (_clips.isEmpty)
              const Text('公開作品はまだありません')
            else ...[
              Text(
                '作品を選んで、最初の発見を残す',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (final clip in _clips.values)
                ListTile(
                  leading: _poster(clip, clip.featuredReplay?.position),
                  title: Text(clip.title),
                  subtitle: clip.featuredReplay == null
                      ? null
                      : Text(clip.featuredReplay!.label),
                  onTap: () => widget.openReplay(
                    clipLink(
                      Uri.base,
                      clip.id,
                      position: clip.featuredReplay?.position,
                    ),
                  ),
                ),
            ],
          ],
          if (!_busy && _hasMore)
            OutlinedButton(
              onPressed: _loading.isEmpty ? _loadWorks : null,
              child: Text(_catalogFailed ? '作品の読み込みを再試行' : 'ほかの作品の発見を見る'),
            ),
        ],
      ),
    ),
  );
}
