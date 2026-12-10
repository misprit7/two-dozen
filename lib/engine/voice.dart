import 'frac.dart';
import 'solver.dart';

/// One board position: the cards (null where a card was used up) and the
/// selected card index (-1 for none). Same shape as the game screen's history.
typedef BoardState = (List<Frac?>, int);

enum VoiceCommand { undo, redo, reset, skip }

sealed class VoiceToken {
  const VoiceToken();
}

class NumToken extends VoiceToken {
  final Frac value;
  const NumToken(this.value);
  @override
  String toString() => 'Num($value)';
}

class OpToken extends VoiceToken {
  final Op op;
  const OpToken(this.op);
  @override
  String toString() => 'Op(${op.symbol})';
}

class NegToken extends VoiceToken {
  const NegToken();
  @override
  String toString() => 'Neg';
}

class CommandToken extends VoiceToken {
  final VoiceCommand command;
  const CommandToken(this.command);
  @override
  String toString() => 'Cmd(${command.name})';
}

const _units = {
  'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, //
  'ten': 10, 'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15, 'sixteen': 16,
  'seventeen': 17, 'eighteen': 18, 'nineteen': 19,
  // Common mis-hearings of single numbers.
  'won': 1, 'too': 2, 'for': 4, 'fore': 4, 'ate': 8,
};
const _tens = {
  'twenty': 20,
  'thirty': 30,
  'forty': 40,
  'fifty': 50,
  'sixty': 60,
  'seventy': 70,
  'eighty': 80,
  'ninety': 90
};
const _denominators = {
  'half': 2,
  'halves': 2,
  'third': 3,
  'thirds': 3,
  'quarter': 4,
  'quarters': 4,
  'fourth': 4,
  'fourths': 4,
  'fifth': 5,
  'fifths': 5,
  'sixth': 6,
  'sixths': 6,
  'seventh': 7,
  'sevenths': 7,
  'eighth': 8,
  'eighths': 8,
  'ninth': 9,
  'ninths': 9,
  'tenth': 10,
  'tenths': 10,
};
const _ops = {
  '+': Op.add, 'plus': Op.add, 'add': Op.add, 'added': Op.add, //
  '-': Op.sub, 'minus': Op.sub, 'subtract': Op.sub, 'subtracted': Op.sub, 'less': Op.sub,
  '*': Op.mul, 'x': Op.mul, 'times': Op.mul, 'multiply': Op.mul, 'multiplied': Op.mul, 'into': Op.mul,
  '/': Op.div, 'over': Op.div, 'divide': Op.div, 'divided': Op.div,
};
const _commands = {
  'undo': VoiceCommand.undo, 'back': VoiceCommand.undo, 'oops': VoiceCommand.undo, //
  'redo': VoiceCommand.redo,
  'reset': VoiceCommand.reset, 'restart': VoiceCommand.reset, 'clear': VoiceCommand.reset,
  'skip': VoiceCommand.skip, 'next': VoiceCommand.skip, 'pass': VoiceCommand.skip,
};
const _phrases = {
  'take away': 'minus',
  'start over': 'reset',
  'go back': 'undo',
  'new puzzle': 'skip',
  'next puzzle': 'skip',
};

/// Number word for a plural like "fives", "sixes" or "twenties", if it is one.
int? _pluralNumber(String w) {
  for (final (suffix, replacement) in [('ies', 'y'), ('es', ''), ('s', '')]) {
    if (!w.endsWith(suffix)) continue;
    final base = w.substring(0, w.length - suffix.length) + replacement;
    final v = _units[base] ?? _tens[base];
    if (v != null && base != 'for' && base != 'too') return v;
  }
  return null;
}

/// Splits a transcript into raw words, separating operator symbols and
/// keeping digit strings ("24", "2.5", "7/3" becomes 7 / 3) intact.
List<String> _words(String transcript) {
  var s = transcript.toLowerCase();
  s = s.replaceAll('−', '-').replaceAll('–', '-').replaceAll('×', '*').replaceAll('÷', '/').replaceAll('⁄', '/');
  // "twenty-four" is one number, not twenty minus four.
  s = s.replaceAllMapped(RegExp(r'([a-z])-(?=[a-z])'), (m) => '${m[1]} ');
  // "1,000" → "1000"; "5x5" → "5 * 5".
  s = s.replaceAllMapped(RegExp(r'(\d),(?=\d{3})'), (m) => m[1]!);
  s = s.replaceAllMapped(RegExp(r'(\d)\s*x\s*(?=\d)'), (m) => '${m[1]} * ');
  s = s.replaceAllMapped(RegExp(r'[+\-*/=()]'), (m) => ' ${m[0]} ');
  // Drop punctuation except decimal points inside numbers.
  s = s.replaceAll(RegExp(r'(?<!\d)\.|\.(?!\d)'), ' ').replaceAll(RegExp(r"[^a-z0-9.+\-*/' ]"), ' ');
  for (final MapEntry(:key, :value) in _phrases.entries) {
    s = s.replaceAll(RegExp('\\b$key\\b'), value);
  }
  return s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
}

/// Turns spoken (or recognizer-formatted) arithmetic into tokens. Words that
/// aren't numbers, operations or commands are ignored.
List<VoiceToken> tokenize(String transcript) {
  final w = _words(transcript);
  final out = <VoiceToken>[];
  var i = 0;

  int? smallNumber(int at) => _units[w[at]] ?? _tens[w[at]];

  while (i < w.length) {
    final word = w[i];
    final digits = RegExp(r'^\d+(\.\d+)?$').hasMatch(word) ? Frac.tryParse(word) : null;
    if (digits != null) {
      out.add(NumToken(digits));
      ++i;
      continue;
    }
    if (word == 'negative') {
      out.add(const NegToken());
      ++i;
      continue;
    }
    final op = _ops[word];
    if (op != null) {
      out.add(OpToken(op));
      ++i;
      continue;
    }
    final cmd = _commands[word];
    if (cmd != null) {
      out.add(CommandToken(cmd));
      ++i;
      continue;
    }
    // "a half", "an eighth".
    if ((word == 'a' || word == 'an') && i + 1 < w.length && _denominators.containsKey(w[i + 1])) {
      out.add(NumToken(Frac(1, _denominators[w[i + 1]]!)));
      i += 2;
      continue;
    }
    final plural = _pluralNumber(word);
    if (plural != null && smallNumber(i) == null) {
      out.add(NumToken(Frac(plural)));
      ++i;
      continue;
    }
    var v = smallNumber(i);
    if (v == null) {
      ++i;
      continue;
    }
    ++i;
    // "twenty four"
    if (v >= 20 && i < w.length && (_units[w[i]] ?? 10) < 10 && _units[w[i]]! > 0) {
      v += _units[w[i]]!;
      ++i;
    }
    // "three hundred and six"
    if (v < 10 && i < w.length && w[i] == 'hundred') {
      v *= 100;
      ++i;
      var j = i < w.length && w[i] == 'and' ? i + 1 : i;
      final rest = j < w.length ? smallNumber(j) : null;
      if (rest != null) {
        var r = rest;
        ++j;
        if (r >= 20 && j < w.length && (_units[w[j]] ?? 10) < 10 && _units[w[j]]! > 0) {
          r += _units[w[j]]!;
          ++j;
        }
        v += r;
        i = j;
      }
    }
    var value = Frac(v);
    // "two point five"
    if (i + 1 < w.length && w[i] == 'point') {
      var j = i + 1;
      var digitsStr = '';
      while (j < w.length && (_units[w[j]] ?? 10) < 10 && !const {'won', 'too', 'for', 'fore', 'ate'}.contains(w[j])) {
        digitsStr += '${_units[w[j]]}';
        ++j;
      }
      if (digitsStr.isNotEmpty && digitsStr.length <= 6) {
        value = Frac.tryParse('$v.$digitsStr')!;
        i = j;
      }
    }
    // "three quarters", "eight thirds"
    if (i < w.length && _denominators.containsKey(w[i])) {
      value = Frac(v, _denominators[w[i]]!);
      ++i;
    }
    out.add(NumToken(value));
  }
  return out;
}

class VoiceResult {
  final List<BoardState> history;
  final int historyPoint;
  final Op? pendingOp;
  final bool skip;

  /// Problems with individual words, e.g. a number that isn't on the board.
  final List<String> errors;

  const VoiceResult(this.history, this.historyPoint, this.pendingOp, this.skip, this.errors);

  List<Frac?> get numbers => history[historyPoint].$1;
  int get selected => history[historyPoint].$2;
}

/// Plays a spoken transcript onto the board, left to right like a calculator:
/// "three plus four times four" is (3 + 4) × 4. A number after an operation
/// combines the selected card with a card of that value; a number on its own
/// selects that card, so "ten over ten, five times five, minus one" works.
///
/// The given history isn't modified; the result has its own copy.
VoiceResult interpretVoice(
  String transcript, {
  required List<BoardState> history,
  required int historyPoint,
  Op? pendingOp,
  int maxMagnitude = 1000000000000,
  String? Function(Frac result)? moveError,
}) {
  final hist = [for (final (nums, sel) in history) (List<Frac?>.from(nums), sel)];
  var hp = historyPoint;
  var nums = List<Frac?>.from(hist[hp].$1);
  var sel = hist[hp].$2;
  var op = pendingOp;
  var negate = false;
  var skip = false;
  final errors = <String>[];
  final tokens = tokenize(transcript);

  String fmt(Frac f) => f.toString().replaceAll('-', '−');

  int find(Frac v, {int except = -1}) {
    if (except == -1 && sel != -1 && nums[sel] == v) return sel;
    for (var i = 0; i < nums.length; ++i) {
      if (i != except && nums[i] == v) return i;
    }
    return -1;
  }

  void select(int i) {
    sel = i;
    hist[hp] = (hist[hp].$1, sel);
  }

  void restore() {
    nums = List<Frac?>.from(hist[hp].$1);
    sel = hist[hp].$2;
    op = null;
  }

  for (var t = 0; t < tokens.length && !skip; ++t) {
    switch (tokens[t]) {
      case NegToken():
        negate = true;
      case CommandToken(:final command):
        negate = false;
        switch (command) {
          case VoiceCommand.undo:
            if (hp > 0) --hp;
            restore();
          case VoiceCommand.redo:
            if (hp < hist.length - 1) ++hp;
            restore();
          case VoiceCommand.reset:
            hp = 0;
            restore();
          case VoiceCommand.skip:
            skip = true;
        }
      case OpToken(op: final o):
        if (sel == -1 && o == Op.sub && !negate) {
          // Nothing to subtract from, so "minus three" means −3.
          negate = true;
        } else {
          op = o;
        }
      case NumToken(:var value):
        if (negate) value = -value;
        negate = false;
        final combining = op != null && sel != -1;
        final except = combining ? sel : -1;
        var j = find(value, except: except);
        // "eight over three" can name the card 8/3 rather than dividing.
        if (j == -1 && t + 2 < tokens.length) {
          if ((tokens[t + 1], tokens[t + 2]) case (OpToken(op: Op.div), NumToken(value: final den)) when !den.isZero) {
            j = find(value / den, except: except);
            if (j != -1) {
              value = value / den;
              t += 2;
            }
          }
        }
        if (j == -1) {
          errors.add(combining && find(value) == sel ? 'No other ${fmt(value)}' : 'No ${fmt(value)} card');
          continue;
        }
        if (!combining) {
          select(j);
          continue;
        }
        final a = nums[sel]!, b = nums[j]!;
        if (b.isZero && op == Op.div) {
          errors.add("Can't divide by zero");
          continue;
        }
        final r = op!.apply(a, b);
        if (r.n.abs() > maxMagnitude || r.d > maxMagnitude) {
          errors.add('That number is too large');
          continue;
        }
        final refused = moveError?.call(r);
        if (refused != null) {
          errors.add(refused);
          continue;
        }
        nums[j] = r;
        nums[sel] = null;
        op = null;
        sel = j;
        if (hp < hist.length - 1) hist.removeRange(hp + 1, hist.length);
        hist.add((List<Frac?>.from(nums), sel));
        ++hp;
    }
  }
  return VoiceResult(hist, hp, op, skip, errors);
}

/// Words worth biasing the recognizer towards.
const voicePhrases = [
  'plus', 'minus', 'times', 'over', 'divided by', 'undo', 'redo', 'skip', 'start over', //
  'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten',
];
