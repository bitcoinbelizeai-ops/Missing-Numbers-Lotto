-- Alert sign-up flood guard (4 Dec 2026, from the site scan).
-- 1. push_save / push_move only accept real-looking browser keys (p256dh = 65-byte key starting 0x04, auth = 16 bytes,
--    both base64url). All 5 phones signed up on 4 Dec already match.
-- 2. At most 20 NEW sign-ups per internet address per hour. The address comes from Cloudflare's cf-connecting-ip header
--    (tested 4 Dec: a faked one is refused by Cloudflare, error 1000; x-forwarded-for can be faked, so it is not used).
--    Only a scrambled code of the address is kept (sha256 with a secret random salt), for 1 day, then deleted.
--    If the header is missing the old limits still apply (200 new per hour, 5000 total).
-- Re-saving the same phone (changing games, lucky numbers, language) is never limited.
begin;

drop function if exists public.tmp_hdr_probe();   -- temporary test function from 4 Dec

create table if not exists public.push_rate (
  ipkey text not null check (length(ipkey) = 64),
  at    timestamptz not null default now()
);
create index if not exists push_rate_ip_at on public.push_rate (ipkey, at);
alter table public.push_rate enable row level security;
revoke all on public.push_rate from anon, authenticated;

create table if not exists public.push_salt (
  one  boolean primary key default true check (one),
  salt bytea not null default extensions.gen_random_bytes(32)
);
insert into public.push_salt default values on conflict do nothing;
alter table public.push_salt enable row level security;
revoke all on public.push_salt from anon, authenticated;

create or replace function public.push_keys_ok(p_p256dh text, p_auth text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(p_p256dh ~ '^B[A-Za-z0-9_-]{86}=?$' and p_auth ~ '^[A-Za-z0-9_-]{22}(==)?$', false)
$$;
revoke all on function public.push_keys_ok(text, text) from public, anon, authenticated;

create or replace function public.push_save(p_endpoint text, p_p256dh text, p_auth text, p_games text[],
                                            p_mine jsonb default '{}'::jsonb, p_lang text default 'en')
returns void language plpgsql security definer set search_path = '' as $$
declare
  m jsonb := coalesce(p_mine, '{}'::jsonb);
  l text := case when p_lang = 'es' then 'es' else 'en' end;
  k text;
  v jsonb;
  ip text;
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
    if (select count(*) from public.push_alerts where created_at > now() - interval '1 hour') >= 200
       or (select count(*) from public.push_alerts) >= 5000 then
      raise exception 'Alerts are busy, please try again later';
    end if;
    ip := nullif(trim(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip', '')), '');
    if ip is not null then
      ipk := encode(extensions.digest(convert_to(ip, 'UTF8') || (select salt from public.push_salt), 'sha256'), 'hex');
      delete from public.push_rate where at < now() - interval '1 day';
      if (select count(*) from public.push_rate where ipkey = ipk and at > now() - interval '1 hour') >= 20 then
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

create or replace function public.push_move(p_old text, p_endpoint text, p_p256dh text, p_auth text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.push_keys_ok(p_p256dh, p_auth) then raise exception 'bad keys'; end if;
  update public.push_alerts set endpoint = p_endpoint, p256dh = p_p256dh, auth = p_auth, updated_at = now()
  where endpoint = p_old;
end $$;
revoke all on function public.push_move(text, text, text, text) from public;
grant execute on function public.push_move(text, text, text, text) to anon, authenticated;

commit;
