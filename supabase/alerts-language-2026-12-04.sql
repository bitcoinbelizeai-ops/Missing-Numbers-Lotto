-- Draw alerts in the visitor's language (4 Dec 2026).
-- Backward compatible: phones already signed up stay 'en'; the English site keeps calling
-- push_save with 5 arguments (p_lang falls back to 'en'). Only /es/ pages send p_lang = 'es'.
-- Run BEFORE the site update that sends p_lang.
begin;

alter table public.push_alerts add column if not exists lang text not null default 'en';
alter table public.push_alerts drop constraint if exists push_alerts_lang_check;
alter table public.push_alerts add constraint push_alerts_lang_check check (lang in ('en', 'es'));

-- one push_save only (two versions would confuse the website's call)
drop function if exists public.push_save(text, text, text, text[], jsonb);

create or replace function public.push_save(p_endpoint text, p_p256dh text, p_auth text, p_games text[],
                                            p_mine jsonb default '{}'::jsonb, p_lang text default 'en')
returns void language plpgsql security definer set search_path = '' as $$
declare
  m jsonb := coalesce(p_mine, '{}'::jsonb);
  l text := case when p_lang = 'es' then 'es' else 'en' end;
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
  insert into public.push_alerts (endpoint, p256dh, auth, games, mine, lang)
  values (p_endpoint, p_p256dh, p_auth, p_games, m, l)
  on conflict (endpoint) do update
    set p256dh = excluded.p256dh, auth = excluded.auth, games = excluded.games, mine = excluded.mine,
        lang = excluded.lang, mode = 'each', unopened = 0, updated_at = now();
end $$;
revoke all on function public.push_save(text, text, text, text[], jsonb, text) from public;
grant execute on function public.push_save(text, text, text, text[], jsonb, text) to anon, authenticated;

create or replace function public.push_due(p_token text, p_ids text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_token_ok(p_token) then raise exception 'not allowed'; end if;
  return jsonb_build_object(
    'subs', coalesce((select jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth,
                        'games', games, 'mine', mine, 'mode', mode, 'unopened', unopened, 'lang', lang) order by created_at)
                      from public.push_alerts), '[]'::jsonb),
    'done', coalesce((select jsonb_agg(id) from public.push_sent where id = any(p_ids)), '[]'::jsonb));
end $$;

commit;
