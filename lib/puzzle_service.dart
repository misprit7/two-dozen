import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'engine/countdown.dart';
import 'engine/frac.dart';
import 'engine/generator.dart';
import 'engine/solver.dart';
import 'engine/target_tiers.dart';
import 'pool_runner_stub.dart' if (dart.library.js_interop) 'pool_runner_web.dart';
import 'settings.dart';

class Puzzle {
  final List<int> hand;
  final Frac target;
  final List<Step> solution;

  /// Where this hand sits in its pool, 0 = easiest, 1 = hardest.
  final double percentile;

  /// Position in the deck (1-based) and its size, when going through every puzzle once.
  final int? deckIndex;
  final int? deckSize;

  const Puzzle(this.hand, this.target, this.solution, this.percentile, {this.deckIndex, this.deckSize});
}

/// A shuffled run through every hand in a difficulty range, saved between sessions.
class _Deck {
  final String key;
  final List<String> order;
  int pos;
  _Deck(this.key, this.order, this.pos);
}

class NoPuzzleException implements Exception {
  final String message;
  const NoPuzzleException(this.message);
  @override
  String toString() => message;
}

/// Hands out puzzles matching the current settings, building pools of ranked
/// hands off the UI thread and prefetching the next puzzle.
class PuzzleService {
  final AppSettings _store;
  final Random _rng = Random();
  _Deck? _deck;
  final Map<String, List<RankedHand>> _pools = {};
  final Map<String, Future<List<RankedHand>>> _building = {};
  Future<Puzzle>? _prefetched;
  String? _prefetchKey;

  static const _maxPools = 24;
  static const _dealsPerBatch = 30;
  static const _maxBatches = 4;

  PuzzleService(this._store);

  Future<Puzzle> next(Settings s) {
    final f = _prefetched;
    final key = _prefetchKey;
    _prefetched = null;
    _prefetchKey = null;
    final puzzle = f != null && key == s.puzzleKey ? f : _generate(s.copy());
    if (!s.effectiveShuffleAll) return puzzle;
    // Handing a deck puzzle out moves the deck on, so the prefetch sees the one after.
    return puzzle.then((p) {
      _advanceDeck();
      return p;
    });
  }

  /// Starts generating the puzzle after this one in the background.
  void prefetch(Settings s) {
    _prefetchKey = s.puzzleKey;
    _prefetched = _generate(s.copy())..ignore();
  }

  /// Starts the deck over in a new order, beginning with a different puzzle
  /// from the one that was last handed out.
  void restartDeck() {
    final deck = _deck;
    if (deck == null) return;
    final order = deck.order;
    final current = order[(deck.pos > 0 ? deck.pos : order.length) - 1];
    final wasFresh = deck.pos == 0;
    order.shuffle(_rng);
    // Right after a wrap the last puzzle handed out isn't tracked by position,
    // so only the mid-run case can be kept from repeating.
    if (!wasFresh && order.length > 1 && order.first == current) {
      order[0] = order.last;
      order[order.length - 1] = current;
    }
    deck.pos = 0;
    _saveDeck(deck);
    _prefetched = null;
    _prefetchKey = null;
  }

  /// Every four-card hand that makes [target] using all of them, for leaderboard runs.
  Future<List<String>> handIds(Frac target) async => [for (final h in await _pool(target, 4, true)) _deckId(h)];

  /// The puzzle for one of [handIds].
  Future<Puzzle> hand(Frac target, String id) async {
    final pool = await _pool(target, 4, true);
    final i = pool.indexWhere((h) => _deckId(h) == id);
    final percentile = pool.length == 1 ? 0.5 : i / (pool.length - 1);
    return Puzzle(List.of(pool[i].hand)..shuffle(_rng), target, pool[i].solution, percentile);
  }

  Future<Puzzle> _generate(Settings s) async {
    if (s.countdown) {
      final round = dealCountdown(s.countdownLarge, _rng);
      return Puzzle(round.numbers, Frac(round.target), const [], 0.5);
    }
    if (s.effectiveShuffleAll) return _fromDeck(s);
    final attempts = s.randomTarget ? 6 : 1;
    for (var attempt = 0; attempt < attempts; ++attempt) {
      final target = s.randomTarget ? _randomTarget(s) : s.fixedTarget;
      final pool = await _pool(target, s.cards, s.effectiveUseAll);
      if (pool.isEmpty) continue;
      final i = pickIndex(pool.length, s.minDifficulty, s.maxDifficulty, _rng);
      final r = pool[i];
      final percentile = pool.length == 1 ? 0.5 : i / (pool.length - 1);
      if (s.cards > 4) {
        // Sampled pools: don't repeat hands, top up in the background when low.
        pool.removeAt(i);
        if (pool.length < 12) _refill(target, s.cards, s.effectiveUseAll);
      }
      return Puzzle(List.of(r.hand)..shuffle(_rng), target, r.solution, percentile);
    }
    final mode = s.effectiveUseAll ? 'using all ${s.cards} cards' : 'with ${s.cards} cards';
    throw NoPuzzleException(s.randomTarget
        ? 'Couldn\'t generate a puzzle right now — try again.'
        : 'No hands found that make ${s.fixedTarget} $mode. Try a different target or more cards.');
  }

  Future<Puzzle> _fromDeck(Settings s) async {
    final target = s.fixedTarget;
    final pool = await _pool(target, s.cards, s.effectiveUseAll);
    if (pool.isEmpty) {
      throw NoPuzzleException('No hands found that make $target with ${s.cards} cards. Try a different target.');
    }
    final deck = _deckFor(s, pool);
    final i = pool.indexWhere((h) => _deckId(h) == deck.order[deck.pos]);
    final r = pool[i];
    final percentile = pool.length == 1 ? 0.5 : i / (pool.length - 1);
    return Puzzle(List.of(r.hand)..shuffle(_rng), target, r.solution, percentile,
        deckIndex: deck.pos + 1, deckSize: deck.order.length);
  }

  static String _deckId(RankedHand h) => h.hand.join(',');

  /// The saved deck for these settings, or a freshly shuffled one if there is
  /// none or it no longer matches the hands in the difficulty range.
  _Deck _deckFor(Settings s, List<RankedHand> pool) {
    final key = 'deck:${s.fixedTarget}|${s.cards}|${s.effectiveUseAll}|${s.minDifficulty}|${s.maxDifficulty}';
    final current = _deck;
    if (current != null && current.key == key) return current;
    final (a, b) = pickRange(pool.length, s.minDifficulty, s.maxDifficulty);
    final ids = {for (final h in pool.sublist(a, b)) _deckId(h)};
    try {
      final saved = jsonDecode(_store.getStringSetting(key, '')) as Map<String, dynamic>;
      final order = List<String>.from(saved['order'] as List);
      final pos = saved['pos'] as int;
      if (order.length == ids.length && ids.containsAll(order) && pos >= 0 && pos < order.length) {
        return _deck = _Deck(key, order, pos);
      }
    } catch (_) {
      // Nothing saved yet, or not in a shape we understand: start over.
    }
    final deck = _Deck(key, ids.toList()..shuffle(_rng), 0);
    _saveDeck(deck);
    return _deck = deck;
  }

  void _advanceDeck() {
    final deck = _deck;
    if (deck == null) return;
    if (++deck.pos == deck.order.length) {
      deck.order.shuffle(_rng);
      deck.pos = 0;
    }
    _saveDeck(deck);
  }

  void _saveDeck(_Deck deck) => _store.setStringSetting(deck.key, jsonEncode({'order': deck.order, 'pos': deck.pos}));

  Frac _randomTarget(Settings s) {
    final tiers = targetTiers['${s.cards}/${s.effectiveUseAll ? 'all' : 'any'}']!;
    // Fall back to the nearest non-empty tier.
    for (var d = 0; d < tiers.length; ++d) {
      for (final t in [s.targetTier.index - d, s.targetTier.index + d]) {
        if (t >= 0 && t < tiers.length && tiers[t].isNotEmpty) {
          return Frac.tryParse(tiers[t][_rng.nextInt(tiers[t].length)])!;
        }
      }
    }
    return classicTarget;
  }

  String _key(Frac target, int cards, bool useAll) => '$target|$cards|$useAll';

  Future<List<RankedHand>> _pool(Frac target, int cards, bool useAll) async {
    final key = _key(target, cards, useAll);
    final existing = _pools.remove(key);
    if (existing != null && existing.isNotEmpty) {
      _pools[key] = existing; // mark most recently used
      return existing;
    }
    final building = _building[key];
    if (building != null) return building;

    final future = () async {
      var pool = <RankedHand>[];
      // Rare targets may need several batches of deals before anything solvable turns up.
      for (var batch = 0; batch < (cards == 4 ? 1 : _maxBatches) && pool.length < 3; ++batch) {
        pool = _merge(pool, await _build(target, cards, useAll));
      }
      _pools[key] = pool;
      while (_pools.length > _maxPools) {
        _pools.remove(_pools.keys.first);
      }
      return pool;
    }();
    _building[key] = future;
    try {
      return await future;
    } finally {
      _building.remove(key);
    }
  }

  Future<List<RankedHand>> _build(Frac target, int cards, bool useAll) {
    return runPool(PoolRequest('$target', cards, useAll, deals: _dealsPerBatch, seed: _rng.nextInt(1 << 30)));
  }

  void _refill(Frac target, int cards, bool useAll) {
    final key = _key(target, cards, useAll);
    if (_building.containsKey(key)) return;
    final future = _build(target, cards, useAll).then((more) {
      final pool = _pools[key];
      if (pool != null) {
        final merged = _merge(pool, more);
        pool
          ..clear()
          ..addAll(merged);
      }
      return pool ?? more;
    });
    _building[key] = future;
    future.whenComplete(() => _building.remove(key)).ignore();
  }

  List<RankedHand> _merge(List<RankedHand> a, List<RankedHand> b) {
    final seen = {for (final h in a) handKey(h.hand)};
    return [...a, ...b.where((h) => seen.add(handKey(h.hand)))]..sort((x, y) => x.score.compareTo(y.score));
  }
}
