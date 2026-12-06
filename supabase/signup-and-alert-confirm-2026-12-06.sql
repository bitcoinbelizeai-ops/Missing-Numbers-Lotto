-- Follow-ups from the 6 Dec 2026 security scan. Safe to run more than once.
-- To apply: paste this whole file into Supabase -> SQL Editor -> New query, then Run.
--
-- 1) Sign-up check on the server (scan F2). Supabase runs public.hook_before_user_created before it creates any
--    new account (switch it on in Authentication -> Auth Hooks -> "Before User Created" -> Postgres -> this function).
--    Throwaway email services are refused (the site's form already checked a few in the browser; anyone could skip that).
--    (Refusing copies of an existing email at sign-up was dropped after review: it would tell strangers who has an account,
--    and an unconfirmed copy could block the real owner. Copies are handled in 1b instead.)
-- 1b) Comment reports: copies of one inbox (name+1@gmail.com, n.ame@gmail.com ...) count as ONE member towards the
--    3 reports that hide a comment, so one person with several plus-addresses can't hide comments alone.
-- 2) Alert sign-ups are confirmed within minutes (scan F1). A GitHub job (confirm-alerts.yml, every 10 minutes) sends each
--    new sign-up one "alerts are on" notification. If the push service accepts it, the sign-up is confirmed. If it refuses
--    (made-up sign-ups always are), the sign-up is deleted at once. So junk can't pile up, and the site-wide limits on
--    unconfirmed sign-ups can be much smaller (100 an hour, 300 waiting).
begin;

-- ---------- 1) sign-up check ----------
create or replace function public.email_norm(p_email text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_email is null or position('@' in p_email) = 0 then lower(p_email)
    else (
      with parts as (
        select split_part(lower(btrim(p_email)), '@', 1) as loc,
               split_part(lower(btrim(p_email)), '@', 2) as dom
      ), base as (
        select split_part(loc, '+', 1) as loc,
               case when dom = 'googlemail.com' then 'gmail.com' else dom end as dom
        from parts
      )
      select case when dom = 'gmail.com' then replace(loc, '.', '') else loc end || '@' || dom from base
    )
  end
$$;

create or replace function public.hook_before_user_created(event jsonb)
returns jsonb language plpgsql set search_path = '' as $$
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
  return '{}'::jsonb;
end $$;

grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;
revoke execute on function public.hook_before_user_created(jsonb) from public, anon, authenticated;
revoke execute on function public.email_norm(text) from public, anon, authenticated;
grant usage on schema public to supabase_auth_admin;

-- 1b) reports: count established members by inbox, not by account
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
  -- only established members can hide a comment (account 7+ days old, at least one comment of their own),
  -- and copies of one inbox (plus-addresses, Gmail dots) count once
  select count(distinct coalesce(public.email_norm(au.email), r.user_id::text)) into trusted
    from public.comment_reports r
    join public.profiles p on p.id = r.user_id
    left join auth.users au on au.id = r.user_id
   where r.comment_id = p_id and r.created_at > coalesce(rv, '-infinity'::timestamptz)
     and p.created_at <= now() - interval '7 days'
     and exists (select 1 from public.comments c2 where c2.user_id = r.user_id and c2.id <> p_id);
  update public.comments set report_count = n,
         hidden = case when trusted >= 3 and not hidden then true else hidden end,
         hidden_by = case when trusted >= 3 and not hidden then 'reports' else hidden_by end
   where id = p_id;
end $$;
revoke all on function public.talk_report(bigint) from public, anon, authenticated;
grant execute on function public.talk_report(bigint) to authenticated;

-- ---------- 2) alert sign-ups: confirm within minutes ----------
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
    -- unconfirmed sign-ups older than 2 days were never reachable: forget them
    delete from public.push_alerts where ok_at is null and created_at < now() - interval '2 days';
    -- real phones are confirmed within minutes, so only a few are ever waiting; 5000 in total counts every sign-up
    if (select count(*) from public.push_alerts where ok_at is null and created_at > now() - interval '1 hour') >= 100
       or (select count(*) from public.push_alerts where ok_at is null) >= 300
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

-- for the confirm job: sign-ups that have never been reached yet (oldest first, at most 300)
create or replace function public.push_pending(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  delete from public.push_alerts where ok_at is null and created_at < now() - interval '2 days';
  return coalesce((select jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth, 'lang', lang)
                                    order by created_at)
                   from (select * from public.push_alerts where ok_at is null order by created_at limit 300) s), '[]'::jsonb);
end $$;

-- the confirm job's results: reached = confirmed; refused = never real, deleted (only if it was never confirmed)
create or replace function public.push_confirmed(p_token text, p_ok text[], p_refused text[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  update public.push_alerts set ok_at = now(), fails = 0 where endpoint = any(coalesce(p_ok, '{}'));
  delete from public.push_alerts where ok_at is null and endpoint = any(coalesce(p_refused, '{}'));
end $$;

revoke all on function public.push_pending(text), public.push_confirmed(text, text[], text[]) from public;
grant execute on function public.push_pending(text), public.push_confirmed(text, text[], text[]) to anon, authenticated;

commit;
