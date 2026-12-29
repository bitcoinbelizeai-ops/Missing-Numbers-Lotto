-- Fixes from the sign-in audit of 29 Dec 2026. Safe to run more than once.
-- To apply: paste this whole file into Supabase -> SQL Editor -> New query, then Run.
-- If talk.sql or one of the older alert files is ever run again, run this file again afterwards.
begin;

-- ---------- 1) no passwords ----------
-- The site signs people in with emailed codes only, but Supabase also takes passwords and has no switch for that.
-- Somebody holding a member's open session could set one and come back later. So a password is never kept.
create or replace function public.no_password() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.encrypted_password := '';
  return new;
end $$;
revoke all on function public.no_password() from public, anon, authenticated;
drop trigger if exists no_password on auth.users;
create trigger no_password before insert or update of encrypted_password on auth.users
  for each row execute function public.no_password();
update auth.users set encrypted_password = '' where coalesce(encrypted_password, '') <> '';

-- ---------- 2) a suspended person can't come back with the same inbox ----------
-- Kept as a scrambled code of the inbox, also after the account is deleted. Undoing the suspension removes it.
-- For an account that is already gone: delete from public.suspended_inboxes where ekey = public.inbox_key('their@email');
create table if not exists public.suspended_inboxes (
  ekey text primary key,
  at   timestamptz not null default now()
);
alter table public.suspended_inboxes enable row level security;
revoke all on public.suspended_inboxes from anon, authenticated;

create or replace function public.inbox_key(p_email text)
returns text language sql stable security definer set search_path = '' as $$
  select encode(extensions.digest(convert_to('inbox:' || public.email_norm(p_email), 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex')
$$;
revoke all on function public.inbox_key(text) from public, anon, authenticated;

create or replace function public.remember_suspension() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(new.email, '') = '' then return null; end if;
  if new.banned_until > now() then
    insert into public.suspended_inboxes (ekey) values (public.inbox_key(new.email)) on conflict do nothing;
  elsif old.banned_until > now() then
    delete from public.suspended_inboxes where ekey = public.inbox_key(new.email);
  end if;
  return null;
end $$;
revoke all on function public.remember_suspension() from public, anon, authenticated;
drop trigger if exists remember_suspension on auth.users;
create trigger remember_suspension after update of banned_until on auth.users
  for each row when (new.banned_until is distinct from old.banned_until) execute function public.remember_suspension();
insert into public.suspended_inboxes (ekey)
  select public.inbox_key(email) from auth.users where banned_until > now() and coalesce(email, '') <> '' on conflict do nothing;

create or replace function public.hook_before_user_created(event jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  em text := lower(btrim(coalesce(event->'user'->>'email', '')));
  dom text := split_part(em, '@', 2);
begin
  if em = '' then return '{}'::jsonb; end if;
  -- throwaway inbox services (the domain itself or any part under it)
  if dom ~ '(^|\.)(mailinator\.com|10minutemail\.(com|net)|guerrillamail\.(com|net|org|biz|de|info)|guerrillamailblock\.com|sharklasers\.com|grr\.la|pokemail\.net|spam4\.me|yopmail\.(com|fr|net)|tempmail\.(com|net|plus)|temp-mail\.(org|io)|tempmailo\.com|tempr\.email|tmpmail\.(org|net)|trashmail\.(com|de|net|me)|getnada\.com|nada\.email|dispostable\.com|maildrop\.cc|mailnesia\.com|mintemail\.com|mohmal\.com|emailondeck\.com|fakeinbox\.com|throwawaymail\.com|discard\.email|mailcatch\.com|moakt\.com|burnermail\.io|minuteinbox\.com|mail\.tm|mailpoof\.com|tempinbox\.com|spamgourmet\.com|mytemp\.email|inboxkitten\.com|emailfake\.com|fakemail\.net|luxusmail\.org|harakirimail\.com)$' then
    return jsonb_build_object('error', jsonb_build_object('http_code', 400,
      'message', 'Please use a permanent email address.'));
  end if;
  -- the same inbox as a suspended account (name+2@gmail.com counts as name@gmail.com)
  if exists (select 1 from public.suspended_inboxes s where s.ekey = public.inbox_key(em)) then
    return jsonb_build_object('error', jsonb_build_object('http_code', 400,
      'message', 'Please contact us to open an account with this email.'));
  end if;
  return '{}'::jsonb;
end $$;
grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;
revoke execute on function public.hook_before_user_created(jsonb) from public, anon, authenticated;

-- ---------- 3) comment limits that deleting can't reset ----------
create table if not exists public.talk_rate (
  user_id uuid not null references auth.users(id) on delete cascade,
  at      timestamptz not null default now()
);
create index if not exists talk_rate_user_at on public.talk_rate (user_id, at);
alter table public.talk_rate enable row level security;
revoke all on public.talk_rate from anon, authenticated;

create or replace function public.talk_post(p_draw text, p_body text)
returns bigint
language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); b text; new_id bigint;
begin
  if not public.talk_draw_open(p_draw) then raise exception 'Comments are closed for this draw'; end if;
  b := btrim(regexp_replace(coalesce(p_body, ''), '[\x01-\x08\x0B-\x1F\x7F\u200B-\u200F\u202A-\u202E\u2066-\u2069]', '', 'g'));
  b := regexp_replace(b, '\n{3,}', E'\n\n', 'g');
  if char_length(b) < 1 then raise exception 'Write something first'; end if;
  if char_length(b) > 280 then raise exception 'Please keep it to 280 characters'; end if;
  -- domain endings are matched in lower case only, so "won it.Me too" is fine but "scam.bz" is not
  if b ~* '(https?:|www\.|\m(wa|t)\.me\M|\mbit\.ly\M)' or b ~ '\m[a-z0-9-]+\.(com|net|org|bz|io|co|me|ly|info|xyz|link)\M' then
    raise exception 'Links aren''t allowed in comments';
  end if;
  if b ~* '[a-z0-9._%+-]+@[a-z0-9-]+\.' then raise exception 'Email addresses aren''t allowed in comments'; end if;
  if b ~ '\d{7,}' or b ~ '\m\d{3}[ .-]?\d{4}\M' or b ~ '\+\s?501' then
    raise exception 'Phone numbers aren''t allowed in comments';
  end if;
  -- obscenities only (owner, 28 Nov 2026)
  if b ~* '(fuck|fuk|fck|motherf|shit|bitch|cunt|nigg|pussy|whore|slut|asshole|bastard)' then
    raise exception 'Obscenities aren''t allowed in comments';
  end if;
  -- counted in talk_rate, not in comments: deleting a comment doesn't give the turn back. One post at a time per member.
  perform pg_advisory_xact_lock(hashtextextended('talk_post:' || u::text, 0));
  delete from public.talk_rate r where r.at < now() - interval '1 day';
  if exists (select 1 from public.talk_rate r where r.user_id = u and r.at > now() - interval '30 seconds') then
    raise exception 'Please wait a few seconds before posting again';
  end if;
  if (select count(*) from public.talk_rate r where r.user_id = u) >= 30 then
    raise exception 'You''ve reached today''s limit of 30 comments';
  end if;
  if exists (select 1 from public.comments c where c.user_id = u and c.draw_id = p_draw and lower(c.body) = lower(b) and c.created_at > now() - interval '1 day') then
    raise exception 'You already posted that';
  end if;
  insert into public.talk_rate (user_id) values (u);
  insert into public.comments (draw_id, user_id, body) values (p_draw, u, b) returning id into new_id;
  return new_id;
end $$;
revoke all on function public.talk_post(text, text) from public, anon, authenticated;
grant execute on function public.talk_post(text, text) to authenticated;

-- ---------- 4) a phone that changed its push address is checked again ----------
-- It gets "alerts are on" once more from the confirm job. A made-up address is refused there, removed, and counts as a strike.
-- Moving counts against the same limits as signing up, so one sign-up can't be moved around without end.
-- The limits, in one place for both (the numbers from limits-2026-12-12.sql). Returns this connection's scrambled code.
create or replace function public.push_gate()
returns text language plpgsql security definer set search_path = '' as $$
declare ipk text;
begin
  -- unconfirmed sign-ups older than 2 days were never reachable: forget them
  delete from public.push_alerts where ok_at is null and created_at < now() - interval '2 days';
  ipk := public.req_ipkey();
  -- one at a time per connection, so requests sent at the same moment are all counted
  perform pg_advisory_xact_lock(hashtextextended('push_gate:' || ipk, 0));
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
  return ipk;
end $$;
revoke all on function public.push_gate() from public, anon, authenticated;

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
    ipk := public.push_gate();
  end if;
  insert into public.push_alerts (endpoint, p256dh, auth, games, mine, lang, ipkey)
  values (p_endpoint, p_p256dh, p_auth, p_games, m, l, ipk)
  on conflict (endpoint) do update
    set p256dh = excluded.p256dh, auth = excluded.auth, games = excluded.games, mine = excluded.mine,
        lang = excluded.lang, mode = 'each', unopened = 0, updated_at = now();
end $$;
revoke all on function public.push_save(text, text, text, text[], jsonb, text) from public;
grant execute on function public.push_save(text, text, text, text[], jsonb, text) to anon, authenticated;

create or replace function public.push_move(p_old text, p_endpoint text, p_p256dh text, p_auth text)
returns void language plpgsql security definer set search_path = '' as $$
declare ipk text;
begin
  if not public.push_keys_ok(p_p256dh, p_auth) then raise exception 'bad keys'; end if;
  if p_old = p_endpoint or not exists (select 1 from public.push_alerts where endpoint = p_old) then return; end if;
  ipk := public.push_gate();
  -- still waiting for its first check: keeps its own date and connection, so waiting time and strikes can't be reset
  update public.push_alerts set endpoint = p_endpoint, p256dh = p_p256dh, auth = p_auth, updated_at = now(), fails = 0,
         created_at = case when ok_at is null then created_at else now() end,
         ipkey = case when ok_at is null then ipkey else ipk end,
         ok_at = null
  where endpoint = p_old;
end $$;
revoke all on function public.push_move(text, text, text, text) from public;
grant execute on function public.push_move(text, text, text, text) to anon, authenticated;

-- ---------- 5) scrambled internet addresses are cleared on time ----------
-- Alerts and flood guards: after 1 day. Guest likes: after 61 days, when the draw is closed for likes.
-- Runs with the confirm job (every 10 minutes), so it doesn't wait for the next visitor.
create or replace function public.clear_ip_codes() returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.push_alerts set ipkey = null where ipkey is not null and created_at < now() - interval '1 day';
  delete from public.push_rate where at < now() - interval '1 day';
  delete from public.push_strikes where at < now() - interval '1 day';
  delete from public.guest_like_rate where at < now() - interval '1 day';
  update public.draw_guest_likes set ipkey = null where ipkey is not null and created_at < now() - interval '61 days';
end $$;
revoke all on function public.clear_ip_codes() from public, anon, authenticated;

create or replace function public.push_pending(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  perform public.clear_ip_codes();
  delete from public.push_alerts where ok_at is null and created_at < now() - interval '2 days';
  return coalesce((select jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth, 'lang', lang)
                                    order by created_at)
                   from (select * from public.push_alerts where ok_at is null order by created_at limit 300) s), '[]'::jsonb);
end $$;
revoke all on function public.push_pending(text) from public;
grant execute on function public.push_pending(text) to anon, authenticated;
select public.clear_ip_codes();

-- ---------- 6) rights nobody uses ----------
-- "Empty the whole table" isn't covered by the row rules. The site can't reach it, but members don't need it.
revoke truncate, references, trigger on public.profiles, public.lucky_numbers, public.admins, public.admin_log from anon, authenticated;

commit;
