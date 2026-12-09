import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rangle_web/viewer/thumbnail_source.dart';
import 'package:rangle_web/widgets/clip_poster.dart';

class _Frames implements ThumbnailSource {
  final List<Duration> decoded;
  _Frames(this.decoded);
  @override
  Future<Uint8List?> frame(Duration position) async {
    decoded.add(position);
    return Uint8List.fromList([position.inMilliseconds]);
  }

  @override
  void dispose() {}
}

void main() {
  test('two moments in one clip retain separate cached thumbnails', () async {
    final decoded = <Duration>[];
    var created = 0;
    final queue = ClipPosterQueue((_) {
      created++;
      return _Frames(decoded);
    });
    addTearDown(queue.dispose);
    final uri = Uri.parse('https://example.test/preview.webm');
    Future<Uint8List?> read(int ms) =>
        queue.load(uri, Duration(milliseconds: ms), () => true);
    final first = read(0);
    final later = read(120);
    expect(await first, [0]);
    expect(await later, [120]);
    expect(await read(0), [0]);
    expect(decoded, [Duration.zero, const Duration(milliseconds: 120)]);
    expect(created, 1);
  });
}
