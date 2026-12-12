import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:two_dozen/engine/generator.dart';
import 'package:two_dozen/engine/pool_codec.dart';
import 'package:two_dozen/puzzle_service.dart';
import 'package:two_dozen/settings.dart';

String id(Puzzle p) => (List.of(p.hand)..sort()).join(',');

void main() {
  test('every puzzle once deals each hand in the range before repeating', () async {
    SharedPreferences.setMockInitialValues({});
    final store = AppSettings(await SharedPreferences.getInstance());
    final settings = Settings()
      ..shuffleAll = true
      ..minDifficulty = 0
      ..maxDifficulty = 0.01;

    var service = PuzzleService(store);
    final first = await service.next(settings);
    final size = first.deckSize!;
    expect(first.deckIndex, 1);
    expect(size, inInclusiveRange(10, 20)); // 1% of the 1362 classic hands

    final seen = {id(first)};
    for (var i = 2; i <= size ~/ 2; ++i) {
      service.prefetch(settings);
      final p = await service.next(settings);
      expect(p.deckIndex, i);
      expect(seen.add(id(p)), isTrue);
    }

    // A new session carries on from where the saved deck left off.
    service = PuzzleService(store);
    for (var i = size ~/ 2 + 1; i <= size; ++i) {
      final p = await service.next(settings);
      expect(p.deckIndex, i);
      expect(seen.add(id(p)), isTrue);
    }
    expect(seen.length, size);

    // Then the deck is reshuffled and starts again.
    final again = await service.next(settings);
    expect(again.deckIndex, 1);
    expect(seen.contains(id(again)), isTrue);
  });

  test('restart starts a new run on a different puzzle', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = Settings()
      ..shuffleAll = true
      ..minDifficulty = 0
      ..maxDifficulty = 0.01;
    final service = PuzzleService(AppSettings(await SharedPreferences.getInstance()));
    var current = await service.next(settings);
    for (var i = 0; i < 40; ++i) {
      if (i.isOdd) current = await service.next(settings);
      service.prefetch(settings);
      service.restartDeck();
      final p = await service.next(settings);
      expect(p.deckIndex, 1);
      expect(id(p), isNot(id(current)));
      current = p;
    }
  });

  test('every puzzle once only applies to a fixed target with four cards', () {
    final s = Settings()..shuffleAll = true;
    expect(s.effectiveShuffleAll, isTrue);
    expect((s.copy()..cards = 5).effectiveShuffleAll, isFalse);
    expect((s.copy()..randomTarget = true).effectiveShuffleAll, isFalse);
  });

  test('pools survive the trip through the web worker encoding', () {
    const request = PoolRequest('7/3', 5, true, deals: 40, seed: 7);
    final sent = decodeRequest(jsonDecode(jsonEncode(encodeRequest(request))) as Map<String, dynamic>);
    final pool = buildPool(sent);
    final back = decodePool(jsonDecode(jsonEncode(encodePool(pool))) as List);
    expect(pool, isNotEmpty);
    expect(back.length, pool.length);
    for (var i = 0; i < pool.length; ++i) {
      expect(back[i].hand, pool[i].hand);
      expect(back[i].score, pool[i].score);
      expect(back[i].solution.join('; '), pool[i].solution.join('; '));
    }
  });
}
