-- Likes + comments on each draw ("talk"). Members only can like and post; anyone can read.
-- Paste the whole file into Supabase > SQL Editor and press Run. Safe to run again.
-- Tables have RLS on and NO policies: the site can only reach them through the checked
-- functions below (same pattern as push_*).

create table if not exists public.draw_likes (
  draw_id    text not null,
  user_id    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (draw_id, user_id)
);

create table if not exists public.comments (
  id           bigserial primary key,
  draw_id      text not null,
  user_id      uuid not null references auth.users(id) on delete cascade,
  body         text not null check (char_length(body) between 1 and 280),
  created_at   timestamptz not null default now(),
  hidden       boolean not null default false,
  hidden_by    text,                       -- 'reports' or 'admin'
  report_count int not null default 0
);
create index if not exists comments_draw_idx on public.comments (draw_id, id desc);
create index if not exists comments_user_idx on public.comments (user_id, created_at desc);
alter table public.comments add column if not exists reviewed_at timestamptz;   -- owner showed it again (security fixes 6 Dec 2026)

create table if not exists public.comment_likes (
  comment_id bigint not null references public.comments(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  primary key (comment_id, user_id)
);

create table if not exists public.comment_reports (
  comment_id bigint not null references public.comments(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id)
);

alter table public.draw_likes      enable row level security;
alter table public.comments        enable row level security;
alter table public.comment_likes   enable row level security;
alter table public.comment_reports enable row level security;
revoke all on public.draw_likes, public.comments, public.comment_likes, public.comment_reports from anon, authenticated;
revoke all on sequence public.comments_id_seq from anon, authenticated;

-- ---------- helpers ----------
-- a real draw id like boledo-2026-11-27, no older than 60 days and not in the future
create or replace function public.talk_draw_ok(p_draw text)
returns boolean language sql immutable set search_path = public, pg_temp as $$
  select coalesce(p_draw ~ '^(boledo|fantasy5|pick3|lottery)-\d{4}-\d{2}-\d{2}$', false)
$$;

create or replace function public.talk_draw_open(p_draw text)
returns boolean language plpgsql stable set search_path = public, pg_temp as $$
declare d date;
begin
  if not public.talk_draw_ok(p_draw) then return false; end if;
  begin d := to_date(right(p_draw, 10), 'YYYY-MM-DD'); exception when others then return false; end;
  return d between (now() at time zone 'America/Belize')::date - 60 and (now() at time zone 'America/Belize')::date + 1;
end $$;

-- the signed-in person must have finished their profile (18+ is confirmed at sign-up) and not be suspended
create or replace function public.talk_member()
returns uuid language plpgsql stable security definer set search_path = public, auth, pg_temp as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'Please sign in first'; end if;
  if not exists (select 1 from public.profiles where id = u and age_range is not null) then
    raise exception 'Please finish your account first';
  end if;
  if exists (select 1 from auth.users where id = u and banned_until is not null and banned_until > now()) then
    raise exception 'This account is suspended';
  end if;
  return u;
end $$;

-- ---------- read (anyone) ----------
-- guest-likes-2026-12-08.sql replaces this with talk_counts(text[], uuid); drop that first so the two never clash.
-- Run guest-likes-2026-12-08.sql again after this file to bring guest likes back.
drop function if exists public.talk_counts(text[], uuid);
create or replace function public.talk_counts(p_ids text[])
returns table (draw_id text, likes int, comments int, liked boolean)
language sql stable security definer set search_path = public, pg_temp as $$
  select i.id,
         (select count(*)::int from public.draw_likes l where l.draw_id = i.id),
         (select count(*)::int from public.comments c where c.draw_id = i.id and not c.hidden),
         coalesce(auth.uid() is not null and exists (select 1 from public.draw_likes l where l.draw_id = i.id and l.user_id = auth.uid()), false)
  from (select distinct unnest(p_ids[1:8]) as id) i
  where public.talk_draw_ok(i.id)
$$;

create or replace function public.talk_list(p_draw text, p_before bigint default null)
returns table (id bigint, nickname text, body text, created_at timestamptz, likes int, liked boolean, mine boolean, reported boolean)
language sql stable security definer set search_path = public, pg_temp as $$
  select c.id, coalesce(p.nickname, 'member'), c.body, c.created_at,
         (select count(*)::int from public.comment_likes cl where cl.comment_id = c.id),
         coalesce(exists (select 1 from public.comment_likes cl where cl.comment_id = c.id and cl.user_id = auth.uid()), false),
         coalesce(c.user_id = auth.uid(), false),
         coalesce(exists (select 1 from public.comment_reports r where r.comment_id = c.id and r.user_id = auth.uid()), false)
  from public.comments c
  left join public.profiles p on p.id = c.user_id
  where public.talk_draw_ok(p_draw) and c.draw_id = p_draw and not c.hidden
    and (p_before is null or c.id < p_before)
  order by c.id desc
  limit 30
$$;

-- ---------- write (members) ----------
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
  return query select now_liked, (select count(*)::int from public.draw_likes l where l.draw_id = p_draw);
end $$;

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
  if exists (select 1 from public.comments c where c.user_id = u and c.created_at > now() - interval '30 seconds') then
    raise exception 'Please wait a few seconds before posting again';
  end if;
  if (select count(*) from public.comments c where c.user_id = u and c.created_at > now() - interval '1 day') >= 30 then
    raise exception 'You''ve reached today''s limit of 30 comments';
  end if;
  if exists (select 1 from public.comments c where c.user_id = u and c.draw_id = p_draw and lower(c.body) = lower(b) and c.created_at > now() - interval '1 day') then
    raise exception 'You already posted that';
  end if;
  insert into public.comments (draw_id, user_id, body) values (p_draw, u, b) returning id into new_id;
  return new_id;
end $$;

create or replace function public.talk_delete(p_id bigint)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'Please sign in first'; end if;
  -- a comment that was reported or hidden is kept for the owner to review (hidden from everyone else);
  -- deleting the whole account still removes it
  update public.comments set hidden = true, hidden_by = coalesce(hidden_by, 'author')
   where id = p_id and user_id = auth.uid() and (hidden or report_count > 0);
  delete from public.comments where id = p_id and user_id = auth.uid() and not hidden and report_count = 0;
end $$;

create or replace function public.talk_like_comment(p_id bigint)
returns table (liked boolean, likes int)
language plpgsql security definer set search_path = public, pg_temp as $$
declare u uuid := public.talk_member(); now_liked boolean;
begin
  if not exists (select 1 from public.comments c where c.id = p_id and not c.hidden) then raise exception 'That comment is gone'; end if;
  if exists (select 1 from public.comment_likes cl where cl.comment_id = p_id and cl.user_id = u) then
    delete from public.comment_likes cl where cl.comment_id = p_id and cl.user_id = u; now_liked := false;
  else
    insert into public.comment_likes (comment_id, user_id) values (p_id, u); now_liked := true;
  end if;
  return query select now_liked, (select count(*)::int from public.comment_likes cl where cl.comment_id = p_id);
end $$;

-- 3 reports from established members (7+ day old account, 1+ comment; copies of one inbox count once) hide a comment
-- until the owner looks at it (6 Dec 2026). Needs public.email_norm from signup-and-alert-confirm-2026-12-06.sql.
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

-- ---------- admin ----------
drop function if exists public.admin_comments(boolean);
create or replace function public.admin_comments(p_flagged_only boolean default false, p_draw text default null)
returns table (id bigint, draw_id text, user_id uuid, nickname text, body text, created_at timestamptz, hidden boolean, hidden_by text, report_count int)
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if not public.is_admin() then raise exception 'Only admins can do this'; end if;
  return query
    select c.id, c.draw_id, c.user_id, coalesce(p.nickname, 'member'), c.body, c.created_at, c.hidden, c.hidden_by, c.report_count
    from public.comments c left join public.profiles p on p.id = c.user_id
    where (not p_flagged_only or c.hidden or c.report_count > 0)
      and (p_draw is null or c.draw_id = p_draw)
    order by (c.hidden or c.report_count > 0) desc, c.id desc
    limit 200;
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

-- ---------- who may call what ----------
revoke all on function public.talk_draw_ok(text), public.talk_draw_open(text), public.talk_member(),
  public.talk_counts(text[]), public.talk_list(text, bigint), public.talk_like(text), public.talk_post(text, text),
  public.talk_delete(bigint), public.talk_like_comment(bigint), public.talk_report(bigint),
  public.admin_comments(boolean, text), public.admin_comment_hide(bigint, boolean) from public, anon, authenticated;
grant execute on function public.talk_counts(text[]), public.talk_list(text, bigint) to anon, authenticated;
grant execute on function public.talk_like(text), public.talk_post(text, text), public.talk_delete(bigint),
  public.talk_like_comment(bigint), public.talk_report(bigint),
  public.admin_comments(boolean, text), public.admin_comment_hide(bigint, boolean) to authenticated;
