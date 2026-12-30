-- Ascent feedback pilot: step 7, At the gym.
-- Everyone with an account can use it: Andrew only gives accounts to adults (Dec 29 2026). If accounts ever open to all members, this rule needs another look.
-- An admin can turn it off for one person. They get nothing back at all.
-- Phones can't read or write these tables. They can only use the gym_ functions below, which keep the rules:
--   check-ins end after 2 hours or at 10 PM, 15 people at once, 3 waves then a 30 minute break,
--   where you are shows only to people you both waved with, 5 people in a group, hiding works both ways.

create table public.gym_off (
  -- people an admin has turned it off for
  user_id uuid primary key references public.profiles on delete cascade,
  off_by uuid references public.profiles on delete set null,
  off_at timestamptz not null default now()
);
create table public.gym_here (
  user_id uuid primary key references public.profiles on delete cascade,
  up text not null default 'Anything' check (up in ('Anything', 'Sessioning', 'Projecting')),
  since timestamptz not null default now(),
  until timestamptz not null,
  place text check (place in ('Front desk', 'Training room', 'Garage')),
  zone int check (zone between 1 and 7),
  shirt text check (shirt in ('Black', 'White', 'Grey', 'Red', 'Blue', 'Green', 'Yellow')),
  place_at timestamptz,
  grp uuid
);
create table public.gym_waves (
  from_id uuid not null references public.profiles on delete cascade,
  to_id uuid not null references public.profiles on delete cascade,
  k int not null default 1,
  at timestamptz not null default now(),
  primary key (from_id, to_id), check (from_id <> to_id)
);
create table public.gym_hides (
  user_id uuid not null references public.profiles on delete cascade,
  hidden_id uuid not null references public.profiles on delete cascade,
  primary key (user_id, hidden_id), check (user_id <> hidden_id)
);
alter table public.gym_off enable row level security;
alter table public.gym_here enable row level security;
alter table public.gym_waves enable row level security;
alter table public.gym_hides enable row level security;
revoke all on public.gym_off, public.gym_here, public.gym_waves, public.gym_hides from anon, authenticated;

-- ---- small helpers, not reachable from a phone
create function public.gym_ok(p uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles a where a.id = p) and not exists (select 1 from public.gym_off o where o.user_id = p) $$;
create function public.gym_hid(a uuid, b uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.gym_hides h where (h.user_id = a and h.hidden_id = b) or (h.user_id = b and h.hidden_id = a)) $$;
-- a wave counts for this visit only: both people must have been here when it was sent
create function public.gym_waved(a uuid, b uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.gym_waves w
    join public.gym_here x on x.user_id = a and x.until > now() and w.at >= x.since
    join public.gym_here y on y.user_id = b and y.until > now() and w.at >= y.since
    where w.from_id = a and w.to_id = b) $$;

-- everything one phone may see. msg says why something was refused.
create function public.gym_view(msg text) returns jsonb language sql stable security definer set search_path = '' as $$
  select case when not public.gym_ok(auth.uid()) then jsonb_build_object('ok', false) else jsonb_build_object(
    'ok', true, 'msg', msg,
    'me', (select jsonb_build_object('left', extract(epoch from m.until - now())::int, 'up', m.up, 'place', m.place, 'zone', m.zone, 'shirt', m.shirt, 'grp', m.grp)
           from public.gym_here m where m.user_id = auth.uid() and m.until > now()),
    'here', coalesce((select jsonb_agg(jsonb_build_object(
        'person', p.id, 'name', p.name, 'up', h.up, 'mins', (extract(epoch from now() - h.since) / 60)::int,
        'grp', (select h.grp where (select count(*) from public.gym_here g where g.grp = h.grp and g.until > now()) > 1),
        'got', public.gym_waved(p.id, auth.uid()), 'sent', public.gym_waved(auth.uid(), p.id),
        'k', case when w.at > now() - interval '30 minutes' then w.k end, 'ago', extract(epoch from now() - w.at)::int,
        'spot', case when h.place is not null and public.gym_waved(p.id, auth.uid()) and public.gym_waved(auth.uid(), p.id)
          then jsonb_build_object('p', h.place, 'z', h.zone, 's', h.shirt, 'ago', extract(epoch from now() - h.place_at)::int) end,
        'card', jsonb_build_object('title', p.about->'prof'->'title', 'move', p.about->'prof'->'move', 'gear', p.about->'prof'->'gear', 'lvl', p.about->'lvl')
      ) order by h.since, p.id)
      from public.gym_here h join public.profiles p on p.id = h.user_id
      left join public.gym_waves w on w.from_id = auth.uid() and w.to_id = h.user_id
      where h.until > now() and h.user_id <> auth.uid() and not public.gym_hid(auth.uid(), h.user_id)), '[]'::jsonb),
    'hidden', coalesce((select jsonb_agg(jsonb_build_object('person', p.id, 'name', p.name) order by p.name)
      from public.gym_hides x join public.profiles p on p.id = x.hidden_id where x.user_id = auth.uid()), '[]'::jsonb)
  ) end $$;

-- ---- what a phone can ask for
create function public.gym_state() returns jsonb language sql stable security definer set search_path = '' as $$
  select public.gym_view(null) $$;

create function public.gym_in(want text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); ny timestamp := now() at time zone 'America/New_York';
  shut timestamptz := (date_trunc('day', now() at time zone 'America/New_York') + interval '22 hours') at time zone 'America/New_York';
  w text := case when want in ('Anything', 'Sessioning', 'Projecting') then want else 'Anything' end;
begin
  if not public.gym_ok(me) then return public.gym_view(null); end if;
  perform pg_advisory_xact_lock(7707); -- one at a time, so two people can't take the last spot
  delete from public.gym_here where until <= now();
  update public.gym_here set up = w where user_id = me;
  if found then return public.gym_view(null); end if;
  if extract(hour from ny) < 5 or now() >= shut then return public.gym_view('closed'); end if;
  if (select count(*) from public.gym_here) >= 15 then return public.gym_view('full'); end if;
  insert into public.gym_here (user_id, up, since, until) values (me, w, now(), least(now() + interval '2 hours', shut));
  return public.gym_view(null);
end $$;

create function public.gym_out() returns jsonb language plpgsql security definer set search_path = '' as $$
begin delete from public.gym_here where user_id = auth.uid(); return public.gym_view(null); end $$;

create function public.gym_wave(who uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v public.gym_waves; back boolean;
begin
  perform pg_advisory_xact_lock(7707);
  if not public.gym_ok(me) or who = me then return public.gym_view(null); end if;
  if (select count(*) from public.gym_here h where h.user_id in (me, who) and h.until > now()) < 2 or public.gym_hid(me, who) then return public.gym_view('gone'); end if;
  back := public.gym_waved(who, me);
  if back and public.gym_waved(me, who) then return public.gym_view(null); end if;
  select * into v from public.gym_waves where from_id = me and to_id = who;
  if v.at > now() - interval '30 minutes' then
    if not back and (v.k >= 3 or v.at > now() - interval '9 seconds') then return public.gym_view('wait'); end if;
    update public.gym_waves set k = least(v.k + 1, 3), at = now() where from_id = me and to_id = who;
  else
    insert into public.gym_waves (from_id, to_id) values (me, who) on conflict (from_id, to_id) do update set k = 1, at = now();
  end if;
  return public.gym_view(null);
end $$;

create function public.gym_spot(p text, z int, s text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  update public.gym_here set place = case when p in ('Front desk', 'Training room', 'Garage') then p end,
    zone = case when p = 'Garage' and z between 1 and 7 then z end,
    shirt = case when s in ('Black', 'White', 'Grey', 'Red', 'Blue', 'Green', 'Yellow') then s end, place_at = now()
  where user_id = auth.uid() and until > now();
  return public.gym_view(null);
end $$;

-- "We're climbing together". Only after you both waved.
create function public.gym_join(who uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); mine uuid; theirs uuid; g uuid;
begin
  perform pg_advisory_xact_lock(7707);
  if not (public.gym_ok(me) and public.gym_waved(me, who) and public.gym_waved(who, me)) or public.gym_hid(me, who) then return public.gym_view('gone'); end if;
  select grp into mine from public.gym_here where user_id = me; select grp into theirs from public.gym_here where user_id = who;
  g := coalesce(theirs, mine, gen_random_uuid());
  if (select count(*) from public.gym_here h where h.until > now() and (h.user_id in (me, who) or h.grp in (mine, theirs))) > 5 then return public.gym_view('big'); end if;
  update public.gym_here h set grp = g where h.user_id in (me, who) or h.grp in (mine, theirs);
  return public.gym_view(null);
end $$;

create function public.gym_leave() returns jsonb language plpgsql security definer set search_path = '' as $$
begin update public.gym_here set grp = null where user_id = auth.uid(); return public.gym_view(null); end $$;

-- hide from someone (and them from you). They are never told.
create function public.gym_hide(who uuid, hid boolean) returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if not public.gym_ok(me) or not public.gym_ok(who) or who = me then return public.gym_view(null); end if;
  if hid then
    insert into public.gym_hides values (me, who) on conflict do nothing;
    delete from public.gym_waves where (from_id = me and to_id = who) or (from_id = who and to_id = me);
    update public.gym_here set grp = null where user_id = me and grp = (select h.grp from public.gym_here h where h.user_id = who);
  else delete from public.gym_hides where user_id = me and hidden_id = who; end if;
  return public.gym_view(null);
end $$;

-- ---- admins only: who can use it, and who wants phone alerts
create function public.gym_people() returns table (person uuid, name text, email text, allowed boolean, alerts text) language sql stable security definer set search_path = '' as $$
  select p.id, p.name, p.email, public.gym_ok(p.id), p.about->'prof'->>'alerts' from public.profiles p where public.is_admin() order by lower(p.name), p.id $$;
create function public.gym_allow(who uuid, allowed boolean) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  if allowed then delete from public.gym_off where user_id = who;
  else insert into public.gym_off (user_id, off_by) values (who, auth.uid()) on conflict do nothing; delete from public.gym_here where user_id = who; end if;
  return allowed;
end $$;

revoke execute on function public.gym_ok(uuid), public.gym_hid(uuid, uuid), public.gym_waved(uuid, uuid), public.gym_view(text), public.gym_state(), public.gym_in(text), public.gym_out(),
  public.gym_wave(uuid), public.gym_spot(text, int, text), public.gym_join(uuid), public.gym_leave(), public.gym_hide(uuid, boolean), public.gym_people(), public.gym_allow(uuid, boolean) from public, anon, authenticated;
grant execute on function public.gym_state(), public.gym_in(text), public.gym_out(), public.gym_wave(uuid), public.gym_spot(text, int, text), public.gym_join(uuid),
  public.gym_leave(), public.gym_hide(uuid, boolean), public.gym_people(), public.gym_allow(uuid, boolean) to authenticated;
