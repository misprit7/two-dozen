import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'engine/countdown.dart';
import 'engine/frac.dart';
import 'engine/solver.dart';
import 'engine/voice.dart';
import 'chrome_color_stub.dart' if (dart.library.js_interop) 'chrome_color_web.dart';
import 'leaderboard.dart';
import 'leaderboard_page.dart';
import 'puzzle_service.dart';
import 'settings.dart';
import 'voice_input.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(MyApp(appSettings: AppSettings(prefs)));
}

/// Results larger than this are refused to keep arithmetic exact everywhere.
const int _maxMagnitude = 1000000000000;

class MyApp extends StatefulWidget {
  final AppSettings appSettings;
  const MyApp({super.key, required this.appSettings});
  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  ThemeData _currentTheme = ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepOrange),
    useMaterial3: true,
  );

  void _changeTheme(bool darkMode, Color themeColor) {
    Brightness mode = darkMode ? Brightness.dark : Brightness.light;
    setState(() {
      _currentTheme = ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: themeColor, brightness: mode),
        brightness: mode,
        useMaterial3: true,
      );
    });
    setChromeColor(_currentTheme.colorScheme.inversePrimary);
  }

  @override
  void initState() {
    super.initState();
    Settings s = readSettings(widget.appSettings);
    _changeTheme(s.darkMode, s.themeColor);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Two Dozen',
      theme: _currentTheme,
      home: GameScreen(appSettings: widget.appSettings, changeTheme: _changeTheme),
      debugShowCheckedModeBanner: false,
    );
  }
}

class GameScreen extends StatefulWidget {
  final AppSettings appSettings;
  final void Function(bool darkMode, Color themeColor) changeTheme;
  const GameScreen({super.key, required this.appSettings, required this.changeTheme});
  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> with WidgetsBindingObserver {
  late final PuzzleService _service = PuzzleService(widget.appSettings);
  late final LeaderboardService _leaderboards = LeaderboardService(widget.appSettings);

  /// What the player chose; a leaderboard run overrides the game part of it.
  Settings _saved = Settings();
  Settings get _settings {
    final run = _run;
    if (run == null) return _saved;
    return _saved.copy()
      ..countdown = false
      ..randomTarget = false
      ..target = '${run.category.target}'
      ..cards = 4
      ..useAll = true
      ..shuffleAll = false
      ..minDifficulty = 0
      ..maxDifficulty = 1;
  }

  /// The leaderboard attempt in progress, if any.
  LeaderboardRun? _run;

  Puzzle? _puzzle;
  bool _loading = true;
  String? _error;
  int _loadToken = 0;

  /// Current cards; null once a card has been combined into another.
  List<Frac?> numbers = [];
  List<(List<Frac?>, int)> history = [];
  int historyPoint = 0;
  int numSelect = -1;
  Op? opSelect;

  late Timer timer;
  int timerSeconds = 0;
  int puzzleStartSeconds = 0;
  int numSolves = 0;
  bool _revealed = false;

  /// Set between solving a puzzle and the next one appearing.
  bool _advancing = false;

  /// Seconds left in a Countdown round.
  int _countdownLeft = countdownSeconds;

  bool get _useAll => _settings.effectiveUseAll;
  bool get _countdown => _settings.countdown;

  /// In Countdown only some results are allowed; null means the move is fine.
  String? _moveError(Frac result) => _countdown ? countdownMoveError(result) : null;

  late final VoiceInput _voice = VoiceInput(
    onWords: _onVoiceWords,
    onChange: () {
      if (mounted) setState(() {});
    },
    onGiveUp: (message) {
      if (mounted) _toast(message);
    },
  );

  /// Voice input is re-interpreted from [_voiceBase] on every (partial) result,
  /// skipping the first [_voiceOffset] words of the session, which were spoken
  /// before the board last changed some other way (a tap, a new puzzle).
  int _voiceSession = -1;
  int _voiceWordCount = 0;
  int _voiceOffset = 0;
  (List<BoardState>, int, Op?)? _voiceBase;
  String _heard = '';
  String? _voiceError;

  @override
  void initState() {
    super.initState();
    _saved = readSettings(widget.appSettings);
    WidgetsBinding.instance.addObserver(this);
    timer = Timer.periodic(const Duration(seconds: 1), (Timer t) {
      setState(() {
        ++timerSeconds;
      });
      _tickCountdown();
      _tickRun();
    });
    _loadNext();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) _pauseRun();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer.cancel();
    _voice.dispose();
    super.dispose();
  }

  /// Loads the next puzzle. With [showSpinner] false the current board stays up
  /// until the (usually prefetched) puzzle arrives, so there's no visible gap.
  Future<void> _loadNext({bool showSpinner = true}) async {
    final token = ++_loadToken;
    setState(() {
      _error = null;
      if (showSpinner) _loading = true;
    });
    try {
      final run = _run;
      final puzzle =
          run != null ? await _service.hand(run.category.target, run.queue.first) : await _service.next(_settings);
      if (token != _loadToken || !mounted) return;
      final previous = _puzzle;
      final deckDone = puzzle.deckIndex == 1 && previous?.deckSize != null && previous!.deckIndex == previous.deckSize;
      setState(() {
        _startPuzzle(puzzle);
        _loading = false;
        _advancing = false;
      });
      if (run == null) _service.prefetch(_settings);
      if (deckDone) _toast('That\'s all ${puzzle.deckSize} puzzles! Starting a new shuffle.');
    } on NoPuzzleException catch (e) {
      if (token != _loadToken || !mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
        _advancing = false;
        _puzzle = null;
      });
    }
  }

  void _startPuzzle(Puzzle p) {
    _puzzle = p;
    numbers = p.hand.map<Frac?>((c) => Frac(c)).toList();
    opSelect = null;
    numSelect = -1;
    history = [(List<Frac?>.from(numbers), -1)];
    historyPoint = 0;
    puzzleStartSeconds = timerSeconds;
    _countdownLeft = countdownSeconds;
    _revealed = false;
    _voiceRebase();
    _heard = '';
    _voiceError = null;
  }

  /// The board changed other than by voice: words heard so far are done with.
  void _voiceRebase() {
    _voiceOffset = _voiceWordCount;
    _voiceBase = null;
  }

  Future<void> _toggleVoice() async {
    if (_voice.enabled) {
      _voice.disable();
    } else if (!await _voice.enable()) {
      if (mounted) _toast("Speech recognition isn't available on this device");
    }
    if (!mounted) return;
    setState(() {
      _heard = '';
      _voiceError = null;
    });
  }

  void _onVoiceWords(int session, String text) {
    if (!mounted) return;
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (session != _voiceSession) {
      _voiceSession = session;
      _voiceOffset = 0;
      _voiceBase = null;
    }
    _voiceWordCount = words.length;
    if (!_inputEnabled) {
      // Between puzzles; drop whatever is said until the next one is up.
      _voiceRebase();
      return;
    }
    final heard = words.skip(min(_voiceOffset, words.length)).join(' ');
    final base = _voiceBase ??= (List.of(history), historyPoint, opSelect);
    final r = interpretVoice(heard,
        history: base.$1,
        historyPoint: base.$2,
        pendingOp: base.$3,
        maxMagnitude: _maxMagnitude,
        moveError: _moveError);
    if (r.historyPoint != historyPoint || r.selected != numSelect) HapticFeedback.selectionClick();
    setState(() {
      _heard = heard;
      _voiceError = r.errors.isEmpty ? null : r.errors.last;
      history = r.history;
      historyPoint = r.historyPoint;
      numbers = List<Frac?>.from(r.numbers);
      numSelect = r.selected;
      opSelect = r.pendingOp;
    });
    if (r.skip) {
      _voiceRebase();
      _skip();
      return;
    }
    checkFinished();
  }

  bool get _inputEnabled => _puzzle != null && !_loading && !_advancing && !(_run?.paused ?? false);

  void checkFinished() {
    final target = _puzzle!.target;
    final remaining = numbers.whereType<Frac>().toList();
    final solved =
        _useAll ? remaining.length == 1 && remaining.first == target : historyPoint > 0 && remaining.contains(target);
    if (!solved) return;
    HapticFeedback.mediumImpact();
    final run = _run;
    if (run != null) {
      if (run.expired) {
        _finishRun(run);
        return;
      }
      run.solve();
      run.save(widget.appSettings);
      if (run.done) {
        _finishRun(run);
        return;
      }
      setState(() => _advancing = true);
      _loadNext(showSpinner: false);
      return;
    }
    setState(() {
      _advancing = true;
      if (_countdown) {
        numSolves += countdownPoints(0);
      } else if (!_revealed) {
        ++numSolves;
      }
    });
    if (_countdown) _toast('Spot on! +${countdownPoints(0)} points');
    _loadNext(showSpinner: false);
  }

  /// The clock only runs while the board is in front of the player.
  void _tickCountdown() {
    if (!_countdown || !_settings.countdownTimed || !_inputEnabled) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (--_countdownLeft <= 0) _endCountdownRound(timeUp: true);
  }

  /// Scores whatever is on the board, shows how the round could have gone, and deals the next one.
  Future<void> _endCountdownRound({bool timeUp = false, bool gaveUp = false}) async {
    final p = _puzzle;
    if (p == null || !_inputEnabled) return;
    final target = p.target.n;
    final declared =
        numbers.whereType<Frac>().map((f) => f.n).reduce((a, b) => (a - target).abs() <= (b - target).abs() ? a : b);
    final distance = (declared - target).abs();
    final points = gaveUp ? 0 : countdownPoints(distance);
    HapticFeedback.mediumImpact();
    setState(() {
      _advancing = true;
      numSolves += points;
    });
    final best = await compute(solveCountdown, CountdownRound(p.hand, target));
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        final theme = Theme.of(context);
        return AlertDialog(
          title: Text(timeUp ? 'Time\'s up' : (gaveUp ? 'Solution' : 'Round over')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!gaveUp) ...[
                  Text('Your closest number was $declared, $distance away from $target.'),
                  const SizedBox(height: 4),
                  Text(points > 0 ? '+$points points' : 'More than 10 away, so no points',
                      style: theme.textTheme.titleMedium),
                  const SizedBox(height: 16),
                ],
                Text(
                  best.value == target
                      ? 'It could be done:'
                      : 'Nobody could have hit $target. The closest possible is ${best.value}:',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                if (best.steps.isEmpty) Text('${best.value} is one of the numbers', style: theme.textTheme.titleMedium),
                for (final s in best.steps)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '${_fmt(s.a)} ${s.op.symbol} ${_fmt(s.b)} = ${_fmt(s.result)}',
                      style: theme.textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Next round')),
          ],
        );
      },
    );
    if (mounted) _loadNext();
  }

  /// Skip deals a new puzzle; in Countdown it hands in what you have instead.
  void _skip() {
    final run = _run;
    if (run != null) {
      run.skip();
      run.save(widget.appSettings);
      setState(() => _advancing = true);
      _loadNext(showSpinner: false);
    } else if (_countdown) {
      _endCountdownRound();
    } else {
      _loadNext();
    }
  }

  Future<void> _startRun(LeaderboardCategory category) async {
    final token = ++_loadToken;
    setState(() {
      _error = null;
      _loading = true;
    });
    final hands = await _service.handIds(category.target);
    if (!mounted || token != _loadToken) return;
    if (hands.isEmpty) {
      _toast('No four cards make ${_fmt(category.target)}. Try a different target.');
      _loadNext();
      return;
    }
    final restored = category.timed ? null : LeaderboardRun.restore(widget.appSettings, hands);
    final run = restored ?? LeaderboardRun.start(category, hands);
    setState(() => _run = run);
    if (run.done) {
      // Finished last time, but the app closed before the result was dealt with.
      _finishRun(run);
      return;
    }
    run.save(widget.appSettings);
    await _loadNext();
    if (mounted && _run == run) setState(run.resume);
  }

  void _tickRun() {
    final run = _run;
    if (run == null || run.paused) return;
    if (run.expired) {
      _finishRun(run);
    } else if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      _pauseRun();
    } else {
      run.save(widget.appSettings, clockOnly: true);
    }
  }

  /// Stops the clock and hides the board; does nothing in a timed run.
  void _pauseRun() {
    final run = _run;
    if (run == null || run.paused || run.category.timed) return;
    setState(run.pause);
    run.save(widget.appSettings, clockOnly: true);
  }

  void _leaveRun() {
    setState(() {
      _run = null;
      timerSeconds = 0;
      numSolves = 0;
    });
    _loadNext();
  }

  Future<void> _finishRun(LeaderboardRun run) async {
    if (_run != run) return;
    _leaveRun();
    if (run.solved == 0) {
      _toast('Time\'s up, nothing solved this time');
      return;
    }
    final name = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RunResultDialog(result: run.result, initialName: _leaderboards.playerName),
    );
    if (!run.category.timed) LeaderboardRun.clearSaved(widget.appSettings);
    if (name == null) return;
    try {
      final rank = await _leaderboards.submit(run.result, name);
      if (mounted) _toast('You\'re #$rank: ${run.category.title}');
    } on LeaderboardException catch (e) {
      if (mounted) _toast(_leaderboards.hasUnsent ? '$e Your result is saved to send later.' : '$e');
    }
  }

  /// Asks before giving up on a run; the full set can also be left for later.
  Future<void> _confirmEndRun() async {
    final run = _run;
    if (run == null) return;
    _pauseRun();
    final timed = run.category.timed;
    final end = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('End this run?'),
        content: Text(timed
            ? 'It won\'t count unless you play the full 10 minutes. The clock is still running.'
            : 'Your progress is saved, so you can leave and pick it up later from settings.'),
        actions: [
          if (!timed)
            TextButton(
              onPressed: () {
                LeaderboardRun.clearSaved(widget.appSettings);
                Navigator.of(context).pop(true);
              },
              child: const Text('Throw away'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(timed ? 'End run' : 'Save for later'),
          ),
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep going')),
        ],
      ),
    );
    if (!mounted || _run != run) return;
    if (end ?? false) {
      _leaveRun();
    } else {
      setState(run.resume);
    }
  }

  void addHistory() {
    if (historyPoint < history.length - 1) {
      history.removeRange(historyPoint + 1, history.length);
    }
    history.add((List<Frac?>.from(numbers), numSelect));
    historyPoint += 1;
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 2)));
  }

  void numberPress(int newSelect) {
    if (!_inputEnabled || numbers[newSelect] == null) {
      return;
    }
    _voiceRebase();
    HapticFeedback.selectionClick();
    if (numSelect == newSelect) {
      setState(() {
        numSelect = -1;
        history[historyPoint] = (history[historyPoint].$1, numSelect);
      });
      return;
    }
    if (numSelect == -1 || opSelect == null) {
      setState(() {
        numSelect = newSelect;
        history[historyPoint] = (history[historyPoint].$1, numSelect);
      });
      return;
    }
    final newNum = numbers[newSelect]!;
    final oldNum = numbers[numSelect]!;
    if (newNum.isZero && opSelect == Op.div) {
      _toast("Can't divide by zero");
      return;
    }
    final result = opSelect!.apply(oldNum, newNum);
    if (result.n.abs() > _maxMagnitude || result.d > _maxMagnitude) {
      _toast('That number is too large');
      return;
    }
    final refused = _moveError(result);
    if (refused != null) {
      _toast(refused);
      return;
    }
    setState(() {
      history[historyPoint] = (history[historyPoint].$1, numSelect);
      numbers[newSelect] = result;
      numbers[numSelect] = null;
      opSelect = null;
      numSelect = newSelect;
      addHistory();
    });
    checkFinished();
  }

  void opPress(Op op) {
    if (!_inputEnabled) return;
    _voiceRebase();
    HapticFeedback.selectionClick();
    setState(() {
      opSelect = opSelect == op ? null : op;
    });
  }

  void undo() {
    if (!_inputEnabled || historyPoint <= 0) return;
    _voiceRebase();
    setState(() {
      --historyPoint;
      numbers = List<Frac?>.from(history[historyPoint].$1);
      numSelect = history[historyPoint].$2;
      opSelect = null;
    });
  }

  void redo() {
    if (!_inputEnabled || historyPoint >= history.length - 1) return;
    _voiceRebase();
    setState(() {
      ++historyPoint;
      numbers = List<Frac?>.from(history[historyPoint].$1);
      numSelect = history[historyPoint].$2;
      opSelect = null;
    });
  }

  /// Adds (or multiplies) every remaining card together.
  void combineAll(Op op) {
    if (!_inputEnabled) return;
    final live = [
      for (var i = 0; i < numbers.length; ++i)
        if (numbers[i] != null) i
    ];
    if (live.length < 2) return;
    _voiceRebase();
    var result = op == Op.add ? Frac.zero : Frac.one;
    for (final i in live) {
      result = op.apply(result, numbers[i]!);
    }
    if (result.n.abs() > _maxMagnitude || result.d > _maxMagnitude) {
      _toast('That number is too large');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      final dest = numSelect != -1 ? numSelect : live.first;
      for (final i in live) {
        numbers[i] = null;
      }
      numbers[dest] = result;
      numSelect = dest;
      opSelect = null;
      addHistory();
    });
    checkFinished();
  }

  static final _digitKeys = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];
  static final _numpadKeys = [
    LogicalKeyboardKey.numpad1,
    LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3,
    LogicalKeyboardKey.numpad4,
    LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6,
    LogicalKeyboardKey.numpad7,
    LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9,
  ];
  // Right-hand letter keys laid out like a numpad: M , . / J K L / U I O.
  static final _letterPadKeys = [
    LogicalKeyboardKey.keyM,
    LogicalKeyboardKey.comma,
    LogicalKeyboardKey.period,
    LogicalKeyboardKey.keyJ,
    LogicalKeyboardKey.keyK,
    LogicalKeyboardKey.keyL,
    LogicalKeyboardKey.keyU,
    LogicalKeyboardKey.keyI,
    LogicalKeyboardKey.keyO,
  ];

  /// Same hotkeys as www.4nums.com: 1–4 pick cards (numpad keys, or M , J K
  /// as a letter numpad, mirror the card grid), Q W E R pick + − × ÷, A adds all, S multiplies all, Esc undoes and
  /// ` redoes. With more cards, 1–9 pick cards in reading order.
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final n = numbers.length;
    final digit = _digitKeys.indexOf(key);
    if (digit >= 0) {
      if (digit < n) numberPress(digit);
      return KeyEventResult.handled;
    }
    var pad = _numpadKeys.indexOf(key);
    if (pad < 0) pad = _letterPadKeys.indexOf(key);
    if (pad >= 0) {
      // Numpad rows map bottom-up onto the card grid, like a phone keypad flipped.
      final cols = n == 4 ? 2 : 3;
      final rows = (n / cols).ceil();
      final col = pad % 3, rowFromBottom = pad ~/ 3;
      final i = (rows - 1 - rowFromBottom) * cols + col;
      if (col < cols && rowFromBottom < rows && i < n) numberPress(i);
      return KeyEventResult.handled;
    }
    final action = {
      LogicalKeyboardKey.keyQ: () => opPress(Op.add),
      LogicalKeyboardKey.keyW: () => opPress(Op.sub),
      LogicalKeyboardKey.keyE: () => opPress(Op.mul),
      LogicalKeyboardKey.keyR: () => opPress(Op.div),
      LogicalKeyboardKey.keyA: () => combineAll(Op.add),
      LogicalKeyboardKey.keyS: () => combineAll(Op.mul),
      LogicalKeyboardKey.escape: undo,
      LogicalKeyboardKey.backquote: redo,
    }[key];
    if (action == null) return KeyEventResult.ignored;
    action();
    return KeyEventResult.handled;
  }

  /// Starts the session over: clock and score back to zero and, when going
  /// through every puzzle once, a newly shuffled run from its first puzzle.
  void restartSession() {
    _service.restartDeck();
    setState(() {
      timerSeconds = 0;
      numSolves = 0;
    });
    _loadNext();
  }

  void _showSolution() {
    final p = _puzzle;
    if (p == null) return;
    if (_countdown) {
      _endCountdownRound(gaveUp: true);
      return;
    }
    setState(() => _revealed = true);
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('One solution', style: theme.textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(
                  'The most straightforward route the solver found. '
                  'This puzzle won\'t count toward your solves.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                for (final (i, s) in p.solution.indexed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      '${i + 1}.   ${_fmt(s.a)} ${s.op.symbol} ${_fmt(s.b)} = ${_fmt(s.result)}',
                      style: theme.textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _fmt(Frac f) => f.toString().replaceAll('-', '−');

  void _openSettings() async {
    _pauseRun();
    final before = _saved;
    final token = _loadToken;
    final wasLoading = _loading || _advancing || _error != null;
    final start = await Navigator.of(context).push<LeaderboardCategory>(
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          initialSettings: _saved,
          onChanged: _applySettings,
          appSettings: widget.appSettings,
          leaderboards: _leaderboards,
          inRun: _run != null,
        ),
      ),
    );
    if (!mounted) return;
    if (start != null) {
      _startRun(start);
      return;
    }
    if (_run != null) return;
    // Points and solves aren't comparable, so the tally doesn't carry between games.
    if (_saved.countdown != before.countdown) setState(() => numSolves = 0);
    if (_loadToken == token) return;
    if (wasLoading || _saved.puzzleKey != before.puzzleKey) {
      _loadNext();
    } else {
      // Changed and changed back: carry on with the same puzzle.
      setState(() => _loading = false);
    }
  }

  /// Saves and applies a change made in settings. The new puzzle is only dealt
  /// once settings close, so typing a target doesn't deal one per digit.
  void _applySettings(Settings s) {
    saveSettings(widget.appSettings, s);
    final restyled = s.darkMode != _saved.darkMode || s.themeColor != _saved.themeColor;
    setState(() {
      if (_run == null && s.puzzleKey != _saved.puzzleKey) {
        ++_loadToken;
        _loading = true;
      }
      _saved = s;
    });
    if (restyled) widget.changeTheme(s.darkMode, s.themeColor);
  }

  Future<void> _openLeaderboards() async {
    final start = await Navigator.of(context).push<LeaderboardCategory>(
      MaterialPageRoute(
        builder: (_) => LeaderboardPage(
          service: _leaderboards,
          appSettings: widget.appSettings,
          initialCategory: LeaderboardCategory.tenMinutes(_saved.fixedTarget),
        ),
      ),
    );
    if (start != null && mounted) _startRun(start);
  }

  void _openHelpDialog() {
    _pauseRun();
    final target = _puzzle?.target ?? _settings.fixedTarget;
    final cards = _settings.cards;
    final goal = _countdown
        ? 'Countdown: get as close as you can to the target${_settings.countdownTimed ? ' in $countdownSeconds seconds' : ''} using +, −, ×, ÷ and any of the six numbers. Every step has to give a whole number above zero. Hitting the target scores 10, within 5 scores 7 and within 10 scores 5; ${_settings.countdownTimed ? 'when time runs out your closest number counts, or press Done to hand it in early' : 'press Done to hand in your closest number'}.'
        : _useAll
            ? 'Make the target number using +, −, ×, ÷ and all $cards cards.'
            : 'Make the target number using +, −, ×, ÷ and any of the $cards cards — you don\'t need them all.';
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('How to play'),
          content: SingleChildScrollView(
            child: Text('''
$goal The current target is ${_fmt(target)}.

Tap a card, an operation, then another card to combine them; the result replaces the second card. For example, with [1, 3, 6, 8] and target 24, a solution is (6 − 3) × 8 × 1 = 24.

« and » undo and redo. ++ adds all remaining cards together and ×× multiplies them.

Stuck? The lightbulb shows a solution, and skip deals a new puzzle. Every puzzle is guaranteed to be solvable.
${VoiceInput.supported ? '\nThe microphone turns on voice input. Say moves like "three plus four times four": they\'re worked out left to right like a calculator, so that\'s 28. Saying a number on its own picks that card, so "ten over ten, five times five, minus one" makes 24 from 10, 10, 5, 5. You can also say "negative two", "eight thirds", undo, redo, start over and skip.\n' : ''}${kIsWeb ? '\nKeyboard (same as 4nums.com): 1–4, the numpad or M , J K pick cards (1–9 or M , . J K L U I O with more cards), Q W E R pick + − × ÷, A adds all, S multiplies all, Esc undoes, ` redoes.\n' : ''}
The bars at the top open the leaderboards: solve all 1362 classic puzzles as fast as you can, or as many as possible in 10 minutes for any target.

In settings you can change the target (including fractions, or a random target at four difficulty levels), the number of cards, and the puzzle difficulty range. For the classic game (24 with four cards) puzzles are ordered by average solve times of all 1362 possible puzzles, measured at www.4nums.com; other games use a difficulty model fitted to that data.'''),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }

  String _clock(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: scheme.inversePrimary,
        title: Text(_run?.category.title ?? 'Two Dozen'),
        actions: [
          if (_run == null)
            IconButton(
              icon: const Icon(Icons.leaderboard_outlined),
              tooltip: 'Leaderboards',
              onPressed: _openLeaderboards,
            ),
          if (VoiceInput.supported)
            IconButton(
              icon: Icon(_voice.enabled ? Icons.mic : Icons.mic_none),
              isSelected: _voice.enabled,
              tooltip: _voice.enabled ? 'Turn off voice input' : 'Voice input',
              onPressed: _toggleVoice,
            ),
          IconButton(icon: const Icon(Icons.help_outline), tooltip: 'How to play', onPressed: _openHelpDialog),
          IconButton(icon: const Icon(Icons.settings), tooltip: 'Settings', onPressed: _openSettings),
        ],
      ),
      body: Focus(
        autofocus: true,
        onKeyEvent: _handleKey,
        child: SafeArea(
          child: LayoutBuilder(builder: (context, constraints) {
            final width = constraints.maxWidth;
            final opSize = min((width - 32 - 3 * 12) / 4, min(84.0, constraints.maxHeight / 9));
            return Column(
              children: [
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    if (_run != null)
                      TextButton.icon(
                        onPressed: _confirmEndRun,
                        icon: const Icon(Icons.stop),
                        label: const Text('End run'),
                      )
                    else ...[
                      TextButton.icon(
                        onPressed: restartSession,
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('Restart'),
                      ),
                      TextButton.icon(
                        onPressed: _inputEnabled ? _showSolution : null,
                        icon: const Icon(Icons.lightbulb_outline),
                        label: const Text('Solution'),
                      ),
                    ],
                    if (_run != null && !_run!.category.timed)
                      TextButton.icon(
                        onPressed: _inputEnabled ? _pauseRun : null,
                        icon: const Icon(Icons.pause),
                        label: const Text('Pause'),
                      ),
                    TextButton.icon(
                      onPressed: _inputEnabled ? _skip : (_error != null ? () => _loadNext() : null),
                      icon: Icon(_countdown ? Icons.check : Icons.skip_next),
                      label: Text(_countdown ? 'Done' : 'Skip'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _buildHeader(theme),
                if (_voice.enabled) _buildVoiceBar(theme),
                // The actions used to sit below the operators; the space they took
                // is kept there so the cards and operators stay where they were.
                Expanded(
                  child: Padding(padding: const EdgeInsets.only(bottom: 28), child: _buildBoard(theme)),
                ),
                _buildButtonRow([
                  for (final op in Op.values)
                    _GameButton(
                      size: opSize,
                      active: opSelect == op,
                      onPressed: () => opPress(op),
                      child: Text(op.symbol, style: TextStyle(fontSize: opSize * 0.4)),
                    ),
                ]),
                const SizedBox(height: 12),
                _buildButtonRow([
                  _GameButton(
                    size: opSize,
                    onPressed: historyPoint > 0 ? undo : null,
                    child: Text('«', style: TextStyle(fontSize: opSize * 0.4)),
                  ),
                  _GameButton(
                    size: opSize,
                    onPressed: () => combineAll(Op.add),
                    child: Text('++', style: TextStyle(fontSize: opSize * 0.32)),
                  ),
                  _GameButton(
                    size: opSize,
                    onPressed: () => combineAll(Op.mul),
                    child: Text('××', style: TextStyle(fontSize: opSize * 0.32)),
                  ),
                  _GameButton(
                    size: opSize,
                    onPressed: historyPoint < history.length - 1 ? redo : null,
                    child: Text('»', style: TextStyle(fontSize: opSize * 0.4)),
                  ),
                ]),
                const SizedBox(height: 48),
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme) {
    final scheme = theme.colorScheme;
    final statStyle = theme.textTheme.headlineMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final target = _puzzle?.target;
    final run = _run;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _countdown && !_settings.countdownTimed
                  ? const SizedBox.shrink()
                  : _countdown
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.hourglass_bottom, color: _countdownLeft <= 5 ? scheme.error : null),
                          const SizedBox(width: 6),
                          Text('${max(_countdownLeft, 0)}',
                              style: statStyle?.copyWith(color: _countdownLeft <= 5 ? scheme.error : null)),
                        ])
                      : _settings.timerEnabled || run != null
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              const Icon(Icons.timer_outlined),
                              const SizedBox(width: 6),
                              Text(run == null ? _clock(timerSeconds) : formatMs(run.clockSeconds * 1000), style: statStyle),
                            ])
                          : const SizedBox.shrink(),
            ),
          ),
          Container(
            constraints: const BoxConstraints(minWidth: 96),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('TARGET',
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer, letterSpacing: 1.5)),
                SizedBox(
                  height: 48,
                  child: target == null
                      ? const SizedBox.shrink()
                      : FittedBox(
                          child:
                              FracText(target, fontSize: 40, color: scheme.onPrimaryContainer, weight: FontWeight.bold),
                        ),
                ),
                if (_settings.showDifficulty && !_countdown)
                  _DifficultyDots(_puzzle?.percentile, color: scheme.onPrimaryContainer),
              ],
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.emoji_events_outlined),
                  const SizedBox(width: 6),
                  Text('${run?.solved ?? numSolves}', style: statStyle),
                ]),
                if (run != null && !run.category.timed)
                  Text('of ${run.total}', style: theme.textTheme.labelSmall),
                if (_puzzle?.deckSize != null)
                  Text('${_puzzle!.deckIndex} / ${_puzzle!.deckSize}', style: theme.textTheme.labelSmall),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  /// What voice mode last heard, and any word it couldn't use.
  Widget _buildVoiceBar(ThemeData theme) {
    final scheme = theme.colorScheme;
    final listening = _voice.listening;
    final text = _heard.length > 60 ? '…${_heard.substring(_heard.length - 60)}' : _heard;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          children: [
            Icon(listening ? Icons.mic : Icons.mic_off_outlined,
                size: 20, color: listening ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text.isEmpty ? 'Try “three plus four times four”' : text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: text.isEmpty ? scheme.onSurfaceVariant.withValues(alpha: 0.7) : scheme.onSurface,
                ),
              ),
            ),
            if (_voiceError != null) ...[
              const SizedBox(width: 8),
              Text(_voiceError!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBoard(ThemeData theme) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: _openSettings, child: const Text('Open settings')),
            ],
          ),
        ),
      );
    }
    if (_puzzle == null || _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final run = _run;
    if (run != null && run.paused) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => setState(run.resume),
          icon: const Icon(Icons.play_arrow),
          label: const Text('Resume'),
        ),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final n = numbers.length;
      final cols = n == 4 ? 2 : 3;
      final rows = (n / cols).ceil();
      const gap = 16.0;
      final size = [
        (constraints.maxWidth - 48 - (cols - 1) * gap) / cols,
        (constraints.maxHeight - 32 - (rows - 1) * gap) / rows,
        200.0,
      ].reduce(min);
      return Center(
        child: SizedBox(
          width: cols * size + (cols - 1) * gap,
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: gap,
            runSpacing: gap,
            children: [
              for (var i = 0; i < n; ++i)
                Opacity(
                  opacity: numbers[i] == null ? 0.0 : 1.0,
                  child: IgnorePointer(
                    ignoring: numbers[i] == null,
                    child: _GameButton(
                      size: size,
                      active: numSelect == i,
                      onPressed: () => numberPress(i),
                      child: numbers[i] == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: EdgeInsets.all(size * 0.12),
                              child: FittedBox(child: FracText(numbers[i]!, fontSize: size * 0.36)),
                            ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildButtonRow(List<Widget> buttons) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final (i, b) in buttons.indexed) ...[
          if (i > 0) const SizedBox(width: 12),
          b,
        ],
      ],
    );
  }
}

/// Square button used for cards and operations; filled when [active].
class _GameButton extends StatelessWidget {
  final double size;
  final bool active;
  final VoidCallback? onPressed;
  final Widget child;

  const _GameButton({
    required this.size,
    required this.child,
    this.onPressed,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = ElevatedButton.styleFrom(
      padding: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
    );
    return SizedBox(
      width: size,
      height: size,
      child: active
          ? FilledButton(onPressed: onPressed, style: style, child: Center(child: child))
          : FilledButton.tonal(onPressed: onPressed, style: style, child: Center(child: child)),
    );
  }
}

/// Renders a number, drawing fractions stacked with a bar.
class FracText extends StatelessWidget {
  final Frac value;
  final double fontSize;
  final Color? color;
  final FontWeight? weight;

  const FracText(this.value, {super.key, required this.fontSize, this.color, this.weight});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: fontSize, color: color, fontWeight: weight, height: 1.1);
    final sign = value.isNegative ? '−' : '';
    if (value.isInteger) return Text('$sign${value.n.abs()}', style: style);
    final small = style.copyWith(fontSize: fontSize * 0.62);
    final barColor = color ?? DefaultTextStyle.of(context).style.color ?? Theme.of(context).colorScheme.onSurface;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (sign.isNotEmpty) Text(sign, style: style),
        IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${value.n.abs()}', style: small, textAlign: TextAlign.center),
              Container(height: max(1.5, fontSize * 0.06), color: barColor),
              Text('${value.d}', style: small, textAlign: TextAlign.center),
            ],
          ),
        ),
      ],
    );
  }
}

/// Five dots showing where the current puzzle sits in the difficulty ranking.
class _DifficultyDots extends StatelessWidget {
  final double? percentile;
  final Color color;
  const _DifficultyDots(this.percentile, {required this.color});

  @override
  Widget build(BuildContext context) {
    final filled = percentile == null ? 0 : (percentile! * 5).floor().clamp(0, 4) + 1;
    return Tooltip(
      message: 'Puzzle difficulty',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 5; ++i)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i < filled ? color : color.withValues(alpha: 0.25),
              ),
            ),
        ],
      ),
    );
  }
}
