import 'package:flutter_test/flutter_test.dart';
import 'package:two_dozen/engine/frac.dart';
import 'package:two_dozen/engine/solver.dart';
import 'package:two_dozen/engine/voice.dart';

VoiceResult play(List<int> hand, String said) => interpretVoice(
      said,
      history: [(hand.map<Frac?>((c) => Frac(c)).toList(), -1)],
      historyPoint: 0,
    );

List<Frac> remaining(VoiceResult r) => r.numbers.whereType<Frac>().toList();

void main() {
  group('tokenize', () {
    test('number words, compounds, plurals and fractions', () {
      expect(tokenize('twenty-four').single, isA<NumToken>().having((t) => t.value, 'value', Frac(24)));
      expect(tokenize('twenty four').single, isA<NumToken>().having((t) => t.value, 'value', Frac(24)));
      expect(tokenize('fives').single, isA<NumToken>().having((t) => t.value, 'value', Frac(5)));
      expect(tokenize('sixes').single, isA<NumToken>().having((t) => t.value, 'value', Frac(6)));
      expect(tokenize('three quarters').single, isA<NumToken>().having((t) => t.value, 'value', Frac(3, 4)));
      expect(tokenize('a half').single, isA<NumToken>().having((t) => t.value, 'value', Frac(1, 2)));
      expect(tokenize('two point five').single, isA<NumToken>().having((t) => t.value, 'value', Frac(5, 2)));
      expect(tokenize('one hundred and five').single, isA<NumToken>().having((t) => t.value, 'value', Frac(105)));
      expect(tokenize('five five').length, 2);
    });

    test('recognizer-formatted input', () {
      expect(tokenize('3 + 4 × 4').map((t) => t.toString()), ['Num(3)', 'Op(+)', 'Num(4)', 'Op(×)', 'Num(4)']);
      expect(tokenize('10/10').map((t) => t.toString()), ['Num(10)', 'Op(÷)', 'Num(10)']);
      expect(tokenize('5x5').map((t) => t.toString()), ['Num(5)', 'Op(×)', 'Num(5)']);
      expect(tokenize('8 - 2.5.').map((t) => t.toString()), ['Num(8)', 'Op(−)', 'Num(5/2)']);
      expect(tokenize('Divided by, uh, three!').map((t) => t.toString()), ['Op(÷)', 'Num(3)']);
    });
  });

  group('interpretVoice', () {
    test('evaluates left to right', () {
      final r = play([3, 4, 4, 1], 'three plus four times four');
      expect(remaining(r), unorderedEquals([Frac(28), Frac(1)]));
      expect(r.numbers[r.selected], Frac(28));
      expect(r.historyPoint, 2);
      expect(r.errors, isEmpty);
    });

    test('naming a number on its own starts a new chain', () {
      final r = play([10, 10, 5, 5], 'ten over ten fives times five minus one');
      expect(remaining(r), [Frac(24)]);
      expect(r.errors, isEmpty);
    });

    test('recognizer digits and the result being read back', () {
      final r = play([10, 10, 5, 5], '10 / 10 is 1, 5 * 5 = 25 - 1');
      expect(remaining(r), [Frac(24)]);
    });

    test('a number can be combined with an equal card but not itself', () {
      expect(remaining(play([4, 4, 1, 1], 'four times four')), unorderedEquals([Frac(16), Frac(1), Frac(1)]));
      final r = play([4, 3, 1, 1], 'four times four');
      expect(r.errors, ['No other 4']);
      expect(r.pendingOp, Op.mul);
      expect(r.historyPoint, 0);
    });

    test('unknown numbers are reported and skipped', () {
      final r = play([1, 2, 3, 4], 'one plus seven two');
      expect(r.errors, ['No 7 card']);
      expect(remaining(r), unorderedEquals([Frac(3), Frac(3), Frac(4)]));
    });

    test('fractions and negatives can be named', () {
      final r = play([8, 3, 3, 8], 'eight over three, three minus eight, eight thirds times negative five');
      expect(r.errors, isEmpty);
      expect(remaining(r), [Frac(-40, 3)]);
      // "eight over three" divides when both cards exist, but names 8/3 once it's a card.
      final r2 = play([8, 3, 1, 1], 'eight over three, one plus one, eight over three times two');
      expect(r2.errors, isEmpty);
      expect(remaining(r2), [Frac(16, 3)]);
    });

    test('minus with nothing selected is a negative sign', () {
      final r = interpretVoice('minus three plus one',
          history: [
            ([Frac(-3), Frac(1)], -1)
          ],
          historyPoint: 0);
      expect(r.errors, isEmpty);
      expect(remaining(r), [Frac(-2)]);
      final r2 = play([3, 5, 1, 1], 'three minus five, negative two plus one');
      expect(r2.errors, isEmpty);
      expect(remaining(r2), unorderedEquals([Frac(-1), Frac(1)]));
    });

    test('undo, redo and start over', () {
      final r = play([1, 2, 3, 4], 'one plus two, times three, undo undo redo');
      expect(r.historyPoint, 1);
      expect(r.history.length, 3);
      expect(remaining(r), unorderedEquals([Frac(3), Frac(3), Frac(4)]));
      final r2 = play([1, 2, 3, 4], 'one plus two times three start over four times three');
      expect(remaining(r2), unorderedEquals([Frac(1), Frac(2), Frac(12)]));
      expect(r2.history.length, 2);
    });

    test('skip stops interpretation', () {
      final r = play([1, 2, 3, 4], 'one plus two skip three plus four');
      expect(r.skip, isTrue);
      expect(r.historyPoint, 1);
    });

    test('divide by zero is refused', () {
      final r = play([1, 1, 3, 4], 'one minus one, four over zero');
      expect(r.errors, ["Can't divide by zero"]);
      expect(r.historyPoint, 1);
    });

    test('does not modify the given history', () {
      final history = <BoardState>[
        ([Frac(1), Frac(2)], -1)
      ];
      interpretVoice('one plus two', history: history, historyPoint: 0);
      expect(history.single.$1, [Frac(1), Frac(2)]);
      expect(history.single.$2, -1);
    });
  });
}
