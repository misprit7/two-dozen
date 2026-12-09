import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'engine/generator.dart';
import 'engine/pool_codec.dart';

web.Worker? _worker;
bool _unavailable = false;
int _nextId = 0;
final _pending = <int, (PoolRequest, Completer<List<RankedHand>>)>{};

/// Builds a pool in the pool_worker.js web worker so the UI stays responsive,
/// or on the UI thread if the worker can't be used (e.g. under `flutter run`,
/// which doesn't build it).
Future<List<RankedHand>> runPool(PoolRequest request) {
  final worker = _unavailable ? null : (_worker ??= _start());
  if (worker == null) return compute(buildPool, request);
  final id = _nextId++;
  final completer = Completer<List<RankedHand>>();
  _pending[id] = (request, completer);
  worker.postMessage(jsonEncode({'id': id, 'request': encodeRequest(request)}).toJS);
  return completer.future;
}

web.Worker? _start() {
  try {
    return web.Worker('pool_worker.js'.toJS)
      ..onmessage = ((web.MessageEvent event) {
        final message = jsonDecode((event.data as JSString).toDart) as Map<String, dynamic>;
        _pending.remove(message['id'])?.$2.complete(decodePool(message['pool'] as List));
      }).toJS
      ..onerror = ((web.Event _) {
        // Give up on the worker and redo whatever it still owed us here.
        _unavailable = true;
        _worker = null;
        final owed = _pending.values.toList();
        _pending.clear();
        for (final (request, completer) in owed) {
          completer.complete(compute(buildPool, request));
        }
      }).toJS;
  } catch (_) {
    _unavailable = true;
    return null;
  }
}
