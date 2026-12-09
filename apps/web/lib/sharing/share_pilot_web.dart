import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

String? configuredPilotClip() => web.document
    .querySelector('meta[name="rangle-share-pilot"]')
    ?.getAttribute('content');

String? configuredRelatedEvent() => web.document
    .querySelector('meta[name="rangle-related-event"]')
    ?.getAttribute('content');

String? configuredNextReplay() => web.document
    .querySelector('meta[name="rangle-next-replay"]')
    ?.getAttribute('content');

String? configuredNextReplayTitle() => web.document
    .querySelector('meta[name="rangle-next-replay-title"]')
    ?.getAttribute('content');

String? configuredNextReplayPoster() => web.document
    .querySelector('meta[name="rangle-next-replay-poster"]')
    ?.getAttribute('content');

String? configuredEventReplayProgress() => web.document
    .querySelector('meta[name="rangle-event-replay-progress"]')
    ?.getAttribute('content');

Future<void> reportStage(
  String clipId,
  String stage,
  String source,
  String entry, {
  String? outcome,
  String? waitBucket,
  String? shareTarget,
  bool orbitTracking = false,
}) async {
  final channel = web.document
      .querySelector('meta[name="rangle-event-channel"]')
      ?.getAttribute('content');
  final headers = web.Headers()..set('Content-Type', 'application/json');
  await web.window
      .fetch(
        '/api/v1/share-pilot/events'.toJS,
        web.RequestInit(
          method: 'POST',
          headers: headers,
          body: jsonEncode({
            'clip_id': clipId,
            'stage': stage,
            'source': source,
            'entry': entry,
            'outcome': ?outcome,
            'wait_bucket': ?waitBucket,
            'share_target': ?shareTarget,
            if (orbitTracking) 'orbit_tracking': true,
            if (channel == 'sns' ||
                channel == 'qr' ||
                channel == 'share' ||
                channel == 'next' ||
                channel == 'feed' ||
                channel == 'event-share')
              'channel': channel,
          }).toJS,
          credentials: 'omit',
          mode: 'same-origin',
          redirect: 'error',
          referrerPolicy: 'no-referrer',
          keepalive: true,
        ),
      )
      .toDart;
}
