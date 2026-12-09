import 'dart:ui';

import 'package:web/web.dart' as web;

/// Matches the page behind the app (which shows around the status bar on phones)
/// and the browser's theme colour to the app bar. web/index.html reapplies the
/// saved colour on the next launch before Flutter has started.
void setChromeColor(Color color) {
  final hex = '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';
  web.document.querySelector('meta[name="theme-color"]')?.setAttribute('content', hex);
  (web.document.documentElement as web.HTMLElement?)?.style.backgroundColor = hex;
  web.document.body?.style.backgroundColor = hex;
  try {
    web.window.localStorage.setItem('chromeColor', hex);
  } catch (_) {
    // Storage can be unavailable (private browsing); the colour just won't persist.
  }
}
