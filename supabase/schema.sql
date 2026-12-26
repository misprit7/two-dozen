-- Leaderboard backend. Paste into the Supabase SQL editor and run once;
-- running it again is harmless. Needs Postgres 15 or later.

create table if not exists public.scores (
  category text not null,
  player uuid not null,
  name text not null,
  solves int not null,
  ms int not null,
  achieved_at timestamptz not null default now(),
  primary key (category, player)
);

create index if not exists scores_ranking on public.scores (category, solves desc, ms, achieved_at);

-- The API can read everything except the player ids, which are what lets a
-- device replace its own score, and can only write through submit_score.
alter table public.scores enable row level security;
revoke all on public.scores from anon, authenticated;
grant select (category, name, solves, ms, achieved_at) on public.scores to anon, authenticated;
drop policy if exists "scores are public" on public.scores;
create policy "scores are public" on public.scores for select to anon, authenticated using (true);

create or replace view public.leaderboard_categories with (security_invoker = true) as
  select category, count(*)::int as players from public.scores group by category;
revoke all on public.leaderboard_categories from anon, authenticated;
grant select on public.leaderboard_categories to anon, authenticated;

-- Records a score, keeping each player's best per category, and returns that
-- best score's rank. Scores are reported by the client, so this only rejects
-- impossible ones.
create or replace function public.submit_score(
  p_category text, p_player uuid, p_name text, p_solves int, p_ms int
) returns int
language plpgsql security definer set search_path = '' as $$
declare
  v_name text := btrim(regexp_replace(p_name, '[[:cntrl:][:space:]]+', ' ', 'g'));
  v_target text[];
  v_best public.scores;
begin
  if p_category is null or p_player is null or p_solves is null or p_ms is null then
    raise exception 'missing value';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 20 then
    raise exception 'name must be 1 to 20 characters';
  end if;
  if p_solves < 1 or p_ms < p_solves::bigint * 400 then
    raise exception 'impossible score';
  end if;

  if p_category = 'all' then
    if p_solves <> 1362 then raise exception 'incomplete run'; end if;
  else
    v_target := regexp_match(p_category, '^10min:(0|-?[1-9][0-9]{0,4})(?:/([1-9][0-9]{0,3}))?$');
    -- Only lowest terms, so that 1/2 and 2/4 can't be separate boards.
    if v_target is null
      or v_target[2]::int not between 2 and 1000
      or gcd(v_target[1]::int, v_target[2]::int) <> 1 then
      raise exception 'unknown category';
    end if;
    if p_ms > 600000 then raise exception 'over time'; end if;
  end if;

  insert into public.scores as s (category, player, name, solves, ms)
  values (p_category, p_player, v_name, p_solves, p_ms)
  on conflict (category, player) do update set
    name = excluded.name,
    solves = case when (excluded.solves, -excluded.ms) > (s.solves, -s.ms) then excluded.solves else s.solves end,
    ms = case when (excluded.solves, -excluded.ms) > (s.solves, -s.ms) then excluded.ms else s.ms end,
    achieved_at = case when (excluded.solves, -excluded.ms) > (s.solves, -s.ms) then now() else s.achieved_at end
  returning * into v_best;

  return 1 + (
    select count(*) from public.scores o
    where o.category = p_category
      and (o.solves > v_best.solves
        or (o.solves = v_best.solves and o.ms < v_best.ms)
        or (o.solves = v_best.solves and o.ms = v_best.ms and o.achieved_at < v_best.achieved_at))
  );
end $$;

revoke all on function public.submit_score(text, uuid, text, int, int) from public;
grant execute on function public.submit_score(text, uuid, text, int, int) to anon, authenticated;
