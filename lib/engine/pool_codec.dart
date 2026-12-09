import 'frac.dart';
import 'generator.dart';
import 'solver.dart';

/// JSON forms of pool requests and results, for passing to and from the web worker.

Map<String, Object> encodeRequest(PoolRequest r) =>
    {'target': r.target, 'cards': r.cards, 'useAll': r.useAll, 'deals': r.deals, 'seed': r.seed};

PoolRequest decodeRequest(Map<String, dynamic> j) => PoolRequest(
      j['target'] as String,
      j['cards'] as int,
      j['useAll'] as bool,
      deals: j['deals'] as int,
      seed: j['seed'] as int,
    );

List<Object> encodePool(List<RankedHand> pool) => [
      for (final h in pool)
        [
          h.hand,
          h.score,
          [
            for (final s in h.solution) ['${s.a}', s.op.index, '${s.b}', '${s.result}']
          ],
        ],
    ];

List<RankedHand> decodePool(List<dynamic> j) => [
      for (final h in j)
        RankedHand(
          List<int>.from(h[0] as List),
          (h[1] as num).toDouble(),
          [
            for (final s in h[2] as List)
              Step(Frac.tryParse(s[0] as String)!, Op.values[s[1] as int], Frac.tryParse(s[2] as String)!,
                  Frac.tryParse(s[3] as String)!),
          ],
        ),
    ];
