-- Lucky Drop members leaderboard (7 Dec 2026, replay version). Paste into Supabase > SQL Editor and Run. Safe to run again.
-- Same pattern as talk.sql: RLS on, NO policies, the site only reaches the table through the checked functions below.
-- Anti-cheat: the server REPLAYS every game (security scan 7 Dec, finding F1: scores sent by the phone were trusted).
--   * ld_start gives the member a ticket AND a seed. The seed decides every ball that comes up (same maths in game.js).
--   * The phone sends only its list of moves. ld_finish replays them with the seed, refuses any illegal move,
--     and stores the score, top ball and move count IT worked out. The phone's own score is never used.
--   * Still checked: one save per ticket, 24 h limit, at least 0.2 s per drop (checked before the replay),
--     at most 3 refused tries per game, 150 games a day, 3 s between starts.
--   * Known limit: the phone must know the coming balls to play smoothly, so a bot could still play well;
--     but every saved score now comes from legal moves at human speed.
--   Move list codes: 0-4 = drop in column 1-5, 9 = swap, 100 + column*10 + row = pop that ball (column 0-4, row 0-6).

create table if not exists public.lucky_drop_games (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  started_at  timestamptz not null default now(),
  finished_at timestamptz,
  score       int  check (score between 0 and 50000000),
  top_ball    int  check (top_ball between 1 and 40),
  moves       int  check (moves between 1 and 20000)
);
alter table public.lucky_drop_games add column if not exists seed bigint;
alter table public.lucky_drop_games add column if not exists tries int not null default 0;   -- refused save attempts (max 3 per game)
create index if not exists lucky_drop_games_user_idx  on public.lucky_drop_games (user_id, started_at desc);
create index if not exists lucky_drop_games_score_idx on public.lucky_drop_games (finished_at, score desc) where finished_at is not null;

alter table public.lucky_drop_games enable row level security;
revoke all on public.lucky_drop_games from anon, authenticated;

-- the old versions trusted the phone's score: remove them
drop function if exists public.ld_finish(uuid, int, int, int);
drop function if exists public.ld_start();

-- next ball: Park-Miller step, then a weighted pick of 1..top (small numbers more likely). Mirrors spawn() in game.js.
create or replace function public.ld__spawn(p_rs bigint, p_made int, out o_rs bigint, out o_v int)
language plpgsql immutable set search_path = public, pg_temp as $$
declare top int := least(greatest(4, p_made - 2), 7); x bigint;
begin
  o_rs := (p_rs * 48271) % 2147483647;
  x := o_rs % (top * (top + 1) / 2);
  for k in 1..top loop
    x := x - (top + 1 - k);
    if x < 0 then o_v := k; return; end if;
  end loop;
  o_v := 1;
end $$;

-- replay a whole game from its seed and move list, exactly as game.js plays it
create or replace function public.ld_replay(p_seed bigint, p_log int[])
returns table (r_score bigint, r_top int, r_moves int, r_over boolean, r_error text)
language plpgsql immutable set search_path = public, pg_temp as $$
declare
  rs bigint := p_seed;
  g int[] := array_fill(0, array[35]);        -- ball id in cell (column c, row i) at index c*7+i+1 (row 0 = bottom)
  ln int[] := array[0, 0, 0, 0, 0];           -- balls in each column
  vals int[] := array_fill(0, array[1]);      -- value of each ball id
  nid int := 0;
  cur int; nxt int; sc bigint := 0; swaps int := 3; pops int := 1; made int := 4; npa bigint := 2500;
  mv int := 0; isover boolean := false;
  a int; c int; i int; j int; t int; cc int; ii int; step int := 0;
  q int[]; rest int[]; mvd int[]; oldg int[];
  qid int; pc int; pi int; bv int; cnt int; chain int;
  hasl boolean; hasr boolean; hasb boolean; hasa boolean; ok boolean;
begin
  if p_seed is null or p_seed < 1 or p_seed > 2147483646 then
    return query select 0::bigint, 0, 0, false, 'bad seed'; return;
  end if;
  if p_log is null or coalesce(array_length(p_log, 1), 0) < 1 or array_length(p_log, 1) > 21000 then
    return query select 0::bigint, 0, 0, false, 'bad move list'; return;
  end if;
  select s.o_rs, s.o_v into rs, cur from public.ld__spawn(rs, made) s;
  select s.o_rs, s.o_v into rs, nxt from public.ld__spawn(rs, made) s;

  foreach a in array p_log loop
    step := step + 1;
    if a is null then return query select sc, made, mv, isover, 'empty move ' || step; return; end if;
    if isover then return query select sc, made, mv, isover, 'move after game over at ' || step; return; end if;

    if a between 0 and 4 then                                   -- drop
      c := a;
      if ln[c + 1] >= 7 and vals[g[c * 7 + 7]] <> cur then
        return query select sc, made, mv, isover, 'drop into a full column at ' || step; return;
      end if;
      mv := mv + 1; t := cur; cur := nxt;
      select s.o_rs, s.o_v into rs, nxt from public.ld__spawn(rs, made) s;
      if ln[c + 1] < 7 then
        nid := nid + 1; vals[nid] := t;
        g[c * 7 + ln[c + 1] + 1] := nid; ln[c + 1] := ln[c + 1] + 1;
        q := array[nid]; chain := 0;
      else                                                      -- full column, matching top ball: merge straight in
        qid := g[c * 7 + 7]; vals[qid] := vals[qid] + 1; chain := 1;
        sc := sc + vals[qid] * 10;
        if vals[qid] > made then made := vals[qid]; end if;
        q := array[qid];
      end if;
    elsif a = 9 then                                            -- swap (no gravity, no after-move checks)
      if swaps < 1 then return query select sc, made, mv, isover, 'swap with none left at ' || step; return; end if;
      t := cur; cur := nxt; nxt := t; swaps := swaps - 1;
      continue;
    elsif a between 100 and 146 and (a - 100) % 10 <= 6 then    -- pop one ball
      c := (a - 100) / 10; i := (a - 100) % 10;
      if pops < 1 or i >= ln[c + 1] then
        return query select sc, made, mv, isover, 'bad pop at ' || step; return;
      end if;
      pops := pops - 1; oldg := g;
      for j in i .. ln[c + 1] - 2 loop g[c * 7 + j + 1] := g[c * 7 + j + 2]; end loop;
      g[c * 7 + ln[c + 1]] := 0; ln[c + 1] := ln[c + 1] - 1;
      q := '{}';
      for cc in 0..4 loop for ii in 0 .. ln[cc + 1] - 1 loop
        if oldg[cc * 7 + ii + 1] <> g[cc * 7 + ii + 1] then q := q || g[cc * 7 + ii + 1]; end if;
      end loop; end loop;
      chain := 0;
    else
      return query select sc, made, mv, isover, 'unknown move at ' || step; return;
    end if;

    -- resolve: touching equal balls merge, gravity, repeat (same order as resolve() in game.js)
    while coalesce(array_length(q, 1), 0) > 0 loop
      qid := q[1]; q := q[2:array_length(q, 1)];
      pc := -1;
      for cc in 0..4 loop for ii in 0 .. ln[cc + 1] - 1 loop
        if g[cc * 7 + ii + 1] = qid then pc := cc; pi := ii; end if;
      end loop; end loop;
      if pc < 0 then continue; end if;
      bv := vals[qid];
      hasl := pc > 0 and pi < ln[pc] and vals[g[(pc - 1) * 7 + pi + 1]] = bv;
      hasr := pc < 4 and pi < ln[pc + 2] and vals[g[(pc + 1) * 7 + pi + 1]] = bv;
      hasb := pi > 0 and vals[g[pc * 7 + pi]] = bv;
      hasa := pi + 1 < ln[pc + 1] and vals[g[pc * 7 + pi + 2]] = bv;
      cnt := coalesce(hasl, false)::int + coalesce(hasr, false)::int + coalesce(hasb, false)::int + coalesce(hasa, false)::int;
      if cnt = 0 then continue; end if;
      chain := chain + 1; oldg := g;
      -- remove the matches, highest row first
      if hasa then
        for j in pi + 1 .. ln[pc + 1] - 2 loop g[pc * 7 + j + 1] := g[pc * 7 + j + 2]; end loop;
        g[pc * 7 + ln[pc + 1]] := 0; ln[pc + 1] := ln[pc + 1] - 1;
      end if;
      if hasl then
        cc := pc - 1;
        for j in pi .. ln[cc + 1] - 2 loop g[cc * 7 + j + 1] := g[cc * 7 + j + 2]; end loop;
        g[cc * 7 + ln[cc + 1]] := 0; ln[cc + 1] := ln[cc + 1] - 1;
      end if;
      if hasr then
        cc := pc + 1;
        for j in pi .. ln[cc + 1] - 2 loop g[cc * 7 + j + 1] := g[cc * 7 + j + 2]; end loop;
        g[cc * 7 + ln[cc + 1]] := 0; ln[cc + 1] := ln[cc + 1] - 1;
      end if;
      if hasb then
        for j in pi - 1 .. ln[pc + 1] - 2 loop g[pc * 7 + j + 1] := g[pc * 7 + j + 2]; end loop;
        g[pc * 7 + ln[pc + 1]] := 0; ln[pc + 1] := ln[pc + 1] - 1;
      end if;
      -- merge into the ball, score it
      bv := bv + cnt; vals[qid] := bv;
      sc := sc + bv::bigint * 10 * cnt * (1::bigint << (chain - 1));
      if bv > made then made := bv; end if;
      -- balls that moved (gravity), left to right, bottom to top
      mvd := '{}';
      for cc in 0..4 loop for ii in 0 .. ln[cc + 1] - 1 loop
        if oldg[cc * 7 + ii + 1] <> g[cc * 7 + ii + 1] then mvd := mvd || g[cc * 7 + ii + 1]; end if;
      end loop; end loop;
      rest := '{}';
      if coalesce(array_length(q, 1), 0) > 0 then
        foreach t in array q loop
          if t <> qid and not (t = any (mvd)) then rest := rest || t; end if;
        end loop;
      end if;
      q := array[qid] || mvd || rest;
    end loop;

    -- after the move: Pops earned, and is the game over?
    while sc >= npa loop pops := pops + 1; npa := npa + 2500; end loop;
    ok := false;
    for cc in 0..4 loop if ln[cc + 1] < 7 or vals[g[cc * 7 + 7]] = cur then ok := true; end if; end loop;
    if not ok then
      ok := false;
      if swaps > 0 then
        for cc in 0..4 loop if ln[cc + 1] < 7 or vals[g[cc * 7 + 7]] = nxt then ok := true; end if; end loop;
      end if;
      if pops = 0 and not ok then isover := true; end if;
    end if;
  end loop;

  -- top ball: highest made by merging (or the highest on the board if nothing passed 4)
  t := 0;
  for cc in 0..4 loop for ii in 0 .. ln[cc + 1] - 1 loop t := greatest(t, vals[g[cc * 7 + ii + 1]]); end loop; end loop;
  return query select sc, greatest(t, case when made > 4 then made else 0 end), mv, isover, null::text;
end $$;

-- start a game: returns {"id": ticket, "seed": number}
create or replace function public.ld_start()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); g uuid; s bigint;
begin
  if exists (select 1 from public.lucky_drop_games where user_id = u and started_at > now() - interval '3 seconds') then
    raise exception 'Please wait a moment';
  end if;
  if (select count(*) from public.lucky_drop_games where user_id = u and started_at > now() - interval '1 day') >= 150 then
    raise exception 'That''s a lot of games today! The leaderboard opens again tomorrow';
  end if;
  -- tidy: unfinished tickets older than 2 days are dropped
  delete from public.lucky_drop_games where user_id = u and finished_at is null and started_at < now() - interval '2 days';
  s := (('x' || substr(md5(gen_random_uuid()::text), 1, 8))::bit(32)::bigint % 2147483646) + 1;
  insert into public.lucky_drop_games (user_id, seed) values (u, s) returning id into g;
  return jsonb_build_object('id', g, 'seed', s);
end $$;

-- finish a game: replays the moves, stores the server's own result, returns it with the member's ranks
create or replace function public.ld_finish(p_game uuid, p_log int[])
returns table (best int, rank_all bigint, rank_week bigint, score int, top_ball int)
language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); g public.lucky_drop_games; r record; n int; drops int; secs numeric; good boolean := false;
begin
  select * into g from public.lucky_drop_games lg where lg.id = p_game and lg.user_id = u for update;
  if not found then raise exception 'Game not found'; end if;
  if g.finished_at is not null then raise exception 'Game already saved'; end if;
  if g.started_at < now() - interval '24 hours' then raise exception 'Game too old to save'; end if;
  if g.seed is null or g.tries >= 3 then raise exception 'Score not accepted'; end if;
  -- cheap checks first, so a bad list never costs a replay: size, and enough time for the drops in it
  -- (humans need time: at least 0.2 s per drop; the game itself never drops faster than 0.25 s)
  n := coalesce(array_length(p_log, 1), 0);
  secs := extract(epoch from now() - g.started_at);
  select count(*) into drops from unnest(p_log) a where a between 0 and 4;
  if n >= 1 and n <= 21000 and drops <= 20000 and secs >= drops * 0.2 then
    select * into r from public.ld_replay(g.seed, p_log);
    good := r.r_error is null and r.r_over and r.r_moves between 1 and 20000 and r.r_score <= 50000000 and r.r_top <= 40;
  end if;
  if not coalesce(good, false) then
    -- refused: count the try (kept, because nothing is raised) and return no row; the game shows "not accepted"
    update public.lucky_drop_games lg set tries = lg.tries + 1 where lg.id = p_game;
    return;
  end if;
  update public.lucky_drop_games lg set finished_at = now(), score = r.r_score, top_ball = greatest(1, r.r_top), moves = r.r_moves
    where lg.id = p_game;
  return query
    with b as (select lg.user_id, max(lg.score) s from public.lucky_drop_games lg where lg.finished_at is not null group by lg.user_id),
         w as (select lg.user_id, max(lg.score) s from public.lucky_drop_games lg
               where lg.finished_at >= date_trunc('week', now() at time zone 'America/Belize') at time zone 'America/Belize' group by lg.user_id)
    select (select b.s from b where b.user_id = u),
           (select count(*) + 1 from b where b.s > (select b2.s from b b2 where b2.user_id = u)),
           (select count(*) + 1 from w where w.s > coalesce((select w2.s from w w2 where w2.user_id = u), -1)),
           r.r_score::int, greatest(1, r.r_top);
end $$;

-- the board: top N for 'week' (Monday 00:00 Belize time) or 'all'; anyone can read nicknames + scores
create or replace function public.ld_board(p_period text default 'week', p_limit int default 20)
returns table (rank bigint, nickname text, score int, top_ball int, is_me boolean)
language sql stable security definer set search_path = public, auth, pg_temp as $$
  with g as (
    select distinct on (lg.user_id) lg.user_id, lg.score, lg.top_ball, lg.finished_at
    from public.lucky_drop_games lg
    where lg.finished_at is not null
      and (p_period = 'all' or lg.finished_at >= date_trunc('week', now() at time zone 'America/Belize') at time zone 'America/Belize')
    order by lg.user_id, lg.score desc, lg.finished_at asc
  )
  select rank() over (order by g.score desc, g.finished_at asc), p.nickname, g.score, g.top_ball, g.user_id = auth.uid()
  from g
  join public.profiles p on p.id = g.user_id and p.nickname is not null
  join auth.users au on au.id = g.user_id and (au.banned_until is null or au.banned_until <= now())
  order by g.score desc, g.finished_at asc
  limit least(greatest(coalesce(p_limit, 20), 1), 50)
$$;

-- the replay helpers are internal: only the checked functions above call them
revoke all on function public.ld__spawn(bigint, int) from public, anon, authenticated;
revoke all on function public.ld_replay(bigint, int[]) from public, anon, authenticated;
revoke all on function public.ld_start() from public, anon;
revoke all on function public.ld_finish(uuid, int[]) from public, anon;
revoke all on function public.ld_board(text, int) from public;
grant execute on function public.ld_start() to authenticated;
grant execute on function public.ld_finish(uuid, int[]) to authenticated;
grant execute on function public.ld_board(text, int) to anon, authenticated;
