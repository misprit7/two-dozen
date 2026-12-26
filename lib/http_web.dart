import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Sends a request and returns the status code and body.
Future<(int, String)> httpSend(String method, Uri uri, Map<String, String> headers, [String? body]) async {
  final h = web.Headers();
  headers.forEach((name, value) => h.append(name, value));
  final init = web.RequestInit(method: method, headers: h);
  if (body != null) init.body = body.toJS;
  final response = await web.window.fetch(uri.toString().toJS, init).toDart;
  final text = await response.text().toDart;
  return (response.status, text.toDart);
}
