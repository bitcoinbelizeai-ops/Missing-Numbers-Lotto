-- Guest likes + Admin "Site numbers" (8 Dec 2026).
-- Anyone can like a draw without an account: once per phone/browser (a random id saved on that device).
-- The device id is never stored as is: only a salted hash. Flood guard: at most 5 guest likes per internet
-- address per draw and 40 guest like taps per address per hour (address = Cloudflare cf-connecting-ip, hashed).
-- Paste the whole file into Supabase > SQL Editor and press Run. Safe to run again.
-- If talk.sql is ever run again, run this file again afterwards (talk.sql puts the members-only counts back). Needs talk.sql and
-- alerts-flood-guard-2026-12-04.sql (push_salt) to be in place first.

create table if not exists public.draw_guest_likes (
  draw_id    text not null,
  gkey       text not null,                 -- sha256(device id + salt)
  ipkey      text,                          -- sha256(internet address + salt), for the flood guard
  created_at timestamptz not null default now(),
  primary key (draw_id, gkey)
);
create index if not exists draw_guest_likes_ip on public.draw_guest_likes (draw_id, ipkey);

create table if not exists public.guest_like_rate (
  ipkey text not null,
  at    timestamptz not null default now()
);
create index if not exists guest_like_rate_ip_at on public.guest_like_rate (ipkey, at);

alter table public.draw_guest_likes enable row level security;
alter table public.guest_like_rate  enable row level security;
revoke all on public.draw_guest_likes, public.guest_like_rate from anon, authenticated;

-- total likes on a draw = member likes + guest likes
create or replace function public.talk_like_total(p_draw text)
returns int language sql stable security definer set search_path = public, pg_temp as $$
  select (select count(*)::int from public.draw_likes l where l.draw_id = p_draw)
       + (select count(*)::int from public.draw_guest_likes g where g.draw_id = p_draw)
$$;

create or replace function public.talk_gkey(p_device uuid)
returns text language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select case when p_device is null then null
    else encode(extensions.digest(convert_to('guest:' || p_device::text, 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex') end
$$;

-- counts for the site (anyone). p_device = this phone's guest id, so a guest sees their own like.
drop function if exists public.talk_counts(text[]);
create or replace function public.talk_counts(p_ids text[], p_device uuid default null)
returns table (draw_id text, likes int, comments int, liked boolean)
language sql stable security definer set search_path = public, pg_temp as $$
  select i.id,
         public.talk_like_total(i.id),
         (select count(*)::int from public.comments c where c.draw_id = i.id and not c.hidden),
         coalesce(auth.uid() is not null and exists (select 1 from public.draw_likes l where l.draw_id = i.id and l.user_id = auth.uid()), false)
         or coalesce(p_device is not null and exists (select 1 from public.draw_guest_likes g where g.draw_id = i.id and g.gkey = public.talk_gkey(p_device)), false)
  from (select distinct unnest(p_ids[1:8]) as id) i
  where public.talk_draw_ok(i.id)
$$;

-- member like: same as before, but the count it returns now includes guest likes
create or replace function public.talk_like(p_draw text)
returns table (liked boolean, likes int)
language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); now_liked boolean;
begin
  if not public.talk_draw_open(p_draw) then raise exception 'This draw is closed for likes'; end if;
  if exists (select 1 from public.draw_likes l where l.draw_id = p_draw and l.user_id = u) then
    delete from public.draw_likes l where l.draw_id = p_draw and l.user_id = u; now_liked := false;
  else
    insert into public.draw_likes (draw_id, user_id) values (p_draw, u); now_liked := true;
  end if;
  return query select now_liked, public.talk_like_total(p_draw);
end $$;

-- guest like (no account): tap again to take it back
create or replace function public.talk_guest_like(p_draw text, p_device uuid)
returns table (liked boolean, likes int)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare g text; ip text; ipk text; now_liked boolean;
begin
  -- signed-in members like with their account (talk_like checks suspension); this door is for visitors only
  if auth.uid() is not null then raise exception 'Please like with your account'; end if;
  if p_device is null then raise exception 'Please try again'; end if;
  if not public.talk_draw_open(p_draw) then raise exception 'This draw is closed for likes'; end if;
  g := public.talk_gkey(p_device);
  ip := nullif(trim(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip', '')), '');
  if ip is not null then
    ipk := encode(extensions.digest(convert_to(ip, 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex');
    delete from public.guest_like_rate where at < now() - interval '1 day';
    if (select count(*) from public.guest_like_rate r where r.ipkey = ipk and r.at > now() - interval '1 hour') >= 40 then
      raise exception 'Too many likes for now, please try again later';
    end if;
    insert into public.guest_like_rate (ipkey) values (ipk);
  end if;
  if exists (select 1 from public.draw_guest_likes x where x.draw_id = p_draw and x.gkey = g) then
    delete from public.draw_guest_likes x where x.draw_id = p_draw and x.gkey = g; now_liked := false;
  else
    if ipk is not null and (select count(*) from public.draw_guest_likes x where x.draw_id = p_draw and x.ipkey = ipk) >= 5 then
      raise exception 'Too many likes from this connection';
    end if;
    if (select count(*) from public.draw_guest_likes x where x.created_at > now() - interval '1 hour') >= 2000 then
      raise exception 'Too many likes for now, please try again later';
    end if;
    insert into public.draw_guest_likes (draw_id, gkey, ipkey) values (p_draw, g, ipk); now_liked := true;
  end if;
  return query select now_liked, public.talk_like_total(p_draw);
end $$;

-- Admin "Site numbers": totals and the last 7 days (admins only; the database checks the role)
create or replace function public.admin_numbers()
returns table (item text, total int, last7 int)
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare w timestamptz := now() - interval '7 days';
begin
  if not coalesce(public.is_admin(), false) then raise exception 'Admins only'; end if;
  return query
    select 'members'::text, (select count(*)::int from public.profiles where age_range is not null),
           (select count(*)::int from public.profiles where age_range is not null and created_at > w)
    union all select 'alerts', (select count(*)::int from public.push_alerts), (select count(*)::int from public.push_alerts where created_at > w)
    union all select 'likes', (select count(*)::int from public.draw_likes) + (select count(*)::int from public.draw_guest_likes),
           (select count(*)::int from public.draw_likes where created_at > w) + (select count(*)::int from public.draw_guest_likes where created_at > w)
    union all select 'comments', (select count(*)::int from public.comments where not hidden), (select count(*)::int from public.comments where not hidden and created_at > w)
    union all select 'ld_games', (select count(*)::int from public.lucky_drop_games where finished_at is not null),
           (select count(*)::int from public.lucky_drop_games where finished_at > w)
    union all select 'ld_players', (select count(distinct user_id)::int from public.lucky_drop_games where finished_at is not null),
           (select count(distinct user_id)::int from public.lucky_drop_games where finished_at > w);
end $$;

revoke all on function public.talk_like_total(text), public.talk_gkey(uuid) from public, anon, authenticated;
revoke all on function public.talk_counts(text[], uuid), public.talk_guest_like(text, uuid), public.admin_numbers() from public;
grant execute on function public.talk_counts(text[], uuid), public.talk_guest_like(text, uuid) to anon, authenticated;
grant execute on function public.admin_numbers() to authenticated;
