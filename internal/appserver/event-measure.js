(() => {
  const organizer = document.querySelector('meta[name="rangle-organizer-pilot"]');
  const { eventId, channel } = (organizer ?? document.body).dataset;
  if (!eventId) return;
  const sent = new Set();
  const visible = () => !document.hidden && !document.prerendering;

  function report(stage, clipId) {
    const key = clipId ? `${stage}:${clipId}` : stage;
    if (sent.has(key)) return;
    sent.add(key);
    void fetch('/api/v1/share-pilot/events', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ event_id: eventId, stage, channel, clip_id: clipId }),
      credentials: 'omit', mode: 'same-origin', redirect: 'error',
      referrerPolicy: 'no-referrer', keepalive: true,
    }).catch(() => {});
  }

  const view = () => {
    if (visible()) report(organizer ? 'organizer_page_viewed' : 'page_viewed');
  };
  view();
  document.addEventListener('visibilitychange', view);
  document.addEventListener('prerenderingchange', view);
  document.addEventListener('click', select);
  document.addEventListener('auxclick', select);

  if (organizer) {
    document.getElementById('organizer-measurement-note')?.removeAttribute('hidden');
    document.addEventListener('rangle-organizer-checked', () => {
      if (visible()) report('organizer_check_shown');
    });
    document.addEventListener('rangle-organizer-download-started', () => {
      if (visible()) report('organizer_brief_download_started');
    });
    return;
  }

  document.addEventListener('rangle-event-page-link-shared', event => {
    if (event.detail === 'event_page_link_copied' || event.detail === 'event_page_link_handed_off') {
      report(event.detail);
    }
  });

  function select(event) {
    if (!event.isTrusted || event.defaultPrevented || !visible()) return;
    if (event.type === 'auxclick' && event.button !== 1) return;
    const link = event.target.closest?.('a[data-event-action]');
    if (link) report(link.dataset.eventAction, link.dataset.clipId);
  }
})();
