import 'package:flutter/material.dart';

import 'engine/frac.dart';
import 'engine/generator.dart';
import 'games.dart';
import 'leaderboard.dart';
import 'settings.dart';

/// Shows the leaderboards; pops with a [LeaderboardCategory] to start a run in it.
class LeaderboardPage extends StatefulWidget {
  final LeaderboardService service;
  final AppSettings appSettings;
  final LeaderboardCategory initialCategory;

  const LeaderboardPage({
    super.key,
    required this.service,
    required this.appSettings,
    required this.initialCategory,
  });

  @override
  State<LeaderboardPage> createState() => _LeaderboardPageState();
}

class _LeaderboardPageState extends State<LeaderboardPage> {
  late LeaderboardCategory _category = widget.initialCategory;
  late final TextEditingController _targetController = TextEditingController(text: '${_category.target}');
  String? _targetError;
  late Future<List<LeaderboardEntry>> _entries;
  List<Frac> _targets = [classicTarget, Frac(10), Frac(100)];

  @override
  void initState() {
    super.initState();
    _entries = _fetch(sendFirst: true)..ignore();
    _fetchTargets();
  }

  @override
  void dispose() {
    _targetController.dispose();
    super.dispose();
  }

  Future<List<LeaderboardEntry>> _fetch({bool sendFirst = false}) async {
    final category = _category;
    if (sendFirst && widget.service.configured) await widget.service.sendUnsent();
    return widget.service.top(category);
  }

  Future<void> _fetchTargets() async {
    try {
      final active = await widget.service.activeTargets();
      if (mounted && active.isNotEmpty) setState(() => _targets = {classicTarget, ...active}.toList());
    } on LeaderboardException {
      // The list of scores already says what went wrong.
    }
  }

  void _show(LeaderboardCategory category) {
    setState(() {
      _category = category;
      _targetError = null;
      _entries = _fetch()..ignore(); // The builder shows the error; it may start listening late.
    });
  }

  void _setTarget(String text) {
    final (target, error) = parseTarget(text);
    if (target == null) {
      setState(() => _targetError = error);
    } else {
      _show(LeaderboardCategory.tenMinutes(target));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final saved = _category.timed ? null : LeaderboardRun.savedProgress(widget.appSettings);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: theme.colorScheme.inversePrimary,
        title: const Text('Leaderboards'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () => setState(() {
              _entries = _fetch(sendFirst: true)..ignore();
            }),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SegmentedButton<bool>(
                segments: [
                  ButtonSegment(value: false, label: Text('All ${games.length}')),
                  const ButtonSegment(value: true, label: Text('10 minutes')),
                ],
                selected: {_category.timed},
                onSelectionChanged: (s) {
                  if (s.first) {
                    _setTarget(_targetController.text);
                    // An unfinished number in the box shouldn't block the tab.
                    if (_targetError != null) _show(LeaderboardCategory.tenMinutes(classicTarget));
                  } else {
                    _show(LeaderboardCategory.all);
                  }
                },
              ),
            ),
            if (_category.timed) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _targetController,
                  keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                  textInputAction: TextInputAction.go,
                  decoration: InputDecoration(
                    labelText: 'Target number',
                    errorText: _targetError,
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.search),
                      tooltip: 'Show this target',
                      onPressed: () => _setTarget(_targetController.text),
                    ),
                  ),
                  onSubmitted: _setTarget,
                ),
              ),
              SizedBox(
                height: 56,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  children: [
                    for (final t in _targets)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text('$t'.replaceAll('-', '−')),
                          selected: t == _category.target,
                          onSelected: (_) {
                            _targetController.text = '$t';
                            _show(LeaderboardCategory.tenMinutes(t));
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                _category.timed
                    ? 'Solve as many as you can in 10 minutes with four cards, using all of them. '
                        'Ties go to whoever got there first. The clock can\'t be paused.'
                    : 'Solve every classic puzzle once, as fast as you can. No skipping or pausing, but after every '
                        '$breakEvery you get a break of up to ${breakLength.inMinutes} minutes off the clock.',
                style: theme.textTheme.bodySmall,
              ),
            ),
            Expanded(child: _buildEntries(theme)),
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => Navigator.of(context).pop(_category),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(saved == null ? 'Start: ${_category.title}' : 'Resume: $saved of ${games.length} solved'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEntries(ThemeData theme) {
    return FutureBuilder<List<LeaderboardEntry>>(
      future: _entries,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final entries = snapshot.data;
        if (entries == null || entries.isEmpty) {
          final message = entries == null ? '${snapshot.error}' : 'No scores yet. The top spot is yours to take.';
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                widget.service.hasUnsent ? '$message\n\nYou have a result waiting to be sent.' : message,
                textAlign: TextAlign.center,
              ),
            ),
          );
        }
        return ListView.builder(
          itemCount: entries.length,
          itemBuilder: (context, i) {
            final e = entries[i];
            return ListTile(
              dense: true,
              leading: SizedBox(width: 32, child: Text('${i + 1}', style: theme.textTheme.titleMedium)),
              title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: _category.timed ? Text('last solve at ${formatMs(e.ms)}') : null,
              trailing: Text(_category.timed ? '${e.solves}' : formatMs(e.ms), style: theme.textTheme.titleMedium),
            );
          },
        );
      },
    );
  }
}

/// Shows how a run went and offers to submit it; pops with the name to submit
/// under, or null to discard the result.
class RunResultDialog extends StatefulWidget {
  final LeaderboardResult result;
  final String initialName;

  const RunResultDialog({super.key, required this.result, required this.initialName});

  @override
  State<RunResultDialog> createState() => _RunResultDialogState();
}

class _RunResultDialogState extends State<RunResultDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.result;
    return AlertDialog(
      title: Text(r.category.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              r.category.timed ? '${r.solves} solved' : 'Finished in ${formatMs(r.ms)}',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              maxLength: maxNameLength,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'Shown publicly with your score',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Discard')),
        FilledButton(onPressed: _name.text.trim().isEmpty ? null : _submit, child: const Text('Submit')),
      ],
    );
  }
}
