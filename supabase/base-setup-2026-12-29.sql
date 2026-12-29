-- The base setup: member profiles, saved Lucky Numbers, admins and the admin log.
-- Copied from the live database on 29 Dec 2026 (audit point 7), so it can be rebuilt. NOT needed on the live site.
-- For a NEW, empty Supabase project: run this file FIRST, then the other files in the order written in supabase/README.md.
-- It holds no member details and no keys. The first admin is added by hand at the end.

create table if not exists public.profiles (
  id               uuid primary key references auth.users(id) on delete cascade,
  nickname         text not null constraint nickname_shape check (nickname ~ '^[A-Za-z0-9_]{3,16}$'),
  first_name       text constraint first_name_len check (first_name is null or char_length(first_name) <= 40),
  age_range        text not null constraint age_range_list check (age_range = any (array['18-24','25-34','35-44','45-54','55-64','65+'])),
  district         text not null constraint district_list check (district = any (array['Belize','Cayo','Corozal','Orange Walk','Stann Creek','Toledo','Outside Belize'])),
  news_opt_in      boolean not null default false,
  terms_version    text not null,
  consent_at       timestamptz not null default now(),
  created_at       timestamptz not null default now(),
  last_seen        timestamptz not null default now(),
  reminder_sent_at timestamptz
);
create unique index if not exists profiles_nickname_unique on public.profiles (lower(nickname));

create table if not exists public.lucky_numbers (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  mine       jsonb not null default '{}'::jsonb constraint mine_is_object check (jsonb_typeof(mine) = 'object')
             constraint mine_small check (pg_column_size(mine) < 4000),
  updated_at timestamptz not null default now()
);

create table if not exists public.admins (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now()
);

create table if not exists public.admin_log (
  id       bigint generated always as identity primary key,
  admin_id uuid default auth.uid(),
  action   text not null constraint action_len check (char_length(action) <= 40),
  detail   text constraint detail_len check (detail is null or char_length(detail) <= 300),
  at       timestamptz not null default now()
);

-- ---------- functions ----------
CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.admins where user_id = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION public.mask_email(e text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select case when e is null or position('@' in e) = 0 then ''
              else left(e, 1) || '•••' || substr(e, position('@' in e)) end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_write_log(act text, det text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  insert into public.admin_log (admin_id, action, detail) values (auth.uid(), left(act, 40), left(det, 300));
$function$;

CREATE OR REPLACE FUNCTION public.nickname_available(nick text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select nick ~ '^[A-Za-z0-9_]{3,16}$'
     and not exists (select 1 from public.profiles where lower(nickname) = lower(nick));
$function$;

CREATE OR REPLACE FUNCTION public.delete_my_account()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
begin
  if auth.uid() is null then raise exception 'Please sign in first'; end if;
  if exists (select 1 from public.admins where user_id = auth.uid()) then
    raise exception 'Admin accounts can''t be deleted from the app';
  end if;
  delete from auth.users where id = auth.uid();   -- profile and Lucky Numbers go with it
end $function$;

CREATE OR REPLACE FUNCTION public.admin_users()
 RETURNS TABLE(id uuid, nickname text, first_name text, age_range text, district text, news_opt_in boolean, joined timestamp with time zone, last_seen timestamp with time zone, email_masked text, confirmed boolean, suspended boolean, is_admin boolean, has_profile boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  perform public.admin_write_log('opened list', null);
  return query
    select u.id, p.nickname, p.first_name, p.age_range, p.district, coalesce(p.news_opt_in, false),
           coalesce(p.created_at, u.created_at), greatest(p.last_seen, u.last_sign_in_at),
           public.mask_email(u.email::text), u.email_confirmed_at is not null,
           coalesce(u.banned_until > now(), false),
           exists (select 1 from public.admins a where a.user_id = u.id), p.id is not null
    from auth.users u left join public.profiles p on p.id = u.id
    order by coalesce(p.created_at, u.created_at) desc;
end $function$;

CREATE OR REPLACE FUNCTION public.admin_export(with_contacts boolean)
 RETURNS TABLE(nickname text, first_name text, age_range text, district text, news_opt_in boolean, joined timestamp with time zone, last_seen timestamp with time zone, confirmed boolean, suspended boolean, email text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare c int;
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  select count(*) into c from auth.users;
  perform public.admin_write_log(case when with_contacts then 'downloaded WITH contacts' else 'downloaded list' end, c || ' members');
  return query
    select p.nickname, p.first_name, p.age_range, p.district, coalesce(p.news_opt_in, false),
           coalesce(p.created_at, u.created_at), greatest(p.last_seen, u.last_sign_in_at),
           u.email_confirmed_at is not null, coalesce(u.banned_until > now(), false),
           case when with_contacts then u.email::text else null end
    from auth.users u left join public.profiles p on p.id = u.id
    order by coalesce(p.created_at, u.created_at) desc;
end $function$;

CREATE OR REPLACE FUNCTION public.admin_reveal_email(target uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare e text; n text;
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  select u.email, p.nickname into e, n from auth.users u left join public.profiles p on p.id = u.id where u.id = target;
  perform public.admin_write_log('showed email', coalesce(n, 'no nickname') || ' (' || target || ')');
  return e;
end $function$;

CREATE OR REPLACE FUNCTION public.admin_signout_user(target uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare n text;
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  select nickname into n from public.profiles where id = target;
  delete from auth.sessions where user_id = target;
  perform public.admin_write_log('signed out devices', coalesce(n, 'no nickname') || ' (' || target || ')');
end $function$;

CREATE OR REPLACE FUNCTION public.admin_suspend(target uuid, suspend boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare n text;
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  if exists (select 1 from public.admins where user_id = target) then raise exception 'Admins can''t be suspended'; end if;
  select nickname into n from public.profiles where id = target;
  update auth.users set banned_until = case when suspend then now() + interval '100 years' else null end where id = target;
  if suspend then delete from auth.sessions where user_id = target; end if;
  perform public.admin_write_log(case when suspend then 'suspended' else 'unsuspended' end, coalesce(n, 'no nickname') || ' (' || target || ')');
end $function$;

CREATE OR REPLACE FUNCTION public.admin_delete_user(target uuid, typed_nickname text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare n text;
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  if target = auth.uid() or exists (select 1 from public.admins where user_id = target) then raise exception 'Admins can''t be deleted from this page'; end if;
  select nickname into n from public.profiles where id = target;
  if n is not null and lower(coalesce(typed_nickname, '')) <> lower(n) then raise exception 'The nickname typed doesn''t match'; end if;
  if n is null and coalesce(typed_nickname, '') <> 'DELETE' then raise exception 'Type DELETE to remove an account with no nickname'; end if;
  perform public.admin_write_log('deleted member', coalesce(n, 'no nickname') || ' (' || target || ')');
  delete from auth.users where id = target;  -- profile and lucky numbers go with it
end $function$;

CREATE OR REPLACE FUNCTION public.cleanup_unfinished()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare a int := 0; b int := 0;
begin
  with gone as (
    delete from auth.users u
    where u.email_confirmed_at is null
      and u.created_at < now() - interval '24 hours'
      and not exists (select 1 from public.profiles p where p.id = u.id)
      and not exists (select 1 from public.admins x where x.user_id = u.id)
    returning 1)
  select count(*) into a from gone;

  with gone as (
    delete from auth.users u
    where u.email_confirmed_at is not null
      and u.created_at < now() - interval '7 days'
      and not exists (select 1 from public.profiles p where p.id = u.id)
      and not exists (select 1 from public.admins x where x.user_id = u.id)
    returning 1)
  select count(*) into b from gone;

  insert into public.admin_log (admin_id, action, detail)
  values (null, 'auto clean-up', a || ' never confirmed (24 h), ' || b || ' never finished details (7 days)');
  return a + b;
end $function$;

CREATE OR REPLACE FUNCTION public.cleanup_inactive()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare gone_n int := 0; due_n int := 0;
begin
  -- came back after a reminder: clear it
  update public.profiles p set reminder_sent_at = null
  from auth.users u
  where u.id = p.id and p.reminder_sent_at is not null
    and greatest(least(p.last_seen, now()), coalesce(u.last_sign_in_at, p.created_at)) > p.reminder_sent_at;

  -- delete: 2 years unused, reminded 30+ days ago, not back since
  with gone as (
    delete from auth.users u
    using public.profiles p
    where p.id = u.id
      and greatest(least(p.last_seen, now()), coalesce(u.last_sign_in_at, p.created_at)) < now() - interval '2 years'
      and p.reminder_sent_at is not null
      and p.reminder_sent_at < now() - interval '30 days'
      and not exists (select 1 from public.admins x where x.user_id = u.id)
    returning 1)
  select count(*) into gone_n from gone;

  -- reminders due: unused for 2 years minus 30 days and not reminded yet
  select count(*) into due_n
  from public.profiles p join auth.users u on u.id = p.id
  where p.reminder_sent_at is null
    and greatest(least(p.last_seen, now()), coalesce(u.last_sign_in_at, p.created_at)) < now() - interval '2 years' + interval '30 days'
    and not exists (select 1 from public.admins x where x.user_id = p.id);

  insert into public.admin_log (admin_id, action, detail)
  values (null, 'auto clean-up', gone_n || ' unused for 2 years deleted, ' || due_n || ' reminder email(s) due');
  return gone_n;
end $function$;

CREATE OR REPLACE FUNCTION public.protect_profile()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  new.id := old.id; new.created_at := old.created_at;
  new.consent_at := old.consent_at; new.terms_version := old.terms_version;
  return new;
end $function$;

drop trigger if exists protect_profile on public.profiles;
create trigger protect_profile before update on public.profiles for each row execute function public.protect_profile();

-- ---------- who may do what ----------
alter table public.profiles      enable row level security;
alter table public.lucky_numbers enable row level security;
alter table public.admins        enable row level security;
alter table public.admin_log     enable row level security;
revoke all on public.profiles, public.lucky_numbers, public.admins, public.admin_log from public, anon, authenticated;
grant select, insert, update, delete on public.profiles, public.lucky_numbers to authenticated;
grant select on public.admins to authenticated;
grant select, insert on public.admin_log to authenticated;

drop policy if exists "own profile read"   on public.profiles;
drop policy if exists "own profile insert" on public.profiles;
drop policy if exists "own profile update" on public.profiles;
drop policy if exists "own profile delete" on public.profiles;
drop policy if exists "own numbers"        on public.lucky_numbers;
drop policy if exists "admins read admins" on public.admins;
drop policy if exists "admins read log"    on public.admin_log;
drop policy if exists "admins write log"   on public.admin_log;
create policy "own profile read"   on public.profiles for select to authenticated using (id = auth.uid() or public.is_admin());
create policy "own profile insert" on public.profiles for insert to authenticated with check (id = auth.uid());
create policy "own profile update" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create policy "own profile delete" on public.profiles for delete to authenticated using (id = auth.uid());
create policy "own numbers"        on public.lucky_numbers for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "admins read admins" on public.admins for select to authenticated using (public.is_admin());
create policy "admins read log"    on public.admin_log for select to authenticated using (public.is_admin());
create policy "admins write log"   on public.admin_log for insert to authenticated with check (public.is_admin() and admin_id = auth.uid());

revoke all on function public.is_admin(), public.admin_users(), public.admin_export(boolean), public.admin_reveal_email(uuid),
  public.admin_signout_user(uuid), public.admin_suspend(uuid, boolean), public.admin_delete_user(uuid, text), public.delete_my_account(),
  public.admin_write_log(text, text), public.cleanup_unfinished(), public.cleanup_inactive() from public, anon, authenticated;
grant execute on function public.is_admin(), public.admin_users(), public.admin_export(boolean), public.admin_reveal_email(uuid),
  public.admin_signout_user(uuid), public.admin_suspend(uuid, boolean), public.admin_delete_user(uuid, text), public.delete_my_account() to authenticated;
grant execute on function public.nickname_available(text) to anon, authenticated;

-- ---------- daily clean-up (needs the pg_cron extension) ----------
select cron.schedule('mn-nightly-cleanup', '15 9 * * *', 'select public.cleanup_unfinished()');
select cron.schedule('mn-inactive-cleanup', '20 9 * * *', 'select public.cleanup_inactive()');

-- The first admin (put the real account's email in, then run it once by hand):
--   insert into public.admins (user_id) select id from auth.users where email = 'YOUR-EMAIL';
