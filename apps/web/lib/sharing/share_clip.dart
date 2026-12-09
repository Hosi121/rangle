import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show StringCharacters;

import '../models/clip.dart';
import '../viewer/replay_camera.dart';
import 'share_fallback.dart'
    if (dart.library.js_interop) 'share_web.dart'
    as platform;

enum ShareResult { shared, copied, cancelled }

abstract class ReplayShareImage {
  Future<Uint8List?> previewBytes();
  bool canShare(String title, Uri link);
  Future<ShareResult> share(String title, Uri link);
  void download();
}

typedef MomentShareResult = void Function(
  ShareResult result, {
  required bool includesAngle,
});

typedef ClipShareAction = Future<ShareResult> Function(
  Clip clip, {
  Duration? position,
  SharedReplayView? view,
  String? eventChannel,
  String? discovery,
});
const _maxShareMilliseconds = 86400000;
final _revision = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
final _encodedCamera = RegExp(r'^[a-zA-Z0-9_-]{54}$');

class SharedReplayView {
  const SharedReplayView(this.revision, this.camera);

  final String revision;
  final ReplayCamera camera;

  String? toParameter() {
    if (!_revision.hasMatch(revision)) return null;
    final bytes = ByteData(ReplayCamera.valueCount * 4);
    for (var i = 0; i < ReplayCamera.valueCount; i++) {
      bytes.setFloat32(i * 4, camera.values[i], Endian.little);
    }
    final rounded = List.generate(
      ReplayCamera.valueCount,
      (i) => bytes.getFloat32(i * 4, Endian.little),
    );
    if (ReplayCamera.fromValues(rounded) == null) return null;
    return '$revision.${base64Url.encode(bytes.buffer.asUint8List()).split('=').first}';
  }
}

class ShareMoment {
  const ShareMoment(this.position, {this.view, this.captureImage});

  final Duration position;
  final SharedReplayView? view;
  final Future<ReplayShareImage?> Function()? captureImage;
}

SharedReplayView? parseSharedReplayView(Uri uri) {
  final ids = uri.queryParametersAll['clip'];
  final views = uri.queryParametersAll['view'];
  if (uri.path != '/demo/' ||
      ids == null ||
      ids.length != 1 ||
      parseSharedPosition(uri) == null ||
      views == null ||
      views.length != 1 ||
      views.single.length > 119) {
    return null;
  }
  final parts = views.single.split('.');
  if (parts.length != 2 ||
      !_revision.hasMatch(parts.first) ||
      !_encodedCamera.hasMatch(parts.last)) {
    return null;
  }
  final data = base64Url.decode('${parts.last}==');
  if (base64Url.encode(data) != '${parts.last}==') return null;
  final bytes = ByteData.sublistView(data);
  final camera = ReplayCamera.fromValues(
    List.generate(
      ReplayCamera.valueCount,
      (i) => bytes.getFloat32(i * 4, Endian.little),
    ),
  );
  return camera == null ? null : SharedReplayView(parts.first, camera);
}

Duration? parseSharedPosition(Uri uri) {
  final positions = uri.queryParametersAll['t'];
  if ((uri.queryParameters['clip'] ?? '').isEmpty ||
      positions == null ||
      positions.length != 1 ||
      !RegExp(r'^[0-9]{1,8}$').hasMatch(positions.single)) {
    return null;
  }
  final value = int.parse(positions.single);
  return value <= _maxShareMilliseconds ? Duration(milliseconds: value) : null;
}

String sharedPositionLabel(Duration position) {
  final seconds = (position.inMilliseconds / 1000)
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
  return '$seconds秒';
}

String? replayShareMessage(Uri link) {
  final position = parseSharedPosition(link);
  if (position == null) return null;
  final note = parseSharedDiscovery(link);
  if (note != null) return note;
  final label = sharedPositionLabel(position);
  return parseSharedReplayView(link) == null
      ? 'この瞬間を見て。$labelから。'
      : 'この角度から見て。$labelのところ。';
}

String? shareEventChannel(List<String>? channels) => switch (channels) {
  ['sns'] => 'sns',
  ['qr'] => 'qr',
  ['share'] => 'share',
  ['next'] => 'next',
  ['feed'] => 'feed',
  ['event-share'] => 'event-share',
  _ => null,
};

Uri clipLink(
  Uri base,
  String id, {
  Duration? position,
  bool fromShare = false,
  SharedReplayView? view,
  String? eventChannel,
  String? discovery,
}) {
  final includePosition =
      position != null &&
      position >= Duration.zero &&
      position.inMilliseconds <= _maxShareMilliseconds;
  final cameraParameter = includePosition ? view?.toParameter() : null;
  final channel = includePosition && fromShare && eventChannel != null
      ? shareEventChannel([eventChannel])
      : null;
  final note = discovery?.trim() ?? '';
  final link = base
      .replace(
        path: '/demo/',
        queryParameters: {
          'clip': id,
          if (includePosition) 't': position.inMilliseconds.toString(),
          if (includePosition && fromShare) 'via': 'share',
          'channel': ?channel,
          'view': ?cameraParameter,
        },
      )
      .removeFragment();
  if (!includePosition || !fromShare || note.isEmpty) return link;
  final encoded = base64Url.encode(utf8.encode(note)).replaceAll('=', '');
  return link.replace(
    queryParameters: {...link.queryParameters, 'note': encoded},
  );
}

String? discoveryReplyTarget(Uri uri, String clipId) {
  final id = uri.queryParametersAll['post']?.singleOrNull;
  if (uri.path != '/demo/' ||
      uri.queryParametersAll['via']?.singleOrNull != 'share' ||
      uri.queryParametersAll['clip']?.singleOrNull != clipId ||
      parseSharedPosition(uri) == null ||
      id == null ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
    return null;
  }
  return id;
}

String? parseSharedDiscovery(Uri uri) {
  if (uri.path != '/demo/' ||
      uri.queryParametersAll['via']?.singleOrNull != 'share' ||
      uri.queryParametersAll['clip']?.singleOrNull == null ||
      parseSharedPosition(uri) == null) {
    return null;
  }
  final encoded = uri.queryParametersAll['note']?.singleOrNull;
  if (encoded == null || encoded.length > 8192) return null;
  if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(encoded)) return null;
  try {
    final note = utf8
        .decode(base64Url.decode(base64Url.normalize(encoded)))
        .trim();
    return note.isEmpty ||
            note.characters.length > 140 ||
            note.contains(RegExp(r'[\x00-\x1f\x7f]'))
        ? null
        : note;
  } on FormatException {
    return null;
  }
}

Future<ShareResult> shareClip(
  Clip clip, {
  Duration? position,
  SharedReplayView? view,
  String? eventChannel,
  String? discovery,
}) => shareReplayLink(
  clip.title,
  clipLink(
    Uri.base,
    clip.id,
    position: position,
    fromShare: true,
    view: view,
    eventChannel: eventChannel,
    discovery: discovery,
  ),
);

Future<ShareResult> shareReplayLink(String title, Uri link) =>
    platform.share(title, link);

bool supportsDeviceShare(Clip clip, Uri url) =>
    platform.canShare(clip.title, url);
