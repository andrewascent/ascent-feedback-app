-- Ascent feedback pilot: step 1, tables and access rules

-- 1. Invite list: only these emails can sign in during the pilot
create table public.testers (
  email text primary key,
  name text,
  is_admin boolean not null default false,
  added_at timestamptz not null default now()
);

-- 2. Profiles: one row per person who has signed in
create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  email text not null,
  name text,
  is_admin boolean not null default false,
  about jsonb,
  created_at timestamptz not null default now()
);

-- 3. Feedback: one row per person per climb (ticks, attempts, stars, notes)
create table public.feedback (
  user_id uuid not null default auth.uid() references public.profiles on delete cascade,
  climb_id text not null,
  data jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, climb_id)
);

-- Lock every table: nothing is readable unless a rule below allows it
alter table public.testers enable row level security;
alter table public.profiles enable row level security;
alter table public.feedback enable row level security;

-- Helper: is the signed-in person an admin?
create function public.is_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select p.is_admin from public.profiles p where p.id = auth.uid()), false) $$;

-- Rules: members see and change only their own rows; admins can read everything
create policy "read own profile or admin" on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());
create policy "update own profile" on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy "read own feedback or admin" on public.feedback for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
create policy "add own feedback" on public.feedback for insert to authenticated
  with check (user_id = auth.uid());
create policy "change own feedback" on public.feedback for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "delete own feedback" on public.feedback for delete to authenticated
  using (user_id = auth.uid());

create policy "admins manage invite list" on public.testers for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- Which actions the app may even attempt (members can never change is_admin)
grant select on public.profiles to authenticated;
grant update (name, about) on public.profiles to authenticated;
grant select, insert, update, delete on public.feedback to authenticated;
grant select, insert, update, delete on public.testers to authenticated;
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- Invite only: when someone signs in for the first time, check the invite list.
-- Not on the list: sign-in is refused. On the list: their profile is created.
create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare t public.testers;
begin
  select * into t from public.testers where lower(email) = lower(new.email);
  if not found then
    raise exception 'This email is not on the pilot invite list';
  end if;
  insert into public.profiles (id, email, name, is_admin)
  values (new.id, new.email, t.name, t.is_admin);
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();
