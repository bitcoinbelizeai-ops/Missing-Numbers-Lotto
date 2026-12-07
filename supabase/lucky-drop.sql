-- Lucky Drop members leaderboard (7 Dec 2026). Paste into Supabase > SQL Editor and Run. Safe to run again.
-- Same pattern as talk.sql: RLS on, NO policies, the site only reaches the table through the checked functions below.
-- Anti-cheat (the game runs in the browser, so this is "make cheating hard", not impossible):
--   * a member starts each game on the server (ld_start) and gets a ticket; only that ticket can be finished once
--   * the finish is refused if the game was too fast for its moves, or the score is impossible for its moves/top ball
--   * start/finish rates are limited per member. Suspended members are hidden from the board.

create table if not exists public.lucky_drop_games (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  started_at  timestamptz not null default now(),
  finished_at timestamptz,
  score       int  check (score between 0 and 50000000),
  top_ball    int  check (top_ball between 1 and 40),
  moves       int  check (moves between 1 and 20000)
);
create index if not exists lucky_drop_games_user_idx  on public.lucky_drop_games (user_id, started_at desc);
create index if not exists lucky_drop_games_score_idx on public.lucky_drop_games (finished_at, score desc) where finished_at is not null;

alter table public.lucky_drop_games enable row level security;
revoke all on public.lucky_drop_games from anon, authenticated;

-- start a game: returns the ticket id
create or replace function public.ld_start()
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); g uuid;
begin
  if exists (select 1 from public.lucky_drop_games where user_id = u and started_at > now() - interval '3 seconds') then
    raise exception 'Please wait a moment';
  end if;
  if (select count(*) from public.lucky_drop_games where user_id = u and started_at > now() - interval '1 day') >= 400 then
    raise exception 'That''s a lot of games today! The leaderboard opens again tomorrow';
  end if;
  -- tidy: unfinished tickets older than 2 days are dropped
  delete from public.lucky_drop_games where user_id = u and finished_at is null and started_at < now() - interval '2 days';
  insert into public.lucky_drop_games (user_id) values (u) returning id into g;
  return g;
end $$;

-- finish a game: returns this member's best score and rank (all time)
create or replace function public.ld_finish(p_game uuid, p_score int, p_top int, p_moves int)
returns table (best int, rank_all bigint, rank_week bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); g public.lucky_drop_games;
begin
  select * into g from public.lucky_drop_games where id = p_game and user_id = u for update;
  if not found then raise exception 'Game not found'; end if;
  if g.finished_at is not null then raise exception 'Game already saved'; end if;
  if g.started_at < now() - interval '24 hours' then raise exception 'Game too old to save'; end if;
  if p_moves is null or p_moves < 1 or p_moves > 20000 then raise exception 'Score not accepted'; end if;
  if p_top is null or p_top < 1 or p_top > 40 then raise exception 'Score not accepted'; end if;
  if p_score is null or p_score < 0 then raise exception 'Score not accepted'; end if;
  -- humans need time: at least 0.2 s per drop (the game itself never drops faster than 0.25 s)
  if extract(epoch from now() - g.started_at) < p_moves * 0.2 then raise exception 'Score not accepted'; end if;
  -- a merge into ball v scores at most v*10*count*2^(chain-1); this cap is far above real play
  if p_score > p_moves * (p_top * 10) * 64 then raise exception 'Score not accepted'; end if;
  -- the top ball needs enough drops to build it (each merge step needs at least one drop)
  if p_top > 7 and p_moves < (p_top - 6) * 2 then raise exception 'Score not accepted'; end if;
  update public.lucky_drop_games set finished_at = now(), score = p_score, top_ball = p_top, moves = p_moves where id = p_game;
  return query
    with b as (select user_id, max(score) s from public.lucky_drop_games where finished_at is not null group by user_id),
         w as (select user_id, max(score) s from public.lucky_drop_games
               where finished_at >= date_trunc('week', now() at time zone 'America/Belize') at time zone 'America/Belize' group by user_id)
    select (select s from b where user_id = u),
           (select count(*) + 1 from b where s > (select s from b where user_id = u)),
           (select count(*) + 1 from w where s > coalesce((select s from w where user_id = u), -1));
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

revoke all on function public.ld_start() from public, anon;
revoke all on function public.ld_finish(uuid, int, int, int) from public, anon;
revoke all on function public.ld_board(text, int) from public;
grant execute on function public.ld_start() to authenticated;
grant execute on function public.ld_finish(uuid, int, int, int) to authenticated;
grant execute on function public.ld_board(text, int) to anon, authenticated;
