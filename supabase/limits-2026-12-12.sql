-- Fairer limits for alert sign-ups and guest likes (12 Dec 2026 site scan, Low items 1 + 2). Safe to run more than once.
-- To apply: paste this whole file into Supabase -> SQL Editor -> New query, then Run.
-- Needs signup-and-alert-confirm-2026-12-06.sql and guest-likes-2026-12-08.sql to be in place first.
--
-- Problem: the site-wide limits counted sign-ups / likes, so one person with ~5 internet connections could fill them
-- and real visitors saw "Alerts are busy" (or could not like) until the limit cleared.
--
-- 1) One "connection" everywhere: an IPv6 /64 block counts as one address (a home owns the whole block, so changing
--    the last part of the address no longer gets around the per-connection limits). If the address header is missing,
--    those requests share ONE bucket with the normal per-connection limits (before, the checks were skipped).
-- 2) Alert sign-ups:
--    - each new sign-up remembers its connection (hashed, never the address itself);
--    - when the confirm job (confirm-alerts.yml) finds a made-up sign-up, that connection gets a strike;
--      it is blocked for the rest of the day only when its made-up sign-ups clearly outnumber its real ones
--      (3+ strikes AND more strikes than twice its sign-ups made AND confirmed in the last day; old subscribers
--      don't count, because every delivered alert refreshes ok_at), so a shared mobile-network address with real
--      users keeps working; 10 strikes in a day blocks it whatever; the "no address" bucket never gets strikes;
--    - the site-wide "busy" check now counts different connections (100 in an hour) instead of sign-ups, plus a high
--      ceiling of 2000 waiting. Blocking everyone now takes ~100 connections instead of ~5.
--    - per connection stays 20 an hour / 50 a day (many Belize phones share one mobile-network address).
-- 3) Guest likes: same connection rule; the site-wide cap is now a high ceiling (20000 an hour) so a few dozen
--    connections can't switch guest likes off for everyone. Per connection stays 5 likes per draw, 40 taps an hour.
begin;

-- ---------- 1) one connection key ----------
create or replace function public.req_ipkey()
returns text language plpgsql stable set search_path = '' as $$
declare ip text; net text;
begin
  ip := nullif(trim(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip', '')), '');
  if ip is null then
    net := 'noip';
  else
    begin
      net := case when family(ip::inet) = 6 then network(set_masklen(ip::inet, 64))::text else host(ip::inet) end;
    exception when others then
      net := ip;
    end;
  end if;
  return encode(extensions.digest(convert_to(net, 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex');
end $$;
revoke all on function public.req_ipkey() from public, anon, authenticated;

-- ---------- 2) alert sign-ups ----------
alter table public.push_alerts add column if not exists ipkey text;
create index if not exists push_alerts_waiting on public.push_alerts (created_at) where ok_at is null;

create table if not exists public.push_strikes (
  ipkey text not null,
  at    timestamptz not null default now()
);
create index if not exists push_strikes_ip_at on public.push_strikes (ipkey, at);
alter table public.push_strikes enable row level security;
revoke all on public.push_strikes from anon, authenticated;

create or replace function public.push_save(p_endpoint text, p_p256dh text, p_auth text, p_games text[],
                                            p_mine jsonb default '{}'::jsonb, p_lang text default 'en')
returns void language plpgsql security definer set search_path = '' as $$
declare
  m jsonb := coalesce(p_mine, '{}'::jsonb);
  l text := case when p_lang = 'es' then 'es' else 'en' end;
  k text;
  v jsonb;
  ipk text;
begin
  if not public.push_keys_ok(p_p256dh, p_auth) then raise exception 'bad keys'; end if;
  if jsonb_typeof(m) <> 'object' then raise exception 'bad lucky numbers'; end if;
  for k, v in select * from jsonb_each(m) loop
    if not (k = any(array['boledo','lottery','fantasy5','pick3']))
       or jsonb_typeof(v) <> 'array'
       or jsonb_array_length(v) > 12
       or exists (select 1 from jsonb_array_elements(v) e
                  where jsonb_typeof(e) <> 'string' or not (e #>> '{}') ~ '^([0-9]{1,4}|[0-2]:[0-9])$') then
      raise exception 'bad lucky numbers';
    end if;
  end loop;
  if not exists (select 1 from public.push_alerts where endpoint = p_endpoint) then
    -- unconfirmed sign-ups older than 2 days were never reachable: forget them
    delete from public.push_alerts where ok_at is null and created_at < now() - interval '2 days';
    ipk := public.req_ipkey();
    -- this connection first: made-up sign-ups found by the confirm job (strikes), then 20 an hour / 50 a day
    delete from public.push_strikes where at < now() - interval '1 day';
    delete from public.push_rate where at < now() - interval '1 day';
    if (select count(*) from public.push_strikes where ipkey = ipk) >= 10
       or ((select count(*) from public.push_strikes where ipkey = ipk) >= 3
           and (select count(*) from public.push_strikes where ipkey = ipk)
               > 2 * (select count(*) from public.push_alerts
                       where ipkey = ipk and ok_at is not null and created_at > now() - interval '1 day'))
       or (select count(*) from public.push_rate where ipkey = ipk and at > now() - interval '1 hour') >= 20
       or (select count(*) from public.push_rate where ipkey = ipk) >= 50 then
      raise exception 'Alerts are busy, please try again later';
    end if;
    -- site-wide: many different connections waiting (not many sign-ups from a few), a high ceiling, 5000 in total
    if (select count(distinct a.ipkey) from public.push_alerts a
         where a.ok_at is null and a.created_at > now() - interval '1 hour') >= 100
       or (select count(*) from public.push_alerts where ok_at is null) >= 2000
       or (select count(*) from public.push_alerts) >= 5000 then
      raise exception 'Alerts are busy, please try again later';
    end if;
    insert into public.push_rate (ipkey) values (ipk);
  end if;
  insert into public.push_alerts (endpoint, p256dh, auth, games, mine, lang, ipkey)
  values (p_endpoint, p_p256dh, p_auth, p_games, m, l, ipk)
  on conflict (endpoint) do update
    set p256dh = excluded.p256dh, auth = excluded.auth, games = excluded.games, mine = excluded.mine,
        lang = excluded.lang, mode = 'each', unopened = 0, updated_at = now();
end $$;
revoke all on function public.push_save(text, text, text, text[], jsonb, text) from public;
grant execute on function public.push_save(text, text, text, text[], jsonb, text) to anon, authenticated;

-- the confirm job's results: reached = confirmed; refused = never real: deleted, and its connection gets a strike
create or replace function public.push_confirmed(p_token text, p_ok text[], p_refused text[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  update public.push_alerts set ok_at = now(), fails = 0 where endpoint = any(coalesce(p_ok, '{}'));
  insert into public.push_strikes (ipkey)
    select a.ipkey from public.push_alerts a
     where a.ok_at is null and a.ipkey is not null and a.endpoint = any(coalesce(p_refused, '{}'))
       and a.ipkey <> encode(extensions.digest(convert_to('noip', 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex');
  delete from public.push_alerts where ok_at is null and endpoint = any(coalesce(p_refused, '{}'));
end $$;
revoke all on function public.push_confirmed(text, text[], text[]) from public;
grant execute on function public.push_confirmed(text, text[], text[]) to anon, authenticated;

-- ---------- 3) guest likes ----------
create or replace function public.talk_guest_like(p_draw text, p_device uuid)
returns table (liked boolean, likes int)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare g text; ipk text; now_liked boolean;
begin
  -- signed-in members like with their account (talk_like checks suspension); this door is for visitors only
  if auth.uid() is not null then raise exception 'Please like with your account'; end if;
  if p_device is null then raise exception 'Please try again'; end if;
  if not public.talk_draw_open(p_draw) then raise exception 'This draw is closed for likes'; end if;
  g := public.talk_gkey(p_device);
  ipk := public.req_ipkey();
  delete from public.guest_like_rate where at < now() - interval '1 day';
  if (select count(*) from public.guest_like_rate r where r.ipkey = ipk and r.at > now() - interval '1 hour') >= 40 then
    raise exception 'Too many likes for now, please try again later';
  end if;
  insert into public.guest_like_rate (ipkey) values (ipk);
  if exists (select 1 from public.draw_guest_likes x where x.draw_id = p_draw and x.gkey = g) then
    delete from public.draw_guest_likes x where x.draw_id = p_draw and x.gkey = g; now_liked := false;
  else
    if (select count(*) from public.draw_guest_likes x where x.draw_id = p_draw and x.ipkey = ipk) >= 5 then
      raise exception 'Too many likes from this connection';
    end if;
    -- high ceiling only: per-connection limits above do the real work
    if (select count(*) from public.draw_guest_likes x where x.created_at > now() - interval '1 hour') >= 20000 then
      raise exception 'Too many likes for now, please try again later';
    end if;
    insert into public.draw_guest_likes (draw_id, gkey, ipkey) values (p_draw, g, ipk); now_liked := true;
  end if;
  return query select now_liked, public.talk_like_total(p_draw);
end $$;
revoke all on function public.talk_guest_like(text, uuid) from public;
grant execute on function public.talk_guest_like(text, uuid) to anon, authenticated;

commit;
