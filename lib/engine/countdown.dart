import 'dart:math';

import 'frac.dart';
import 'solver.dart';

/// The numbers game from the TV show Countdown: six numbers drawn from a few
/// large ones and a pile of small ones, a three-digit target, and half a minute.
/// Only positive whole numbers may appear along the way, not every number has
/// to be used, and getting close still scores.

const int countdownCards = 6;
const int countdownSeconds = 30;
const int countdownMaxLarge = 4;
const List<int> _large = [25, 50, 75, 100];

/// Two each of 1–10.
final List<int> _small = [
  for (var v = 1; v <= 10; ++v) ...[v, v]
];

class CountdownRound {
  final List<int> numbers;
  final int target;
  const CountdownRound(this.numbers, this.target);
}

/// Deals a round with [large] numbers from the top row and the rest small.
CountdownRound dealCountdown(int large, Random rng) {
  final n = large.clamp(0, countdownMaxLarge);
  return CountdownRound(
    [
      ...(List.of(_large)..shuffle(rng)).take(n),
      ...(List.of(_small)..shuffle(rng)).take(countdownCards - n),
    ],
    101 + rng.nextInt(899),
  );
}

/// 10 points for the target itself, 7 for landing within 5 and 5 for within 10.
int countdownPoints(int distance) => switch (distance) {
      0 => 10,
      <= 5 => 7,
      <= 10 => 5,
      _ => 0,
    };

/// Why a result isn't allowed in Countdown, or null if it is.
String? countdownMoveError(Frac result) {
  if (!result.isInteger) return 'Whole numbers only';
  if (result.n <= 0) return 'Numbers must stay above zero';
  return null;
}

class CountdownSolution {
  /// The closest value that can be made, and one shortest way of making it.
  /// No steps means one of the numbers is already the closest you can get.
  final int value;
  final List<Step> steps;
  const CountdownSolution(this.value, this.steps);
}

/// Finds the closest reachable value to the round's target, in as few steps as possible.
CountdownSolution solveCountdown(CountdownRound round) {
  final target = round.target;
  var best = round.numbers.reduce((a, b) => (a - target).abs() <= (b - target).abs() ? a : b);
  var bestSteps = <(int, Op, int, int)>[];
  final steps = <(int, Op, int, int)>[];

  // Depth-limited search, deepened one step at a time so the first exact hit is a shortest one.
  bool search(List<int> nums, int depth) {
    for (var i = 0; i < nums.length; ++i) {
      for (var j = i + 1; j < nums.length; ++j) {
        final a = max(nums[i], nums[j]), b = min(nums[i], nums[j]);
        final rest = [
          for (var k = 0; k < nums.length; ++k)
            if (k != i && k != j) nums[k]
        ];
        for (final op in Op.values) {
          final int r;
          switch (op) {
            case Op.add:
              r = a + b;
            case Op.sub:
              // A difference equal to b just swaps a for b: never useful.
              if (a == b || a - b == b) continue;
              r = a - b;
            case Op.mul:
              if (b == 1) continue;
              r = a * b;
            case Op.div:
              if (b == 1 || a % b != 0) continue;
              r = a ~/ b;
          }
          steps.add((a, op, b, r));
          if ((r - target).abs() < (best - target).abs()) {
            best = r;
            bestSteps = List.of(steps);
            if (r == target) return true;
          }
          if (depth > 1 && search([...rest, r], depth - 1)) return true;
          steps.removeLast();
        }
      }
    }
    return false;
  }

  for (var depth = 1; depth < round.numbers.length && best != target; ++depth) {
    steps.clear();
    if (search(round.numbers, depth)) break;
  }
  return CountdownSolution(best, [for (final (a, op, b, r) in bestSteps) Step(Frac(a), op, Frac(b), Frac(r))]);
}
