import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:two_dozen/engine/frac.dart';
import 'package:two_dozen/engine/generator.dart';
import 'package:two_dozen/games.dart';
import 'package:two_dozen/leaderboard.dart';
import 'package:two_dozen/main.dart';
import 'package:two_dozen/puzzle_service.dart';
import 'package:two_dozen/settings.dart';

void main() {
  late AppSettings store;
  var now = DateTime(2026);
  void wait(Duration d) => now = now.add(d);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = AppSettings(await SharedPreferences.getInstance());
    now = DateTime(2026);
  });

  test('categories round-trip through their ids', () {
    for (final c in [
      LeaderboardCategory.all,
      LeaderboardCategory.tenMinutes(classicTarget),
      LeaderboardCategory.tenMinutes(Frac(-14, 6)),
    ]) {
      expect(LeaderboardCategory.tryParse(c.id), c);
    }
    expect(LeaderboardCategory.tenMinutes(Frac(-14, 6)).id, '10min:-7/3');
    expect(LeaderboardCategory.tryParse('10min:x'), isNull);
    expect(LeaderboardCategory.tryParse('other'), isNull);
  });

  test('the classic run covers every puzzle, and every hand can be dealt', () async {
    final service = PuzzleService(store);
    final hands = await service.handIds(classicTarget);
    expect(hands.toSet().length, 1362); // also hardcoded in supabase/schema.sql
    expect(games.length, 1362);
    final p = await service.hand(classicTarget, hands.last);
    expect((List.of(p.hand)..sort()).join(','), (hands.last.split(',').map(int.parse).toList()..sort()).join(','));
  });

  test('a timed run counts down, ignores pauses in play and expires', () {
    final run = LeaderboardRun.start(LeaderboardCategory.tenMinutes(Frac(10)), ['a', 'b', 'c'], now: () => now);
    expect(run.clockSeconds, 600);
    run.resume();
    wait(const Duration(seconds: 90));
    run.solve();
    expect(run.clockSeconds, 510);
    expect(run.expired, isFalse);
    wait(const Duration(seconds: 510));
    expect(run.expired, isTrue);
    expect(run.result.solves, 1);
    expect(run.result.ms, 90000); // when the last puzzle was solved, not when time ran out
  });

  test('skipped hands come back at the end', () {
    final run = LeaderboardRun.start(LeaderboardCategory.all, ['a', 'b', 'c'], now: () => now)..resume();
    final skipped = run.queue.first;
    run.skip();
    run.solve();
    run.solve();
    expect(run.queue, [skipped]);
    run.solve();
    expect(run.done, isTrue);
    expect(run.solved, 3);
  });

  test('an untimed run can be paused, saved and picked up again', () {
    const hands = ['a', 'b', 'c'];
    final run = LeaderboardRun.start(LeaderboardCategory.all, hands, now: () => now)..resume();
    wait(const Duration(seconds: 5));
    run.solve();
    wait(const Duration(seconds: 2));
    run.pause();
    wait(const Duration(hours: 3));
    run.save(store);
    expect(LeaderboardRun.savedProgress(store), 1);

    final back = LeaderboardRun.restore(store, hands, now: () => now)!;
    expect(back.paused, isTrue);
    expect(back.queue, run.queue);
    expect(back.elapsedMs, 7000);
    back.resume();
    wait(const Duration(seconds: 1));
    expect(back.elapsedMs, 8000);

    expect(LeaderboardRun.restore(store, ['a', 'b']), isNull);
    LeaderboardRun.clearSaved(store);
    expect(LeaderboardRun.savedProgress(store), isNull);
    expect(LeaderboardRun.restore(store, hands), isNull);
  });

  test('times are formatted with hours only when needed', () {
    expect(formatMs(581999), '9:41');
    expect(formatMs(3723000), '1:02:03');
  });

  testWidgets('settings apply straight away', (tester) async {
    final seen = <Settings>[];
    await tester.pumpWidget(MaterialApp(
      home: SettingsPage(
        initialSettings: Settings(),
        onChanged: seen.add,
        appSettings: store,
        leaderboards: LeaderboardService(store),
      ),
    ));
    expect(find.text('Save'), findsNothing);
    await tester.tap(find.text('Countdown'));
    await tester.pump();
    expect(seen.last.countdown, isTrue);
  });

  testWidgets('a run can be started from settings', (tester) async {
    Future<void> settle() async {
      for (var i = 0; i < 60; ++i) {
        await Future.delayed(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.runAsync(() async {
      await tester.pumpWidget(MyApp(appSettings: store));
      await settle();
      await tester.tap(find.byIcon(Icons.settings));
      await settle();
      await tester.tap(find.text('Start').first);
      await settle();
      expect(find.text('All 1362 puzzles'), findsOneWidget);
      expect(find.text('of 1362'), findsOneWidget);
      expect(find.text('Solution'), findsNothing);

      // Pausing hides the cards until the run is resumed.
      await tester.tap(find.text('Pause'));
      await settle();
      expect(find.text('Resume'), findsOneWidget);
    });
  });
}
