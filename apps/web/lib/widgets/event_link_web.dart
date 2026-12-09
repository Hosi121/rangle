import 'package:web/web.dart' as web;

bool openEventLink(Uri url) {
  web.window.open(url.toString(), '_blank', 'noopener,noreferrer');
  // A no-opener navigation can return null even when the tab opens.
  return true;
}

void openEventHighlights(Uri page) =>
    web.window.location.assign(page.toString());
