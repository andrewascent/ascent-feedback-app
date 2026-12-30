-- Ascent feedback pilot: step 8, grade opinions without names (Andrew, Dec 29 2026).
-- Climbers still see who sent what. What someone thought of a grade is only ever sent to a phone as a total.
--   1. Totals start at 3 other climbers, so nobody can be picked out.
--   2. You only get the totals after you have saved your own grade, so nobody is swayed.
--   3. Anyone who picked "Keep private" is left out of the totals too.
-- Staff views are not affected: admins still read the ratings themselves.

-- the list of sends keeps its shape, so phones on the older app keep working, but it no longer says anything about grades
create or replace function public.sends_list()
returns table (person uuid, name text, climb_id text, status text, sent_on text,
               graded boolean, sg text, felt text, card jsonb, sends bigint, flashes bigint)
language sql stable security definer set search_path = '' as $$
  select p.id, p.name, f.climb_id, f.data->>'status',
    case when f.data->>'at' ~ '^20\d\d-[01]\d-[0-3]\d$' then f.data->>'at'
         else to_char(f.updated_at at time zone 'America/New_York', 'YYYY-MM-DD') end,
    false, null::text, null::text,
    jsonb_build_object('title', p.about->'prof'->'title', 'move', p.about->'prof'->'move', 'gear', p.about->'prof'->'gear', 'lvl', p.about->'lvl'),
    count(*) filter (where f.data->>'status' in ('sent', 'flash')) over (partition by p.id),
    count(*) filter (where f.data->>'status' = 'flash') over (partition by p.id)
  from public.feedback f
  join public.profiles p on p.id = f.user_id and p.about->'prof'->>'share' = '1'
  where f.user_id <> auth.uid()
    and f.data->>'status' in ('sent', 'flash', 'proj')
    and exists (select 1 from public.profiles me where me.id = auth.uid())
  order by f.updated_at desc
  limit 3000
$$;

-- one row per climb: how many others graded it, and the totals once you have graded it yourself
create function public.grade_totals()
returns table (climb_id text, n int, open boolean, sg jsonb, felt jsonb)
language sql stable security definer set search_path = '' as $$
  with g as (
    select f.climb_id, f.user_id, left(f.data->>'sg', 8) as sg,
      case when f.data->>'felt' in ('easy', 'right', 'hard') then f.data->>'felt' end as felt
    from public.feedback f join public.profiles p on p.id = f.user_id
    where f.data->>'status' in ('sent', 'flash', 'proj') and (f.data->>'sg' is not null or f.data->>'felt' is not null)
      and (p.about->'prof'->>'share' is distinct from '0' or f.user_id = auth.uid())
  ), t as (
    select g.climb_id, count(*)::int as n from g where g.user_id <> auth.uid() group by 1 having count(*) >= 3
  ), mine as (select g.climb_id from g where g.user_id = auth.uid())
  select t.climb_id, t.n, m.climb_id is not null,
    case when m.climb_id is not null then coalesce((select jsonb_object_agg(x.sg, x.c) from (select g.sg, count(*) c from g where g.climb_id = t.climb_id and g.user_id <> auth.uid() and g.sg is not null group by 1) x), '{}') end,
    case when m.climb_id is not null then coalesce((select jsonb_object_agg(x.felt, x.c) from (select g.felt, count(*) c from g where g.climb_id = t.climb_id and g.user_id <> auth.uid() and g.felt is not null group by 1) x), '{}') end
  from t left join mine m on m.climb_id = t.climb_id
  where exists (select 1 from public.profiles me where me.id = auth.uid())
$$;
revoke execute on function public.grade_totals() from public, anon, authenticated;
grant execute on function public.grade_totals() to authenticated;
