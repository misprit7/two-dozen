import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:two_dozen/engine/countdown.dart';
import 'package:two_dozen/engine/frac.dart';

/// Replays a solution against the round, checking every step is a legal move.
int replay(CountdownRound round, CountdownSolution s) {
  final pool = List.of(round.numbers);
  for (final step in s.steps) {
    expect(pool.remove(step.a.n), isTrue, reason: '$step uses a number that is not there');
    expect(pool.remove(step.b.n), isTrue, reason: '$step uses a number that is not there');
    expect(step.op.apply(step.a, step.b), step.result);
    expect(countdownMoveError(step.result), isNull);
    pool.add(step.result.n);
  }
  expect(pool.contains(s.value), isTrue);
  return s.value;
}

void main() {
  test('deals six numbers with the requested number of large ones', () {
    final rng = Random(1);
    for (var large = 0; large <= 4; ++large) {
      for (var i = 0; i < 50; ++i) {
        final r = dealCountdown(large, rng);
        expect(r.numbers.length, 6);
        expect(r.numbers.where((n) => n > 10).length, large);
        expect(r.numbers.where((n) => n > 10).toSet().length, large); // one of each large
        for (var v = 1; v <= 10; ++v) {
          expect(r.numbers.where((n) => n == v).length, lessThanOrEqualTo(2));
        }
        expect(r.target, inInclusiveRange(101, 999));
      }
    }
  });

  test('scores 10 for exact, 7 within 5, 5 within 10', () {
    expect([0, 1, 5, 6, 10, 11].map(countdownPoints), [10, 7, 7, 5, 5, 0]);
  });

  test('only positive whole numbers are allowed', () {
    expect(countdownMoveError(Frac(7)), isNull);
    expect(countdownMoveError(Frac(7, 2)), isNotNull);
    expect(countdownMoveError(Frac(0)), isNotNull);
    expect(countdownMoveError(Frac(-3)), isNotNull);
  });

  test('solver finds exact solutions and they replay legally', () {
    // A well-known one: 952 from 25 50 75 100 3 6.
    const famous = CountdownRound([25, 50, 75, 100, 3, 6], 952);
    expect(replay(famous, solveCountdown(famous)), 952);

    const short = CountdownRound([100, 4, 7, 2, 9, 1], 107);
    final s = solveCountdown(short);
    expect(replay(short, s), 107);
    expect(s.steps.length, 1); // 100 + 7
  });

  test('solver returns the closest value when the target is out of reach', () {
    const round = CountdownRound([1, 1, 2, 2, 3, 3], 999);
    final s = solveCountdown(round);
    expect(s.value, lessThan(999));
    expect(replay(round, s), 81); // the most these make: 3 × 3 × (2 + 1) × (2 + 1)
  });

  test('random rounds always replay legally and are usually exact', () {
    final rng = Random(7);
    var exact = 0;
    for (var i = 0; i < 40; ++i) {
      final round = dealCountdown(i % 5, rng);
      final s = solveCountdown(round);
      final v = replay(round, s);
      if (v == round.target) ++exact;
    }
    expect(exact, greaterThan(25));
  });
}
