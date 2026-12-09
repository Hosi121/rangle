String? configuredPilotClip() => null;
String? configuredRelatedEvent() => null;
String? configuredNextReplay() => null;
String? configuredNextReplayTitle() => null;
String? configuredNextReplayPoster() => null;
String? configuredEventReplayProgress() => null;

Future<void> reportStage(
  String clipId,
  String stage,
  String source,
  String entry, {
  String? outcome,
  String? waitBucket,
  String? shareTarget,
  bool orbitTracking = false,
}) async {}
