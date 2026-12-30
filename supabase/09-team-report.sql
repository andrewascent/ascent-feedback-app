-- Ascent feedback pilot: step 9, the team report widget for the staff page (Andrew, Dec 30 2026).
-- The widget works without signing in, so it carries a long random code. Without the code, or an admin sign-in, nothing comes back.
--   1. No names, no emails, no person ids. Heights only as a group, and only when 3 or more people are in that group.
--   2. Safety flags stay in Staff view.
--   3. An admin can hide a note from the team, and can make a new code, which stops the old widget at once.

create table public.report_key (
  one boolean primary key default true check (one),
  k text not null default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  made_at timestamptz not null default now()
);
create table public.report_hidden (
  user_id uuid not null references public.profiles on delete cascade,
  climb_id text not null check (climb_id ~ '^z[0-9]-[0-9]{1,4}$'),
  hidden_at timestamptz not null default now(),
  primary key (user_id, climb_id)
);
-- locked: nobody reads or writes these directly, only the functions below do
alter table public.report_key enable row level security;
alter table public.report_hidden enable row level security;
revoke all on public.report_key, public.report_hidden from public, anon, authenticated;
insert into public.report_key default values;

-- the code for the widget, admins only. fresh = true makes a new one
create function public.team_key(fresh boolean default false) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare r text;
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  if fresh then update public.report_key set k = replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), made_at = now() where one; end if;
  select x.k into r from public.report_key x where x.one;
  return r;
end $$;

create function public.team_hide(who uuid, climb text, hide boolean) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  if hide then insert into public.report_hidden (user_id, climb_id) values (who, climb) on conflict do nothing;
  else delete from public.report_hidden h where h.user_id = who and h.climb_id = climb; end if;
end $$;

create function public.team_report(code text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare adm boolean := public.is_admin(); today date := (now() at time zone 'America/New_York')::date; r jsonb;
begin
  if not adm and not exists (select 1 from public.report_key x where x.one and length(code) = 64 and x.k = code) then
    raise exception 'That code does not work' using errcode = '42501';
  end if;
  with f as (
    select f.user_id, f.climb_id, f.data d, (f.updated_at at time zone 'America/New_York')::date as day,
      case when jsonb_typeof(f.data->'me'->'hIn') = 'number' then
        case when (f.data->'me'->>'hIn')::numeric between 40 and 96 then
          case when (f.data->'me'->>'hIn')::numeric < 66 then 's' when (f.data->'me'->>'hIn')::numeric <= 70 then 'm' else 't' end end end as ht,
      h.user_id is not null as hid
    from public.feedback f left join public.report_hidden h on h.user_id = f.user_id and h.climb_id = f.climb_id
  ), big as (select f.ht from f where f.ht is not null group by f.ht having count(distinct f.user_id) >= 3)
  select jsonb_build_object(
    'at', now(), 'today', today, 'admin', adm,
    'people', (select count(distinct f.user_id) from f),
    'week', (select count(distinct f.user_id) from f where f.day > today - 7),
    'accounts', (select count(*) from public.profiles),
    'heights', (select count(distinct f.user_id) from f where f.ht is not null),
    'rows', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', f.climb_id, 'ago', today - f.day, 'status', f.d->>'status', 'stars', f.d->>'stars', 'felt', f.d->>'felt', 'sg', f.d->>'sg', 'tries', f.d->>'tries',
        'good', case when jsonb_typeof(f.d->'good') = 'array' then f.d->'good' end,
        'bad', case when jsonb_typeof(f.d->'bad') = 'array' then (f.d->'bad') - 'Sharp or spinning hold' - 'Bad fall zone' end,
        'stop', case when jsonb_typeof(f.d->'stop') = 'array' then f.d->'stop' end, 'fall', f.d->>'fall',
        'note', case when adm or not f.hid then nullif(left(f.d->>'note', 600), '') end,
        'ht', case when f.ht in (select big.ht from big) then f.ht end,
        'who', case when adm and coalesce(f.d->>'note', '') <> '' then f.user_id end, 'hid', case when adm and f.hid then true end))
      order by f.climb_id, md5(f.user_id::text || now()::text)) from f), '[]')) into r;
  return r;
end $$;
revoke execute on function public.team_key(boolean), public.team_hide(uuid, text, boolean), public.team_report(text) from public, anon, authenticated;
grant execute on function public.team_key(boolean), public.team_hide(uuid, text, boolean) to authenticated;
grant execute on function public.team_report(text) to anon, authenticated;
