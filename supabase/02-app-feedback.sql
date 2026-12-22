-- Ascent feedback pilot: step 2, feedback about the app itself (love / hate)
create table public.app_feedback (
  id bigint generated always as identity primary key,
  user_id uuid not null default auth.uid() references public.profiles on delete cascade,
  love text check (char_length(love) <= 1000),
  hate text check (char_length(hate) <= 1000),
  created_at timestamptz not null default now(),
  check (coalesce(love, '') <> '' or coalesce(hate, '') <> '')
);

-- Locked by default: testers can add notes and see their own; admins can read everyone's
alter table public.app_feedback enable row level security;
create policy "add own app feedback" on public.app_feedback for insert to authenticated
  with check (user_id = auth.uid());
create policy "read own app feedback or admin" on public.app_feedback for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
grant select on public.app_feedback to authenticated;
grant insert (love, hate) on public.app_feedback to authenticated;
