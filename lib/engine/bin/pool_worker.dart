import 'dart:convert';
import 'dart:js_interop';

import 'package:two_dozen/engine/generator.dart';
import 'package:two_dozen/engine/pool_codec.dart';
import 'package:web/web.dart' as web;

/// Web worker that builds puzzle pools off the UI thread (the web has no isolates).
/// tool/build_web.sh compiles it to pool_worker.js; lib/pool_runner_web.dart talks to it.
void main() {
  final scope = globalContext as web.DedicatedWorkerGlobalScope;
  scope.onmessage = ((web.MessageEvent event) {
    final message = jsonDecode((event.data as JSString).toDart) as Map<String, dynamic>;
    final pool = buildPool(decodeRequest(message['request'] as Map<String, dynamic>));
    scope.postMessage(jsonEncode({'id': message['id'], 'pool': encodePool(pool)}).toJS);
  }).toJS;
}
