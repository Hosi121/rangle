import 'package:web/web.dart' as web;

String? sharedArrivalPoster(String clipId, String revision, Duration position) {
  final image = web.document.querySelector('#rangle-share-arrival > img');
  final path = image?.getAttribute('src');
  return path ==
          '/demo/share/$clipId/$revision-${position.inMilliseconds}ms.jpg'
      ? path
      : null;
}

Map<String, Object>? sharedArrivalPausedModel(
  String clipId,
  String revision,
  Duration position,
) {
  final poster = sharedArrivalPoster(clipId, revision, position);
  if (poster == null) return null;
  final arrival = web.document.getElementById('rangle-share-arrival');
  final expected = poster.replaceFirst(RegExp(r'\.jpg$'), '.rgs');
  if (arrival?.getAttribute('data-paused-url') != expected) return null;
  final frame = int.tryParse(arrival?.getAttribute('data-paused-frame') ?? '');
  final size = int.tryParse(arrival?.getAttribute('data-paused-bytes') ?? '');
  final sha = arrival?.getAttribute('data-paused-sha256');
  final sourceSha = arrival?.getAttribute('data-paused-source-sha256');
  final digest = RegExp(r'^[0-9a-f]{64}$');
  if (frame == null ||
      frame < 0 ||
      size == null ||
      size <= 32 ||
      size > 12 * 1024 * 1024 ||
      sha == null ||
      sourceSha == null ||
      !digest.hasMatch(sha) ||
      !digest.hasMatch(sourceSha)) {
    return null;
  }
  return {
    'url': expected,
    'frame': frame,
    'size_bytes': size,
    'sha256': sha,
    'sourceSha256': sourceSha,
  };
}

void dismissShareArrival() {
  web.document
      .getElementById('rangle-share-arrival')
      ?.setAttribute('hidden', '');
}
