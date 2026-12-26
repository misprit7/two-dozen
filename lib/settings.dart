import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'engine/countdown.dart';
import 'engine/frac.dart';
import 'engine/generator.dart';
import 'games.dart';
import 'leaderboard.dart';
import 'leaderboard_page.dart';

const List<Color> themeColors = [
  Colors.deepOrange,
  Colors.cyan,
  Colors.purple,
  Colors.lime,
  Colors.indigo,
  Colors.pink,
];

enum TargetTier {
  easy('Easy'),
  medium('Medium'),
  hard('Hard'),
  expert('Expert');

  final String label;
  const TargetTier(this.label);
}

/// Reads a target typed by the player: the number, or null and what's wrong with it.
(Frac?, String?) parseTarget(String text) {
  final f = Frac.tryParse(text);
  if (f == null) return (null, 'Enter a number like 24, -5, 7/3 or 2.5');
  if (f.n.abs() > 99999 || f.d > 1000) return (null, 'That target is too large');
  return (f, null);
}

class AppSettings {
  final SharedPreferences _prefs;

  AppSettings(this._prefs);

  int getIntSetting(String key, int defaultValue) {
    return _prefs.getInt(key) ?? defaultValue;
  }

  bool getBoolSetting(String key, bool defaultValue) {
    return _prefs.getBool(key) ?? defaultValue;
  }

  double getDoubleSetting(String key, double defaultValue) {
    return _prefs.getDouble(key) ?? defaultValue;
  }

  String getStringSetting(String key, String defaultValue) {
    return _prefs.getString(key) ?? defaultValue;
  }

  bool hasSetting(String key) => _prefs.containsKey(key);

  Future<void> setIntSetting(String key, int value) async {
    await _prefs.setInt(key, value);
  }

  Future<void> setBoolSetting(String key, bool value) async {
    await _prefs.setBool(key, value);
  }

  Future<void> setDoubleSetting(String key, double value) async {
    await _prefs.setDouble(key, value);
  }

  Future<void> setStringSetting(String key, String value) async {
    await _prefs.setString(key, value);
  }
}

class Settings {
  /// Puzzle difficulty range as percentiles: 0 = easiest hand, 1 = hardest.
  double minDifficulty = 0;
  double maxDifficulty = 1;
  bool timerEnabled = true;
  bool darkMode = false;
  Color themeColor = Colors.deepOrange;
  String target = '24';
  bool randomTarget = false;
  TargetTier targetTier = TargetTier.easy;
  int cards = 4;
  bool useAll = true;
  bool showDifficulty = false;

  /// Deal every puzzle in the difficulty range once before repeating any.
  bool shuffleAll = false;

  /// Timed rounds played by the rules in engine/countdown.dart, which replace
  /// the target, card and difficulty settings.
  bool countdown = false;
  int countdownLarge = 2;

  /// Whether Countdown rounds run against the clock; without it a round lasts until Done.
  bool countdownTimed = true;

  Settings copy() => Settings()
    ..minDifficulty = minDifficulty
    ..maxDifficulty = maxDifficulty
    ..timerEnabled = timerEnabled
    ..darkMode = darkMode
    ..themeColor = themeColor
    ..target = target
    ..randomTarget = randomTarget
    ..targetTier = targetTier
    ..cards = cards
    ..useAll = useAll
    ..showDifficulty = showDifficulty
    ..shuffleAll = shuffleAll
    ..countdown = countdown
    ..countdownLarge = countdownLarge
    ..countdownTimed = countdownTimed;

  Frac get fixedTarget => Frac.tryParse(target) ?? classicTarget;

  /// "Use all cards" is only offered for hands small enough to search fully.
  bool get effectiveUseAll => !countdown && useAll && cards <= maxUseAllCards;

  bool get isClassicMode => !randomTarget && isClassic(fixedTarget, cards, effectiveUseAll);

  /// Going through every puzzle needs the complete list of hands, which only
  /// exists for a fixed target with four cards.
  bool get canShuffleAll => !randomTarget && cards == 4;
  bool get effectiveShuffleAll => !countdown && shuffleAll && canShuffleAll;

  /// Changes to anything in this key mean the current puzzle no longer fits.
  String get puzzleKey => countdown ? 'countdown|$countdownLarge' : _standardKey;

  String get _standardKey => '${randomTarget ? 'random:${targetTier.name}' : fixedTarget}|$cards|$effectiveUseAll'
      '|$minDifficulty|$maxDifficulty|$effectiveShuffleAll';
}

Settings readSettings(AppSettings appSettings) {
  Settings ret = Settings();
  if (appSettings.hasSetting('minPercentile')) {
    ret.minDifficulty = appSettings.getDoubleSetting('minPercentile', 0);
    ret.maxDifficulty = appSettings.getDoubleSetting('maxPercentile', 1);
  } else {
    // Older versions stored indices into the 24 games list.
    ret.minDifficulty = appSettings.getIntSetting('minDifficulty', 0) / games.length;
    ret.maxDifficulty = appSettings.getIntSetting('maxDifficulty', games.length) / games.length;
  }
  ret.minDifficulty = ret.minDifficulty.clamp(0.0, 1.0);
  ret.maxDifficulty = ret.maxDifficulty.clamp(ret.minDifficulty, 1.0);
  ret.themeColor = Color(appSettings.getIntSetting('themeColor', Colors.deepOrange.toARGB32()));
  ret.timerEnabled = appSettings.getBoolSetting('timerEnabled', true);
  ret.darkMode = appSettings.getBoolSetting('darkMode', false);
  ret.target = appSettings.getStringSetting('target', '24');
  if (Frac.tryParse(ret.target) == null) ret.target = '24';
  ret.randomTarget = appSettings.getBoolSetting('randomTarget', false);
  ret.targetTier = TargetTier.values[appSettings.getIntSetting('targetTier', 0).clamp(0, TargetTier.values.length - 1)];
  ret.cards = appSettings.getIntSetting('cards', 4).clamp(minCards, maxCards);
  ret.useAll = appSettings.getBoolSetting('useAll', true);
  ret.showDifficulty = appSettings.getBoolSetting('showDifficulty', false);
  ret.shuffleAll = appSettings.getBoolSetting('shuffleAll', false);
  ret.countdown = appSettings.getBoolSetting('countdown', false);
  ret.countdownLarge = appSettings.getIntSetting('countdownLarge', 2).clamp(0, countdownMaxLarge);
  ret.countdownTimed = appSettings.getBoolSetting('countdownTimed', true);

  if (!themeColors.map((c) => c.toARGB32()).contains(ret.themeColor.toARGB32())) {
    ret.themeColor = themeColors[0];
  }

  return ret;
}

void saveSettings(AppSettings appSettings, Settings s) {
  appSettings.setDoubleSetting('minPercentile', s.minDifficulty);
  appSettings.setDoubleSetting('maxPercentile', s.maxDifficulty);
  appSettings.setIntSetting('themeColor', s.themeColor.toARGB32());
  appSettings.setBoolSetting('timerEnabled', s.timerEnabled);
  appSettings.setBoolSetting('darkMode', s.darkMode);
  appSettings.setStringSetting('target', s.target);
  appSettings.setBoolSetting('randomTarget', s.randomTarget);
  appSettings.setIntSetting('targetTier', s.targetTier.index);
  appSettings.setIntSetting('cards', s.cards);
  appSettings.setBoolSetting('useAll', s.useAll);
  appSettings.setBoolSetting('showDifficulty', s.showDifficulty);
  appSettings.setBoolSetting('shuffleAll', s.shuffleAll);
  appSettings.setBoolSetting('countdown', s.countdown);
  appSettings.setIntSetting('countdownLarge', s.countdownLarge);
  appSettings.setBoolSetting('countdownTimed', s.countdownTimed);
}

class ColorSelector extends StatelessWidget {
  final ValueChanged<Color> onSelect;
  final Color selected;

  const ColorSelector({super.key, required this.onSelect, required this.selected});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.center,
      children: themeColors.map((color) {
        final isSelected = color.toARGB32() == selected.toARGB32();
        return GestureDetector(
          onTap: () => onSelect(color),
          child: Container(
            margin: const EdgeInsets.all(6.0),
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color,
              border: Border.all(
                color: isSelected ? Theme.of(context).colorScheme.onSurface : Colors.transparent,
                width: 3.0,
              ),
              borderRadius: BorderRadius.circular(10.0),
            ),
            child: isSelected ? const Icon(Icons.check, color: Colors.white) : null,
          ),
        );
      }).toList(),
    );
  }
}

/// Full-screen settings editor. Every change is reported straight away through
/// [onChanged]; pops with a [LeaderboardCategory] if the player starts a run.
class SettingsPage extends StatefulWidget {
  final Settings initialSettings;
  final ValueChanged<Settings> onChanged;
  final AppSettings appSettings;
  final LeaderboardService leaderboards;

  /// During a leaderboard run the game is fixed, so only display settings are offered.
  final bool inRun;

  const SettingsPage({
    super.key,
    required this.initialSettings,
    required this.onChanged,
    required this.appSettings,
    required this.leaderboards,
    this.inRun = false,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late Settings _settings;
  late TextEditingController _targetController;
  String? _targetError;

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings.copy();
    _targetController = TextEditingController(text: _settings.target);
  }

  @override
  void dispose() {
    _targetController.dispose();
    super.dispose();
  }

  void _change(VoidCallback edit) {
    setState(edit);
    widget.onChanged(_settings.copy());
  }

  void _setTarget(String text) {
    final (target, error) = parseTarget(text);
    if (target == null) {
      setState(() => _targetError = error);
      return;
    }
    _change(() {
      _targetError = null;
      _settings.target = '$target';
    });
  }

  void _startRun(LeaderboardCategory category) => Navigator.of(context).pop(category);

  Future<void> _openLeaderboards(LeaderboardCategory category) async {
    final start = await Navigator.of(context).push<LeaderboardCategory>(
      MaterialPageRoute(
        builder: (_) => LeaderboardPage(
          service: widget.leaderboards,
          appSettings: widget.appSettings,
          initialCategory: category,
        ),
      ),
    );
    if (start != null && mounted) _startRun(start);
  }

  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    String percent(double v) => '${(v * 100).round()}%';
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('Settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (widget.inRun)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text('The game settings are fixed during a leaderboard run. End the run to change them.'),
            )
          else ...[
            ..._leaderboardSettings(),
            _section('Game'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Standard'), icon: Icon(Icons.grid_view)),
                  ButtonSegment(value: true, label: Text('Countdown'), icon: Icon(Icons.hourglass_bottom)),
                ],
                selected: {_settings.countdown},
                onSelectionChanged: (s) => _change(() => _settings.countdown = s.first),
              ),
            ),
            if (_settings.countdown) ..._countdownSettings() else ..._standardSettings(percent),
          ],
          _section('Display'),
          if (widget.inRun || !_settings.countdown)
            SwitchListTile(
              title: const Text('Show timer'),
              value: _settings.timerEnabled,
              onChanged: (v) => _change(() => _settings.timerEnabled = v),
            ),
          if (widget.inRun || !_settings.countdown)
            SwitchListTile(
              title: const Text('Show difficulty'),
              value: _settings.showDifficulty,
              onChanged: (v) => _change(() => _settings.showDifficulty = v),
            ),
          SwitchListTile(
            title: const Text('Dark mode'),
            value: _settings.darkMode,
            onChanged: (v) => _change(() => _settings.darkMode = v),
          ),
          ColorSelector(
            selected: _settings.themeColor,
            onSelect: (c) => _change(() => _settings.themeColor = c),
          ),
        ],
      ),
    );
  }

  List<Widget> _leaderboardSettings() {
    final tenMinutes = LeaderboardCategory.tenMinutes(_settings.fixedTarget);
    final saved = LeaderboardRun.savedProgress(widget.appSettings);
    return [
      _section('Leaderboards'),
      ListTile(
        title: Text(LeaderboardCategory.all.title),
        subtitle: Text(saved == null ? 'Fastest to solve every classic puzzle' : '$saved solved so far. The clock doesn\'t stop while you\'re away.'),
        trailing: FilledButton.tonal(
          onPressed: () => _startRun(LeaderboardCategory.all),
          child: Text(saved == null ? 'Start' : 'Resume'),
        ),
        onTap: () => _openLeaderboards(LeaderboardCategory.all),
      ),
      ListTile(
        title: Text(tenMinutes.title),
        subtitle: const Text('Most solved in 10 minutes. Tap to see scores or pick another target.'),
        trailing: FilledButton.tonal(onPressed: () => _startRun(tenMinutes), child: const Text('Start')),
        onTap: () => _openLeaderboards(tenMinutes),
      ),
    ];
  }

  List<Widget> _countdownSettings() => [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Text('Six numbers, a three-digit target and $countdownSeconds seconds on the clock. '
              'Every step has to give a whole number above zero, and you don\'t have to use every number.\n\n'
              'Hitting the target scores 10 points, getting within 5 scores 7 and within 10 scores 5. '
              'When the clock runs out, the closest number you have on the board is the one that counts.'),
        ),
        _section('Large numbers'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<int>(
            segments: [
              for (var n = 0; n <= countdownMaxLarge; ++n) ButtonSegment(value: n, label: Text('$n')),
            ],
            selected: {_settings.countdownLarge},
            showSelectedIcon: false,
            onSelectionChanged: (s) => _change(() => _settings.countdownLarge = s.first),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text('How many of the six come from 25, 50, 75 and 100. The rest are from 1 to 10.'),
        ),
        _section('Clock'),
        SwitchListTile(
          title: const Text('$countdownSeconds-second clock'),
          subtitle: const Text('Turn off to take as long as you like and press Done to hand in your answer.'),
          value: _settings.countdownTimed,
          onChanged: (v) => _change(() => _settings.countdownTimed = v),
        ),
      ];

  List<Widget> _standardSettings(String Function(double) percent) => [
        _section('Target'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Fixed'), icon: Icon(Icons.flag)),
              ButtonSegment(value: true, label: Text('Random'), icon: Icon(Icons.casino)),
            ],
            selected: {_settings.randomTarget},
            onSelectionChanged: (s) => _change(() => _settings.randomTarget = s.first),
          ),
        ),
        const SizedBox(height: 16),
        if (!_settings.randomTarget) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _targetController,
              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
              decoration: InputDecoration(
                labelText: 'Target number',
                helperText: 'e.g. 24, −5, 7/3 or 2.5',
                errorText: _targetError,
                border: const OutlineInputBorder(),
              ),
              onChanged: _setTarget,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Wrap(
              spacing: 8,
              children: ['24', '10', '100', '1/2', '2025'].map((t) {
                return ActionChip(
                  label: Text(t),
                  onPressed: () {
                    _targetController.text = t;
                    _setTarget(t);
                  },
                );
              }).toList(),
            ),
          ),
        ] else ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<TargetTier>(
              segments: TargetTier.values.map((t) => ButtonSegment(value: t, label: Text(t.label))).toList(),
              selected: {_settings.targetTier},
              showSelectedIcon: false,
              onSelectionChanged: (s) => _change(() => _settings.targetTier = s.first),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text('Each puzzle gets a new target. Harder tiers pick targets that are '
                'rarer and need more involved solutions, like large numbers or fractions.'),
          ),
        ],
        _section('Cards'),
        ListTile(
          title: const Text('Number of cards'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.remove),
                onPressed: _settings.cards > minCards ? () => _change(() => --_settings.cards) : null,
              ),
              Text('${_settings.cards}', style: Theme.of(context).textTheme.titleLarge),
              IconButton(
                icon: const Icon(Icons.add),
                onPressed: _settings.cards < maxCards ? () => _change(() => ++_settings.cards) : null,
              ),
            ],
          ),
        ),
        SwitchListTile(
          title: const Text('Must use every card'),
          subtitle: Text(_settings.cards > maxUseAllCards
              ? 'Available with up to $maxUseAllCards cards'
              : _settings.useAll
                  ? 'Combine all cards into the target'
                  : 'Reach the target using any of the cards'),
          value: _settings.effectiveUseAll,
          onChanged: _settings.cards > maxUseAllCards ? null : (v) => _change(() => _settings.useAll = v),
        ),
        _section('Puzzle difficulty'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: RangeSlider(
            values: RangeValues(_settings.minDifficulty, _settings.maxDifficulty),
            divisions: 20,
            labels: RangeLabels(percent(_settings.minDifficulty), percent(_settings.maxDifficulty)),
            onChanged: (v) => setState(() {
              if (v.end - v.start < 0.05) return;
              _settings.minDifficulty = v.start;
              _settings.maxDifficulty = v.end;
            }),
            onChangeEnd: (_) => widget.onChanged(_settings.copy()),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              const Text('Easiest'),
              const Spacer(),
              Text('${percent(_settings.minDifficulty)} – ${percent(_settings.maxDifficulty)}'),
              const Spacer(),
              const Text('Hardest'),
            ],
          ),
        ),
        SwitchListTile(
          title: const Text('Every puzzle once'),
          subtitle: Text(_settings.canShuffleAll
              ? 'Go through all the puzzles in this range before repeating any'
              : 'Available with a fixed target and 4 cards'),
          value: _settings.effectiveShuffleAll,
          onChanged: _settings.canShuffleAll ? (v) => _change(() => _settings.shuffleAll = v) : null,
        ),
      ];
}
