import '../viewer/playback_state.dart';
import '../viewer/replay_camera.dart';
import 'sports_context.dart';

class FeaturedReplay {
  const FeaturedReplay({
    required this.position,
    required this.label,
    this.camera,
  });

  final Duration position;
  final String label;
  final ReplayCamera? camera;
}

/// Feed metadata is separate from media rendering and the transport manifest.
class Clip {
  const Clip({
    required this.id,
    required this.title,
    required this.sport,
    required this.description,
    this.previewUrl,
    this.previewFrameRate,
    this.replayFocusSubject,
    this.sceneUrl,
    this.manifestUrl,
    this.codec,
    this.tags = const [],
    this.revision = '',
    this.replayViewRevision,
    this.featuredReplay,
    this.playbackMapping,
    this.context,
    this.eventHighlightsUrl,
  });

  final SportsContext? context;
  final Uri? eventHighlightsUrl;
  final String id;
  final String title;
  final String sport;
  final String description;
  final List<String> tags;
  final String revision;
  final String? replayViewRevision;
  final FeaturedReplay? featuredReplay;
  String get sharedViewRevision => replayViewRevision ?? revision;
  bool acceptsSharedView(String viewRevision) =>
      viewRevision == revision || viewRevision == sharedViewRevision;
  final PreviewSceneMapping? playbackMapping;

  /// Ordinary, browser-playable video. Never a Gaussian transport payload.
  final Uri? previewUrl;
  final double? previewFrameRate;
  final String? replayFocusSubject;
  final Uri? sceneUrl;
  final Uri? manifestUrl;
  final String? codec;

  /// A segmented clip must never present only its first scene as the full clip.
  Uri? get freeViewUrl {
    if (codec == 'rangle-temporal-rgs1-segments-v1') {
      return manifestUrl;
    }
    if (codec == 'rangle-temporal-rgs1' && manifestUrl != null) {
      return manifestUrl;
    }
    return sceneUrl;
  }
}
