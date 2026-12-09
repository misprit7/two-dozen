import 'package:flutter/foundation.dart';

import 'engine/generator.dart';

/// Builds a pool in a background isolate.
Future<List<RankedHand>> runPool(PoolRequest request) => compute(buildPool, request);
