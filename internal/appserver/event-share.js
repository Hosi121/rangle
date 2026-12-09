(() => {
  const shareButton = document.getElementById('event-share');
  const copyButton = document.getElementById('event-copy');
  const details = document.getElementById('event-share-link');
  const input = details.querySelector('input');
  const status = document.getElementById('event-share-status');
  const data = { title: document.title, url: input.value };
  const nativeShare = typeof navigator.share === 'function' &&
    (typeof navigator.canShare !== 'function' || navigator.canShare({ url: data.url }));

  details.hidden = true;
  shareButton.hidden = !nativeShare;
  copyButton.hidden = false;
  if (nativeShare) copyButton.textContent = 'リンクをコピー';

  function message(text) {
    status.textContent = text;
    status.hidden = false;
  }

  async function shareLink(event, native) {
    if (!event.isTrusted || copyButton.disabled) return;
    shareButton.disabled = copyButton.disabled = true;
    status.hidden = true;
    try {
      if (native) await navigator.share(data);
      else await navigator.clipboard.writeText(data.url);
      details.hidden = true;
      details.open = false;
      message(native ? '端末の共有に渡しました。' : '大会リンクをコピーしました。');
      document.dispatchEvent(new CustomEvent('rangle-event-page-link-shared', {
        detail: native ? 'event_page_link_handed_off' : 'event_page_link_copied',
      }));
    } catch (error) {
      if (native && error?.name === 'AbortError') return;
      details.hidden = false;
      details.open = true;
      message('表示した大会リンクをコピーできます。');
      input.focus();
      input.select();
    } finally {
      shareButton.disabled = copyButton.disabled = false;
    }
  }

  if (nativeShare) shareButton.addEventListener('click', event => shareLink(event, true));
  copyButton.addEventListener('click', event => shareLink(event, false));
})();
