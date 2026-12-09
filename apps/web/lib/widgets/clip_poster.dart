import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../viewer/thumbnail_source.dart';

/// Only one dedicated video decoder; 48 small JPEGs, and no GS/player instances.
class ClipPosterQueue {
  ClipPosterQueue(this.create);
  final ThumbnailSource Function(Uri) create;
  final _cache = <(Uri, Duration), Uint8List?>{};
  Future<void> _tail = Future.value();
  ThumbnailSource? _active;
  Uri? _activeUri;
  int _pending = 0;
  int _epoch = 0;
  bool _disposed = false;
  Future<Uint8List?> load(Uri uri, Duration position, bool Function() wanted) {
    final key = (uri, position);
    final result = Completer<Uint8List?>(), epoch = _epoch;
    _pending++;
    _tail = _tail
        .then((_) async {
          if (_disposed || epoch != _epoch || !wanted()) {
            result.complete(null);
            return;
          }
          if (_cache.containsKey(key)) {
            result.complete(_cache[key]);
            return;
          }
          Uint8List? image;
          try {
            if (_activeUri != uri) {
              _release();
              _active = create(uri);
              _activeUri = uri;
            }
            image = await _active!.frame(position);
          } on Object {
            // Unsupported/CORS-blocked previews retain the ordinary video tile.
          }
          if (image == null) _release();
          if (!_disposed && epoch == _epoch && wanted()) {
            _cache[key] = image;
            if (_cache.length > 48) _cache.remove(_cache.keys.first);
            result.complete(image);
          } else {
            result.complete(null);
          }
        })
        .whenComplete(() {
          if (--_pending == 0) _release();
        });
    return result.future;
  }

  void _release() {
    _active?.dispose();
    _active = null;
    _activeUri = null;
  }

  void invalidate() {
    _epoch++;
    _release();
  }

  void dispose() {
    _disposed = true;
    invalidate();
    _cache.clear();
  }
}

class ClipPoster extends StatefulWidget {
  const ClipPoster({
    required this.uri,
    required this.queue,
    this.position = const Duration(milliseconds: 1),
    super.key,
  });
  final Uri? uri;
  final ClipPosterQueue queue;
  final Duration position;
  @override
  State<ClipPoster> createState() => _ClipPosterState();
}

class _ClipPosterState extends State<ClipPoster> {
  Uint8List? _image;
  int _version = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ClipPoster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri ||
        oldWidget.position != widget.position ||
        oldWidget.queue != widget.queue) {
      _image = null;
      _load();
    }
  }

  void _load() {
    final uri = widget.uri, version = ++_version;
    if (uri == null) return;
    unawaited(
      widget.queue
          .load(uri, widget.position, () => mounted && version == _version)
          .then((image) {
            if (mounted && version == _version) setState(() => _image = image);
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Center(child: Icon(Icons.play_circle_outline, size: 36)),
    );
    return _image == null
        ? fallback
        : Image.memory(
            _image!,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => fallback,
          );
  }
}
