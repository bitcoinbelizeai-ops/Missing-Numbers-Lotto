-- Security fixes from the Claude Security scan, 6 Dec 2026. Safe to run more than once.
-- To apply: paste this whole file into Supabase -> SQL Editor -> New query, then Run.
-- Run it BEFORE merging the matching site update (the new alert sender also works without it, the old way).
--
-- 1) Alert sign-ups (scan F1 + F4)
--    a. The per-address limit now counts a whole IPv6 block (/64) as one address, so switching addresses inside
--       your own block no longer gets around it. IPv4 addresses are counted one by one, as before.
--       Limits per address: 20 new sign-ups an hour (as before) and now also 50 a day.
--    b. The hourly limit (200 new) and a new limit of 2000 waiting sign-ups only count sign-ups that have never
--       received an alert, so junk can't use up room meant for real phones. The overall limit of 5000 stays.
--    c. The alert sender reports sign-ups the push services refuse (made-up keys get refused). After 3 refusals in a
--       row a sign-up that never received an alert is deleted (10 in a row for one that did). So junk rows clean
--       themselves up instead of staying forever.
--    d. Phones that have received an alert before are sent to first, so junk rows can't push real members past the
--       sender's 80-second time limit.
-- 2) Comment reports (scan F2)
--    a. Only reports from established members count towards hiding a comment: account at least 7 days old and at
--       least one comment of their own. Every report is still recorded and shows in Admin.
--    b. When the owner shows a comment again, its reports are kept (marked as reviewed), so the same accounts
--       can't hide it again. It takes 3 NEW established members to hide it a second time.
begin;

-- ---------- 1) alert sign-ups ----------
alter table public.push_alerts add column if not exists fails int not null default 0;
alter table public.push_alerts add column if not exists ok_at timestamptz;     -- last time an alert reached this phone
update public.push_alerts set ok_at = coalesce(last_sent_at, last_opened_at)
 where ok_at is null and coalesce(last_sent_at, last_opened_at) is not null;

create or replace function public.push_save(p_endpoint text, p_p256dh text, p_auth text, p_games text[],
                                            p_mine jsonb default '{}'::jsonb, p_lang text default 'en')
returns void language plpgsql security definer set search_path = '' as $$
declare
  m jsonb := coalesce(p_mine, '{}'::jsonb);
  l text := case when p_lang = 'es' then 'es' else 'en' end;
  k text;
  v jsonb;
  ip text;
  net text;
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
    -- site-wide limits: 200 new an hour and 2000 waiting in total count only sign-ups that have never received an
    -- alert (junk ones are removed after 3 refusals); 5000 in total still counts every sign-up, as before
    if (select count(*) from public.push_alerts where ok_at is null and created_at > now() - interval '1 hour') >= 200
       or (select count(*) from public.push_alerts where ok_at is null) >= 2000
       or (select count(*) from public.push_alerts) >= 5000 then
      raise exception 'Alerts are busy, please try again later';
    end if;
    ip := nullif(trim(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip', '')), '');
    if ip is not null then
      -- one IPv6 /64 block counts as one address (a home or server owns the whole block)
      begin
        net := case when family(ip::inet) = 6 then network(set_masklen(ip::inet, 64))::text else host(ip::inet) end;
      exception when others then
        net := ip;
      end;
      ipk := encode(extensions.digest(convert_to(net, 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex');
      delete from public.push_rate where at < now() - interval '1 day';
      if (select count(*) from public.push_rate where ipkey = ipk and at > now() - interval '1 hour') >= 20
         or (select count(*) from public.push_rate where ipkey = ipk) >= 50 then
        raise exception 'Alerts are busy, please try again later';
      end if;
      insert into public.push_rate (ipkey) values (ipk);
    end if;
  end if;
  insert into public.push_alerts (endpoint, p256dh, auth, games, mine, lang)
  values (p_endpoint, p_p256dh, p_auth, p_games, m, l)
  on conflict (endpoint) do update
    set p256dh = excluded.p256dh, auth = excluded.auth, games = excluded.games, mine = excluded.mine,
        lang = excluded.lang, mode = 'each', unopened = 0, updated_at = now();
end $$;
revoke all on function public.push_save(text, text, text, text[], jsonb, text) from public;
grant execute on function public.push_save(text, text, text, text[], jsonb, text) to anon, authenticated;

-- phones that have received an alert before come first (oldest sign-ups first within each group), so a burst of new
-- sign-ups, real or fake, can never push established members past the sender's time limit
create or replace function public.push_due(p_token text, p_ids text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  return jsonb_build_object(
    'subs', coalesce((select jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth,
                        'games', games, 'mine', mine, 'mode', mode, 'unopened', unopened, 'lang', lang)
                        order by (ok_at is null), created_at)
                      from public.push_alerts), '[]'::jsonb),
    'done', coalesce((select jsonb_agg(id) from public.push_sent where id = any(p_ids)), '[]'::jsonb));
end $$;

-- record a send. New (optional, so the old sender keeps working): p_failed = sign-ups the push service refused,
-- p_ok = phones that got the weekly roundup.
drop function if exists public.push_done(text, text[], text[], text[], text[]);
create or replace function public.push_done(p_token text, p_ids text[], p_sent text[], p_gone text[], p_paused text[],
                                            p_failed text[] default null, p_ok text[] default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  insert into public.push_sent (id, count)
    select i, coalesce(cardinality(p_sent), 0) from unnest(coalesce(p_ids, '{}')) i
    on conflict (id) do nothing;
  update public.push_alerts set unopened = unopened + 1, last_sent_at = now(), ok_at = now(), fails = 0
    where endpoint = any(coalesce(p_sent, '{}'));
  update public.push_alerts set mode = 'weekly', ok_at = now(), fails = 0
    where endpoint = any(coalesce(p_paused, '{}'));
  update public.push_alerts set ok_at = now(), fails = 0
    where endpoint = any(coalesce(p_ok, '{}'));
  update public.push_alerts set fails = fails + 1
    where endpoint = any(coalesce(p_failed, '{}'));
  delete from public.push_alerts where fails >= case when ok_at is null then 3 else 10 end;
  delete from public.push_alerts where endpoint = any(coalesce(p_gone, '{}'));
end $$;
revoke all on function public.push_done(text, text[], text[], text[], text[], text[], text[]) from public;
grant execute on function public.push_done(text, text[], text[], text[], text[], text[], text[]) to anon, authenticated;

-- ---------- 2) comment reports ----------
alter table public.comments add column if not exists reviewed_at timestamptz;   -- owner showed it again at this time

create or replace function public.talk_report(p_id bigint)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); n int; trusted int; rv timestamptz;
begin
  if (select count(*) from public.comment_reports r where r.user_id = u and r.created_at > now() - interval '1 day') >= 20 then
    raise exception 'Too many reports today';
  end if;
  if exists (select 1 from public.comments c where c.id = p_id and c.user_id = u) then raise exception 'You can delete your own comment instead'; end if;
  if exists (select 1 from public.profiles p where p.id = u and p.created_at > now() - interval '1 day') then
    raise exception 'New accounts can report comments after their first day';
  end if;
  insert into public.comment_reports (comment_id, user_id)
    select p_id, u where exists (select 1 from public.comments c where c.id = p_id)
    on conflict do nothing;
  select c.reviewed_at into rv from public.comments c where c.id = p_id;
  -- reports since the owner last reviewed it (all of them show in Admin)
  select count(*) into n from public.comment_reports r
   where r.comment_id = p_id and r.created_at > coalesce(rv, '-infinity'::timestamptz);
  -- only established members can hide a comment: account 7+ days old and at least one comment of their own
  select count(*) into trusted from public.comment_reports r join public.profiles p on p.id = r.user_id
   where r.comment_id = p_id and r.created_at > coalesce(rv, '-infinity'::timestamptz)
     and p.created_at <= now() - interval '7 days'
     and exists (select 1 from public.comments c2 where c2.user_id = r.user_id and c2.id <> p_id);
  update public.comments set report_count = n,
         hidden = case when trusted >= 3 and not hidden then true else hidden end,
         hidden_by = case when trusted >= 3 and not hidden then 'reports' else hidden_by end
   where id = p_id;
end $$;

create or replace function public.admin_comment_hide(p_id bigint, p_hide boolean)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare n text;
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  -- showing it again keeps the reports (so the same members can't report it again) and marks it reviewed
  update public.comments set hidden = p_hide, hidden_by = case when p_hide then 'admin' else null end,
         report_count = case when p_hide then report_count else 0 end,
         reviewed_at = case when p_hide then reviewed_at else now() end
   where id = p_id;
  select left(body, 60) into n from public.comments where id = p_id;
  perform public.admin_write_log(case when p_hide then 'comment hidden' else 'comment shown' end, '#' || p_id || ' ' || coalesce(n, ''));
end $$;

revoke all on function public.talk_report(bigint), public.admin_comment_hide(bigint, boolean) from public, anon, authenticated;
grant execute on function public.talk_report(bigint), public.admin_comment_hide(bigint, boolean) to authenticated;

commit;
