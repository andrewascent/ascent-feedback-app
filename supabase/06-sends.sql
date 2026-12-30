-- Ascent feedback pilot: step 6, recent sends and who climbed it
-- One list for the app: who sent or is projecting which climb, with their player card.
-- Two promises are kept here, in the database, so no phone can get around them:
--   1. Nobody is in the list until they pick "Share mine" in the app (about.prof.share = 1).
--   2. You only get other people's grades on a climb after you have saved your own.
-- Never included: email, height, notes, stars or safety flags.
create function public.sends_list()
returns table (person uuid, name text, climb_id text, status text, sent_on text,
               graded boolean, sg text, felt text, card jsonb, sends bigint, flashes bigint)
language sql stable security definer set search_path = '' as $$
  select p.id, p.name, f.climb_id, f.data->>'status',
    case when f.data->>'at' ~ '^20\d\d-[01]\d-[0-3]\d$' then f.data->>'at'
         else to_char(f.updated_at at time zone 'America/New_York', 'YYYY-MM-DD') end,
    f.data->>'sg' is not null or f.data->>'felt' is not null,
    case when mine.ok then left(f.data->>'sg', 8) end,
    case when mine.ok then left(f.data->>'felt', 8) end,
    jsonb_build_object('title', p.about->'prof'->'title', 'move', p.about->'prof'->'move', 'gear', p.about->'prof'->'gear', 'lvl', p.about->'lvl'),
    count(*) filter (where f.data->>'status' in ('sent', 'flash')) over (partition by p.id),
    count(*) filter (where f.data->>'status' = 'flash') over (partition by p.id)
  from public.feedback f
  join public.profiles p on p.id = f.user_id and p.about->'prof'->>'share' = '1'
  left join lateral (
    select true as ok from public.feedback m
    where m.user_id = auth.uid() and m.climb_id = f.climb_id
      and m.data->>'status' in ('sent', 'flash', 'proj')
      and (m.data->>'sg' is not null or m.data->>'felt' is not null)
  ) mine on true
  where f.user_id <> auth.uid()
    and f.data->>'status' in ('sent', 'flash', 'proj')
    and exists (select 1 from public.profiles me where me.id = auth.uid())
  order by f.updated_at desc
  limit 3000
$$;
revoke execute on function public.sends_list() from public, anon, authenticated;
grant execute on function public.sends_list() to authenticated;
