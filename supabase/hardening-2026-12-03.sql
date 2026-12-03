-- Security hardening, 3 Dec 2026 (site-wide security review). Safe to run more than once.
-- To apply: paste this whole file into Supabase -> SQL Editor -> New query, then Run. (Grants on existing functions are kept.)

-- 1) Draw alerts: limit how many NEW phones can sign up, so a script can't flood the list
--    (a flood would slow the alert sender down until its 2-minute limit cut every run short).
--    Updating an existing sign-up (same endpoint) is never limited.
create or replace function public.push_save(p_endpoint text, p_p256dh text, p_auth text, p_games text[], p_mine jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  m jsonb := coalesce(p_mine, '{}'::jsonb);
  k text;
  v jsonb;
begin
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
    if (select count(*) from public.push_alerts where created_at > now() - interval '1 hour') >= 200
       or (select count(*) from public.push_alerts) >= 5000 then
      raise exception 'Alerts are busy, please try again later';
    end if;
  end if;
  insert into public.push_alerts (endpoint, p256dh, auth, games, mine)
  values (p_endpoint, p_p256dh, p_auth, p_games, m)
  on conflict (endpoint) do update
    set p256dh = excluded.p256dh, auth = excluded.auth, games = excluded.games, mine = excluded.mine,
        mode = 'each', unopened = 0, updated_at = now();
end $$;
revoke all on function public.push_save(text, text, text, text[], jsonb) from public;
grant execute on function public.push_save(text, text, text, text[], jsonb) to anon, authenticated;

-- 1b) The alert sender gets the list OLDEST sign-ups first, so if it ever runs out of time
--     (80 s budget in send_alerts.py), established members are served before any newly flooded rows.
create or replace function public.push_due(p_token text, p_ids text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  return jsonb_build_object(
    'subs', coalesce((select jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth,
                        'games', games, 'mine', mine, 'mode', mode, 'unopened', unopened) order by created_at)
                      from public.push_alerts), '[]'::jsonb),
    'done', coalesce((select jsonb_agg(id) from public.push_sent where id = any(p_ids)), '[]'::jsonb));
end $$;

-- 2) Member profiles (changes to an existing profile are already guarded by the protect_profile update trigger,
--    which keeps created_at and consent_at; this adds the same guard for a NEW profile).
--    The server sets the sign-up, consent and last-seen times on a new profile,
--    so nobody can backdate an account (new accounts wait a day before they can report comments).
create or replace function public.profile_defaults() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.created_at := now(); new.consent_at := now(); new.last_seen := now();
  return new;
end $$;
revoke all on function public.profile_defaults() from public, anon, authenticated;
drop trigger if exists profile_defaults on public.profiles;
create trigger profile_defaults before insert on public.profiles
  for each row execute function public.profile_defaults();

-- 3) Nicknames: the same blocked words as the sign-up form (app.js NICK_BAD), checked by the database too,
--    plus no phone numbers. NOT VALID = existing rows are left alone; every new or changed nickname is checked.
alter table public.profiles drop constraint if exists nickname_clean;
alter table public.profiles add constraint nickname_clean
  check (nickname !~* '(fuck|shit|bitch|cunt|nigg|pussy|dick|whore|slut|admin|support|official|bgl)'
         and nickname !~ '[0-9]{7,}') not valid;
