# two_dozen

The 24 game, generalized: combine cards with + − × ÷ to hit a target.

- **Classic mode** (target 24, four cards, use all of them): puzzles are ordered by
  the empirically measured average solve times from www.4nums.com (`lib/games.dart`).
- **Any target**: whole numbers, negatives, fractions (`7/3`) or decimals.
- **Random targets** in four tiers (easy → expert).
- **4–9 cards**, optionally without having to use them all.
- Solution hints, skip, undo/redo, timer, dark mode and theme colours.
- **Every puzzle once**: go through all the hands in the difficulty range in a shuffled
  order before repeating any (fixed target, four cards); progress is saved.
- **Countdown mode**: six numbers (your choice of how many large ones), a three-digit
  target and 30 seconds (the clock can be turned off); whole positive numbers only, 10 points for exact, 7 within 5,
  5 within 10 (`lib/engine/countdown.dart`).
- **Leaderboards**: fastest to solve all 1362 classic puzzles, and most solved in 10
  minutes for any target (`lib/leaderboard.dart`). Start a run from settings.
- **Voice input**: say moves like "three plus four times four" (worked left to right,
  so 28); naming a number on its own picks that card (`lib/engine/voice.dart`).

## Difficulty model

`lib/engine/solver.dart` enumerates every distinct way to make the target (dynamic
programming over sub-multisets of the hand, exact rational arithmetic) and scores a
hand as `−log Σ exp(−cost)` over those derivations plus a few whole-hand terms. Step
costs penalize fractions, negatives, large intermediates and so on. The weights were
fitted so that ranking all 1362 solvable hands for 24 reproduces the measured
ordering as closely as possible (Spearman ρ ≈ 0.85, 0.83 on held-out puzzles), and
the same model ranks hands for any other target.

Random-target tiers come from `tool/calibrate_targets.dart`, which scores a sample of
hands for each candidate target and ranks targets by the median score of the hands
that can make them plus a rarity penalty (−ln of the fraction of hands that can). It
writes `lib/engine/target_tiers.dart`:

```sh
dart compile exe tool/calibrate_targets.dart -o /tmp/calib
for c in "4 all" "4 any" "5 all" "5 any" "6 all" "6 any" "7 any" "8 any" "9 any"; do
  /tmp/calib ${=c} /tmp/$(echo $c | tr ' ' _).json &
done; wait
/tmp/calib --emit /tmp/{4_all,4_any,5_all,5_any,6_all,6_any,7_any,8_any,9_any}.json
```

For 7–9 cards in any-subset mode, solutions are searched among sub-hands of up to
5–6 cards and intermediate values are pruned, to keep generation fast on a phone.

## Leaderboards

Scores live in a Supabase project. To set one up, run `supabase/schema.sql` in its SQL
editor and put the project URL and publishable (anon) key in `lib/leaderboard_config.dart`.
Until then runs can still be played, and submitted results wait on the device.

Scores are reported by the app, so the backend can only reject impossible ones; remove
anything suspicious from the `scores` table by hand.

## Running

```sh
flutter test
flutter run -d chrome     # quickest way to try it
flutter run -d <iphone>   # needs Xcode
```

## Web build

```sh
tool/build_web.sh         # build/web, served from /two-dozen/ (override with BASE_HREF)
```

The site is GitHub Pages from the `gh-pages` branch, which holds the contents of
`build/web`; `.github/workflows/ci.yml` publishes it on every push to `main` that passes
the checks. The script fills the cache version and precache list into `web/sw.js`,
which serves the whole app cache-first so it works offline.
