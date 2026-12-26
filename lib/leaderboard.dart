import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'engine/frac.dart';
import 'engine/generator.dart';
import 'games.dart';
import 'http_io.dart' if (dart.library.js_interop) 'http_web.dart';
import 'leaderboard_config.dart';
import 'settings.dart';

const Duration timedRunLength = Duration(minutes: 10);
const int maxNameLength = 20;

/// The full set has an optional rest, off the clock, each time this many are solved.
const int breakEvery = 100;
const Duration breakLength = Duration(minutes: 5);

/// One leaderboard: every classic puzzle against the clock, or as many as
/// possible in ten minutes for some target. Always four cards, all used, over
/// the full difficulty range.
class LeaderboardCategory {
  final bool timed;
  final Frac target;

  const LeaderboardCategory._(this.timed, this.target);

  static final LeaderboardCategory all = LeaderboardCategory._(false, classicTarget);

  factory LeaderboardCategory.tenMinutes(Frac target) => LeaderboardCategory._(true, target);

  /// The name used by the backend.
  String get id => timed ? '10min:$target' : 'all';

  String get title =>
      timed ? '10 minutes, target ${target.toString().replaceAll('-', '−')}' : 'All ${games.length} puzzles';

  static LeaderboardCategory? tryParse(String id) {
    if (id == 'all') return all;
    if (!id.startsWith('10min:')) return null;
    final target = Frac.tryParse(id.substring(6));
    return target == null ? null : LeaderboardCategory.tenMinutes(target);
  }

  @override
  bool operator ==(Object other) => other is LeaderboardCategory && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// An attempt at a leaderboard: which hands are left, and the clock.
///
/// No hand comes up twice. In a timed run a hand can be skipped, which moves it
/// to the back of the queue. The full set has no skipping or pausing, only the
/// breaks above; it is saved so that closing the app doesn't lose it, but the
/// clock keeps going in the meantime.
class LeaderboardRun {
  final LeaderboardCategory category;

  /// Hands still to solve, as from [PuzzleService.handIds]; the first is up now.
  final List<String> queue;
  int solved;

  /// Time on the clock when the last puzzle was solved.
  int solvedAtMs;

  /// Time from before [_runningSince], which is when the clock last started or,
  /// during a break, when it will start again. Null until the run begins.
  int _bankedMs;
  DateTime? _runningSince;
  final DateTime Function() _now;

  LeaderboardRun._(
      this.category, this.queue, this.solved, this.solvedAtMs, this._bankedMs, this._runningSince, this._now);

  factory LeaderboardRun.start(LeaderboardCategory category, Iterable<String> hands,
          {Random? random, DateTime Function() now = DateTime.now}) =>
      LeaderboardRun._(category, hands.toList()..shuffle(random), 0, 0, 0, null, now);

  int get total => solved + queue.length;
  bool get done => queue.isEmpty;
  bool get started => _runningSince != null;

  /// Time left in the current break; zero when not on one.
  Duration get breakLeft {
    final left = _runningSince?.difference(_now()) ?? Duration.zero;
    return left.isNegative ? Duration.zero : left;
  }

  bool get onBreak => breakLeft > Duration.zero;

  int get elapsedMs {
    final since = _runningSince;
    if (since == null) return _bankedMs;
    // Not running yet during a break.
    return _bankedMs + max(0, _now().difference(since).inMilliseconds);
  }

  bool get expired => category.timed && elapsedMs >= timedRunLength.inMilliseconds;

  /// What the clock shows: time left in a timed run, time taken otherwise.
  int get clockSeconds => category.timed
      ? (max(0, timedRunLength.inMilliseconds - elapsedMs) / 1000).ceil()
      : elapsedMs ~/ 1000;

  /// Starts the clock, if it hasn't been already.
  void start() => _runningSince ??= _now();

  /// Cuts a break short.
  void endBreak() {
    if (onBreak) _runningSince = _now();
  }

  void solve() {
    queue.removeAt(0);
    ++solved;
    solvedAtMs = elapsedMs;
    if (done) {
      _bankedMs = solvedAtMs;
      _runningSince = null;
    } else if (!category.timed && solved % breakEvery == 0) {
      _bankedMs = solvedAtMs;
      _runningSince = _now().add(breakLength);
    }
  }

  bool get canSkip => category.timed;

  void skip() {
    if (canSkip) queue.add(queue.removeAt(0));
  }

  LeaderboardResult get result => LeaderboardResult(category, solved, solvedAtMs);

  static const _queueKey = 'run:queue';
  static const _stateKey = 'run:state';

  /// Saves an untimed run.
  void save(AppSettings store) {
    if (category.timed) return;
    store.setStringSetting(_queueKey, jsonEncode(queue));
    store.setStringSetting(
        _stateKey, jsonEncode([solved, solvedAtMs, _bankedMs, _runningSince?.millisecondsSinceEpoch]));
  }

  static void clearSaved(AppSettings store) => store.setStringSetting(_stateKey, '');

  /// The number solved in the saved run, or null if there isn't one.
  static int? savedProgress(AppSettings store) {
    try {
      return (jsonDecode(store.getStringSetting(_stateKey, '')) as List)[0] as int;
    } catch (_) {
      return null;
    }
  }

  /// The saved run, or null if there is none or it doesn't fit [hands].
  static LeaderboardRun? restore(AppSettings store, Iterable<String> hands, {DateTime Function() now = DateTime.now}) {
    try {
      final state = List<int?>.from(jsonDecode(store.getStringSetting(_stateKey, '')) as List);
      final solved = state[0]!;
      // Runs saved by the version that could pause have no start time.
      final since = state.length > 3 ? state[3] : null;
      final queue = List<String>.from(jsonDecode(store.getStringSetting(_queueKey, '')) as List);
      final ids = hands.toSet();
      if (!ids.containsAll(queue) || queue.toSet().length != queue.length) return null;
      if (queue.length + solved != ids.length) return null;
      return LeaderboardRun._(LeaderboardCategory.all, queue, solved, state[1]!, state[2]!,
          since == null ? null : DateTime.fromMillisecondsSinceEpoch(since), now);
    } catch (_) {
      return null;
    }
  }
}

/// A finished run. More solves rank higher, then less time.
class LeaderboardResult {
  final LeaderboardCategory category;
  final int solves;
  final int ms;
  const LeaderboardResult(this.category, this.solves, this.ms);
}

class LeaderboardEntry {
  final String name;
  final int solves;
  final int ms;
  const LeaderboardEntry(this.name, this.solves, this.ms);
}

class LeaderboardException implements Exception {
  final String message;
  const LeaderboardException(this.message);
  @override
  String toString() => message;
}

/// "1:02:03" or "9:41".
String formatMs(int ms) {
  final s = ms ~/ 1000;
  String two(int v) => v.toString().padLeft(2, '0');
  return s >= 3600 ? '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}' : '${s ~/ 60}:${two(s % 60)}';
}

/// Talks to the backend in supabase/schema.sql.
class LeaderboardService {
  final AppSettings _store;
  Future<void>? _sending;

  LeaderboardService(this._store);

  static const _nameKey = 'leaderboardName';
  static const _playerKey = 'leaderboardPlayer';
  static const _unsentKey = 'leaderboardUnsent';

  bool get configured => supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty;

  String get playerName => _store.getStringSetting(_nameKey, '');

  /// A random id made on the first submission, so that a better score replaces
  /// this device's old one. The backend never shows it to anyone.
  String get _player {
    final existing = _store.getStringSetting(_playerKey, '');
    if (existing.isNotEmpty) return existing;
    final rng = Random.secure();
    final b = List.generate(16, (_) => rng.nextInt(256));
    b[6] = b[6] & 0x0f | 0x40;
    b[8] = b[8] & 0x3f | 0x80;
    final hex = b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    final id = '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}'
        '-${hex.substring(16, 20)}-${hex.substring(20)}';
    _store.setStringSetting(_playerKey, id);
    return id;
  }

  Future<dynamic> _send(String method, String path, {Map<String, String>? query, Object? body}) async {
    if (!configured) throw const LeaderboardException('The leaderboards aren\'t online yet.');
    final (int, String) reply;
    try {
      reply = await httpSend(
        method,
        Uri.parse('$supabaseUrl/rest/v1/$path').replace(queryParameters: query),
        {'apikey': supabaseKey, if (body != null) 'Content-Type': 'application/json'},
        body == null ? null : jsonEncode(body),
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      throw const LeaderboardException('Couldn\'t reach the leaderboards. Check your connection.');
    }
    final (status, text) = reply;
    if (status == 400) throw const _RejectedException();
    if (status < 200 || status >= 300) throw LeaderboardException('The leaderboards returned an error ($status).');
    try {
      return jsonDecode(text);
    } on FormatException {
      throw const LeaderboardException('The leaderboards returned something unexpected.');
    }
  }

  Future<List<LeaderboardEntry>> top(LeaderboardCategory category) async {
    final rows = await _send('GET', 'scores', query: {
      'select': 'name,solves,ms',
      'category': 'eq.${category.id}',
      'order': 'solves.desc,ms.asc,achieved_at.asc',
      'limit': '100',
    }) as List;
    return [for (final r in rows) LeaderboardEntry(r['name'] as String, r['solves'] as int, r['ms'] as int)];
  }

  /// Targets whose ten-minute board has scores on it, busiest first.
  Future<List<Frac>> activeTargets() async {
    final rows = await _send('GET', 'leaderboard_categories', query: {
      'select': 'category',
      'category': 'like.10min:*',
      'order': 'players.desc,category.asc',
      'limit': '12',
    }) as List;
    return [
      for (final r in rows)
        if (LeaderboardCategory.tryParse(r['category'] as String) case final c?) c.target
    ];
  }

  List<Map<String, dynamic>> get _unsent {
    try {
      return List<Map<String, dynamic>>.from(jsonDecode(_store.getStringSetting(_unsentKey, '')) as List);
    } catch (_) {
      return [];
    }
  }

  bool get hasUnsent => _unsent.isNotEmpty;

  /// Submits a result and returns its rank. The result is kept on the device
  /// first, so if this throws a [LeaderboardException] it can still be sent
  /// later by [sendUnsent].
  Future<int> submit(LeaderboardResult result, String name) async {
    _store.setStringSetting(_nameKey, name);
    final entry = <String, dynamic>{
      'p_category': result.category.id,
      'p_player': _player,
      'p_name': name,
      'p_solves': result.solves,
      'p_ms': result.ms,
    };
    _store.setStringSetting(_unsentKey, jsonEncode([..._unsent, entry]));
    try {
      final rank = await _send('POST', 'rpc/submit_score', body: entry) as int;
      _forget(entry);
      return rank;
    } on _RejectedException {
      _forget(entry);
      rethrow;
    }
  }

  /// Sends results that couldn't be sent when they were submitted.
  Future<void> sendUnsent() => _sending ??= _sendUnsent().whenComplete(() => _sending = null);

  Future<void> _sendUnsent() async {
    for (final entry in _unsent) {
      try {
        await _send('POST', 'rpc/submit_score', body: entry);
      } on _RejectedException {
        // Sending it again wouldn't go any better.
      } on LeaderboardException {
        return;
      }
      _forget(entry);
    }
  }

  void _forget(Map<String, dynamic> entry) {
    final encoded = jsonEncode(entry);
    final unsent = _unsent;
    final i = unsent.indexWhere((e) => jsonEncode(e) == encoded);
    if (i >= 0) unsent.removeAt(i);
    _store.setStringSetting(_unsentKey, jsonEncode(unsent));
  }
}

class _RejectedException extends LeaderboardException {
  const _RejectedException() : super('The leaderboards didn\'t accept that score.');
}
