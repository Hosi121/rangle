import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

import 'share_clip.dart';

web.ShareData _shareData(String title, Uri link, {web.File? image}) {
  final message = replayShareMessage(link);
  final data = web.ShareData(title: title, url: link.toString());
  if (message != null) data.text = message;
  if (image != null) data.files = [image].toJS;
  return data;
}

bool canShare(String title, Uri url) {
  try {
    return web.window.navigator.canShare(_shareData(title, url));
  } catch (_) {
    return false;
  }
}

const _png = 'image/png';

bool _canShareImage(web.File file, String title, Uri url) {
  final files = [file].toJS;
  try {
    return web.window.navigator.canShare(web.ShareData(files: files)) &&
        web.window.navigator.canShare(_shareData(title, url, image: file));
  } catch (_) {
    return false;
  }
}

class WebReplayShareImage implements ReplayShareImage {
  WebReplayShareImage(web.Blob blob, String name)
    : _file = web.File(
        <web.BlobPart>[blob].toJS,
        name,
        web.FilePropertyBag(type: _png),
      );

  final web.File _file;

  @override
  Future<Uint8List?> previewBytes() async {
    // The selected camera can still be shared as a file when the PNG exceeds
    // the in-app preview budget.
    if (_file.size > 4 << 20) return null;
    return (await _file.arrayBuffer().toDart).toDart.asUint8List();
  }

  @override
  bool canShare(String title, Uri link) => _canShareImage(_file, title, link);

  @override
  Future<ShareResult> share(String title, Uri link) async {
    // The file is already prepared so navigator.share runs in the tap handler.
    final data = _shareData(title, link, image: _file);
    try {
      await web.window.navigator.share(data).toDart;
      return ShareResult.shared;
    } catch (error) {
      if (_cancelled(error)) return ShareResult.cancelled;
      rethrow;
    }
  }

  @override
  void download() {
    final url = web.URL.createObjectURL(_file);
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = _file.name;
    web.document.body?.append(anchor);
    try {
      anchor.click();
    } finally {
      anchor.remove();
      Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
    }
  }
}

bool _cancelled(Object error) {
  try {
    final jsError = error as JSObject;
    return jsError.isA<web.DOMException>() &&
        (jsError as web.DOMException).name == 'AbortError';
  } catch (_) {
    return false;
  }
}

Future<ShareResult> share(String title, Uri url) async {
  final data = _shareData(title, url);
  try {
    if (web.window.navigator.canShare(data)) {
      await web.window.navigator.share(data).toDart;
      return ShareResult.shared;
    }
  } catch (error) {
    if (_cancelled(error)) return ShareResult.cancelled;
  }
  await Clipboard.setData(ClipboardData(text: url.toString()));
  return ShareResult.copied;
}
