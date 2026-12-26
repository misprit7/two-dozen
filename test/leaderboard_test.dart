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

  test('a timed run counts down and expires', () {
    final run = LeaderboardRun.start(LeaderboardCategory.tenMinutes(Frac(10)), ['a', 'b', 'c'], now: () => now);
    expect(run.clockSeconds, 600);
    run.start();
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
    final run = LeaderboardRun.start(LeaderboardCategory.tenMinutes(Frac(10)), ['a', 'b', 'c'], now: () => now)
      ..start();
    final skipped = run.queue.first;
    run.skip();
    run.solve();
    run.solve();
    expect(run.queue, [skipped]);
    run.solve();
    expect(run.done, isTrue);
    expect(run.solved, 3);
  });

  test('the full set gives a break off the clock after every 100', () {
    final run = LeaderboardRun.start(LeaderboardCategory.all, [for (var i = 0; i < 250; ++i) '$i'], now: () => now)
      ..start();
    void solve100() {
      for (var i = 0; i < 100; ++i) {
        expect(run.onBreak, isFalse);
        wait(const Duration(seconds: 1));
        run.solve();
      }
    }

    final first = run.queue.first;
    run.skip(); // not allowed here
    expect(run.queue.first, first);

    solve100();
    expect(run.onBreak, isTrue);
    wait(const Duration(minutes: 4));
    expect(run.breakLeft, const Duration(minutes: 1));
    expect(run.elapsedMs, 100000);
    run.endBreak();
    expect(run.onBreak, isFalse);

    solve100();
    wait(const Duration(minutes: 5, seconds: 3)); // left to run out, the clock starts by itself
    expect(run.onBreak, isFalse);
    expect(run.elapsedMs, 203000);
    run.endBreak(); // too late to matter
    expect(run.elapsedMs, 203000);

    for (var i = 0; i < 50; ++i) {
      run.solve();
    }
    expect(run.done, isTrue);
    expect(run.result.ms, 203000);
  });

  test('a saved run carries on with the clock still going', () {
    const hands = ['a', 'b', 'c'];
    final run = LeaderboardRun.start(LeaderboardCategory.all, hands, now: () => now)..start();
    wait(const Duration(seconds: 5));
    run.solve();
    run.save(store);
    wait(const Duration(hours: 1));
    expect(LeaderboardRun.savedProgress(store), 1);

    final back = LeaderboardRun.restore(store, hands, now: () => now)!;
    expect(back.queue, run.queue);
    expect(back.started, isTrue);
    expect(back.elapsedMs, 3605000);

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

      expect(find.text('Skip'), findsNothing);
      expect(find.text('Pause'), findsNothing);

      // Ending it goes back to the normal game and forgets the progress.
      expect(LeaderboardRun.savedProgress(store), 0);
      await tester.tap(find.text('End run'));
      await settle();
      await tester.tap(find.text('End run').last);
      await settle();
      expect(find.text('Solution'), findsOneWidget);
      expect(LeaderboardRun.savedProgress(store), isNull);
    });
  });
}
