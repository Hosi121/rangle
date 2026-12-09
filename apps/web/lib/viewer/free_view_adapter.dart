import 'viewer_adapter.dart';
import 'free_view_adapter_stub.dart'
    if (dart.library.js_interop) 'free_view_adapter_web.dart'
    as platform;

ViewerAdapter createFreeViewAdapter(Uri source) =>
    platform.createAdapter(source);

void Function()? prewarmFreeView(
  Uri source,
  String clipId,
  String revision,
  String codec, {
  required Uri preview,
  required Duration position,
  PreviewSceneMapping? mapping,
  bool metadataOnly = false,
  Map<String, Object>? pausedModel,
}) => platform.prewarm(
  source,
  clipId,
  revision,
  codec,
  preview: preview,
  position: position,
  mapping: mapping,
  metadataOnly: metadataOnly,
  pausedModel: pausedModel,
);

ViewerAdapter createLiveFreeViewAdapter(
  Uri source, {
  required List<String> origins,
  String? sha256,
}) => platform.createLiveAdapter(source, origins: origins, sha256: sha256);
