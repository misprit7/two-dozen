import 'dart:convert';
import 'dart:io';

/// Sends a request and returns the status code and body.
Future<(int, String)> httpSend(String method, Uri uri, Map<String, String> headers, [String? body]) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, uri);
    headers.forEach((name, value) => request.headers.set(name, value));
    if (body != null) request.add(utf8.encode(body));
    final response = await request.close();
    return (response.statusCode, await response.transform(utf8.decoder).join());
  } finally {
    client.close();
  }
}
