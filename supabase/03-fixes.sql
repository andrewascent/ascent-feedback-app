-- Ascent feedback pilot: step 3, real first ascents, safety checks, tighter locks

-- 1. Tighter locks: signed-out visitors get nothing at all, and records have a size limit
revoke all on all tables in schema public from anon;
revoke truncate, references, trigger on all tables in schema public from authenticated;
alter default privileges in schema public revoke all on tables from anon;
alter table public.feedback add constraint climb_id_shape check (climb_id ~ '^z[0-9]-[0-9]{1,4}$');
alter table public.feedback add constraint feedback_size check (octet_length(data::text) <= 8000);
alter table public.profiles add constraint name_length check (char_length(name) <= 60);
alter table public.profiles add constraint about_size check (octet_length(about::text) <= 8000);

-- The database, not the phone, says when a rating was saved
create function public.stamp_feedback() returns trigger
language plpgsql set search_path = '' as $$ begin new.updated_at := now(); return new; end $$;
create trigger stamp_feedback before insert or update on public.feedback
  for each row execute function public.stamp_feedback();

-- 2. First ascents: one row per climb. The first person to log a send gets it.
create table public.first_ascents (
  climb_id text primary key,
  user_id uuid not null references public.profiles on delete cascade,
  sent_at timestamptz not null default now()
);
alter table public.first_ascents enable row level security;
revoke all on public.first_ascents from anon, authenticated;

-- Who already has it, from the ratings saved so far
insert into public.first_ascents (climb_id, user_id, sent_at)
select distinct on (climb_id) climb_id, user_id, updated_at from public.feedback
where data->>'status' in ('sent', 'flash') order by climb_id, updated_at;

-- Runs by itself after every rating. If the holder takes the send back, it goes to the next person who sent it.
create function public.track_first_ascent() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  cid text := case when tg_op = 'DELETE' then old.climb_id else new.climb_id end;
  uid uuid := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
  sent boolean := tg_op <> 'DELETE' and coalesce(new.data->>'status' in ('sent', 'flash'), false);
begin
  if sent then
    insert into public.first_ascents (climb_id, user_id) values (cid, uid) on conflict do nothing;
  else
    delete from public.first_ascents where climb_id = cid and user_id = uid;
    if found then
      insert into public.first_ascents (climb_id, user_id, sent_at)
      select f.climb_id, f.user_id, f.updated_at from public.feedback f
      where f.climb_id = cid and f.user_id <> uid and f.data->>'status' in ('sent', 'flash')
      order by f.updated_at limit 1 on conflict do nothing;
    end if;
  end if;
  return null;
end $$;
create trigger track_first_ascent after insert or update or delete on public.feedback
  for each row execute function public.track_first_ascent();

-- What members can see about a first ascent: the name and the player card. Never email, height or notes.
create function public.fa_list()
returns table (climb_id text, name text, sent_at timestamptz, me boolean, card jsonb, sends bigint, flashes bigint, fas bigint)
language sql stable security definer set search_path = '' as $$
  select a.climb_id, p.name, a.sent_at, a.user_id = auth.uid(),
    jsonb_build_object('title', p.about->'prof'->'title', 'move', p.about->'prof'->'move', 'gear', p.about->'prof'->'gear', 'lvl', p.about->'lvl'),
    (select count(*) from public.feedback f where f.user_id = p.id and f.data->>'status' in ('sent', 'flash')),
    (select count(*) from public.feedback f where f.user_id = p.id and f.data->>'status' = 'flash'),
    (select count(*) from public.first_ascents b where b.user_id = p.id)
  from public.first_ascents a join public.profiles p on p.id = a.user_id
  where exists (select 1 from public.profiles me where me.id = auth.uid())
$$;
revoke execute on function public.stamp_feedback(), public.track_first_ascent(), public.fa_list() from public, anon, authenticated;
grant execute on function public.fa_list() to authenticated;

-- 3. Safety checks: an admin marks a flagged climb as checked. Members can't see or change these.
create table public.safety_checks (
  user_id uuid not null references public.profiles on delete cascade,
  climb_id text not null,
  flag_at text not null default '',
  checked_by uuid not null default auth.uid() references public.profiles on delete cascade,
  checked_at timestamptz not null default now(),
  primary key (user_id, climb_id)
);
alter table public.safety_checks enable row level security;
create policy "admins manage safety checks" on public.safety_checks for all to authenticated
  using (public.is_admin()) with check (public.is_admin() and checked_by = auth.uid());
revoke all on public.safety_checks from anon, authenticated;
grant select, insert, update, delete on public.safety_checks to authenticated;
